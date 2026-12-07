#!/usr/bin/env bash
. /build/.h \; "$BASH_SOURCE" "$@" || exit 1; set -- "${S[@]}"; unset S

if [[ ! -f /.dockerenv && ! -f /.chrootenv ]]; then
_error --trace This script must be called from within a container. Aborting.
_exit 1
fi

# print and exit on error
trap '_error $(_trace)' ERR
set -o errexit

declare package=libkrb5-dev
declare build_id=0x229eae6a8f923e070049a9bdcfe69a3639b010b7

# log everything with times
function timed_log {
local - line prev start end have=false
set +o xtrace
while IFS= read -r line || [[ -n $line ]]; do
end=${EPOCHREALTIME/./}
if $have; then
printf '%d %s\n' $(( (end - start) / 1000000 )) $prev
printf '%s\n' $prev >&3
fi
prev=$line
start=$end
have=true
done
if $have; then
end=${EPOCHREALTIME/./}
printf '%d %s\n' $(( (end - start) / 1000000 )) $prev
printf '%s\n' $prev >&3
fi
} >>/build/output.log
install --mode=u=rw,go=r /dev/null /build/output.log
exec 3>&1
exec > >(timed_log) 2>&1
trap "exec >&- 2>&-; wait $!" EXIT

_config set title $package Start
_info Started build for $package. | tee /build/status
chmod u=rw,go=r /build/status

declare prebuilt_image=false
if [[ -f /.prebuiltenv ]]; then
_info Detected prebuilt docker environment.
prebuilt_image=true
fi

if ! $prebuilt_image; then
_info Setting up apt-get and base packages.
sed --in-place --expression='s/\(Types: deb\)/\1 deb-src/' /etc/apt/sources.list.d/debian.sources

cat <<-'APT_CACHE' >/etc/apt/apt.conf.d/02proxy
Acquire::HTTP::Proxy "http://ac.24-7.page:80";
Acquire::HTTPS::Proxy "DIRECT";
APT_CACHE

# don't install documentation
cat <<-'NO_DOCS' >/etc/dpkg/dpkg.cfg.d/zz-nodoc
path-exclude=/usr/share/doc/*
path-exclude=/usr/share/man/*
path-exclude=/usr/share/locale/*
NO_DOCS

export DEBIAN_FRONTEND=noninteractive

# speed things up with eatmydata
apt-get update
apt-get install --assume-yes eatmydata
fi

# enforce use of eatmydata to improve build times
export LD_LIBRARY_PATH=/usr/lib/libeatmydata LD_PRELOAD=libeatmydata.so
hash -r

if $prebuilt_image; then
apt-get update
else
apt-get install --assume-yes build-essential devscripts dpkg-dev pkg-config bsdextrautils iputils-ping nano wget bison sgml-base xml-core tex-common texinfo-lib texinfo flex zlib1g-dev libssl-dev libsepol-dev libselinux1-dev libcap-dev libbsd-dev libkeyutils-dev liblzma-dev libunistring-dev libzstd-dev
fi

# get package source code, skip on re-run
eval $(dpkg-architecture --print-set)
if [[ ! -d /download ]]; then
mkdir /download
_cd /download

_config set title $package Fetch
# get and move the build resources into the package directory
apt-get source $package
_glob mv ./*/ /build/
fi
_glob _cd /build/*/

# try to skip unneeded check/doc/test/udeb/bindings
export DEB_BUILD_PROFILES='nocheck nodoc noinsttest nobiarch noudeb nocil nogir nogolang nojava noperl nopython noruby nolua noguile noocaml'

# install dependencies
yes | mk-build-deps --install

# clean source
_config set title $package Clean
debian/rules --trace clean

# obliterate docs/man since nodocs is ignored
printf '\\input texinfo\n@setfilename foo.info\n@settitle foo\n\n@node Top\n@top foo\n\nfoo\n\n@bye\n' >foo.texi
printf '=head1 NAME\n\nfoo\n\n=cut\n' >foo.pod
find . -name *.pod -type f -exec sh -c 'cat foo.pod >$1' sh {} \;
find . -name *.texi -type f -exec sh -c 'cat foo.texi >$1' sh {} \;

# force usage of pkg-config --static flag
if [[ ! -f /usr/bin/pkgconf.hidden ]]; then
mv /usr/bin/pkgconf{,.hidden}
fi
cat <<-'CUSTOM_PKGCONF' >/usr/bin/pkgconf
#!/usr/bin/env bash
echo "$@" >>/build/pkg-config.log
exec /usr/bin/pkgconf.hidden --static "$@" &> >(tee --append /build/pkg-config.log)
CUSTOM_PKGCONF
chmod u=rwx,go=rx /usr/bin/pkgconf

# used for tabbing in script blocks below
declare t=$'\t'
declare sed=( sed --in-place --expression )

# rename functions to avoid static link collisions
function prepend_to_func {
grep --files-with-matches --word-regexp $2 --include='*.'{c,cc,h,lua} --recursive ${3-.} | \
xargs ${sed[@]} 's/\b\('$2'\)\b/'$1'_\1/g'
}

# install libraries and fail if any missing
function add_static_dev {
set -- ${@/%/-dev/*.deb}
shopt -u nullglob
_glob apt-get install --assume-yes --allow-downgrades ${@/#//library/}
shopt -s nullglob
}

# save the original rules for debugging
cp ./debian/rules{,.original}

### make custom changes to allow static builds ###
# copy the first line over for the header
cp ./debian/rules{,.extra}
head --lines=1 ./debian/rules.original >./debian/rules.extra

# make changes to rules and other files before building
cat <<RULES_BLOCK >>./debian/rules.extra
export DEB_BUILD_OPTIONS = nocheck nodoc
override_dh_missing:
RULES_BLOCK
${sed[@]} 's/--en\(able-shared\)/--dis\1 --enable-static/' ./debian/rules
${sed[@]} 's/rm debian/rm -f debian/' debian/rules
${sed[@]} 's/\(override_dh_makeshlibs\):/\1_skip:/' ./debian/rules
${sed[@]} 's/\(check-pytests-\)@HAVE_PYTHON@/\1no/' ./src/config/post.in
${sed[@]} 's/.*dh_auto_test .*//' debian/rules
${sed[@]} 's/\(touch build-indep-stamp\)/\1\nelse\n\t\1/' debian/rules
prepend_to_func libkrb5 master_keyblock ./src/kadmin/dbutil
${sed[@]} 's/appl tests /appl /' ./src/Makefile.in
rm --force ./debian/krb5-{k5tls,kdc{,-ldap},otp,pkinit}.install
_glob ${sed[@]} 's/\.so\($\| \)/.a\1/' ./debian/*.install
_glob ${sed[@]} 's/.\+so.\+//' ./debian/*.install
cat <<RULES_BLOCK >>./debian/rules.extra
execute_before_dh_install:
${t}mv ./debian/tmp/usr/lib/$DEB_HOST_MULTIARCH/{libkrb5_,krb5/plugins/preauth/}spake.a
override_dh_installman:
override_dh_dwz:
RULES_BLOCK

# attach the rest of the modified rules and overwrite
tail --lines=+2 ./debian/rules >>./debian/rules.extra
mv ./debian/rules{.extra,}
### done making most edits needed for static builds ###

# build binaries
_config set title $package Build
debian/rules --trace build

# call the debhelper install command
_config set title $package Install
fakeroot debian/rules --trace binary-arch
_glob rm --force ../*-dbgsym_*.deb
_glob rm --force ../krb5-!(multidev_*).deb
_glob rm --force ../libkrad*.deb
_glob rm --force ../libkrb5-dbg*.deb
_glob cp --archive ../*.deb /output/

declare time_str=''
printf -v time_str '%d:%02d' $((SECONDS/60)) $((SECONDS%60))
set +o xtrace

_config set title $package Done
_info Done building $package in $time_str. | tee /build/status
_exit 0
