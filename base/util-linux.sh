#!/usr/bin/env bash
IFS=''
set -o nounset -o noglob
shopt -s globskipdots nocasematch extglob nullglob
umask ug=rwx,o=
function _cd { cd $@ || exit 1; }
function _config { echo CONFIG $@; }
function _echo { echo $@; }
function _error { echo ERROR $@; }
function _exit { exit $@; }
function _glob { local -; set +o noglob; $@; }
function _info { echo INFO $@; }
function _trace { echo $(caller); }

if [[ ! -f /.dockerenv && ! -f /.chrootenv ]]; then
_error --trace This script must be called from within a container. Aborting.
_exit 1
fi

# print and exit on error
trap '_error $(_trace)' ERR
set -o errexit

declare package=util-linux
declare build_id=0x229eae6a8f923e070049a9bdcfe69a3639b010b7

_config set title $package Start
_info Started build for $package. | tee /build/status
chmod u=rw,go=r /build/status

_info Setting up apt-get and base packages.
sed --in-place --expression='s/\(Types: deb\)/\1 deb-src/' /etc/apt/sources.list.d/debian.sources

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

# enforce use of eatmydata to improve build times
export LD_LIBRARY_PATH=/usr/lib/libeatmydata LD_PRELOAD=libeatmydata.so
hash -r

apt-get install --assume-yes build-essential devscripts dpkg-dev pkg-config bsdextrautils iputils-ping nano wget bison sgml-base xml-core tex-common texinfo-lib texinfo flex zlib1g-dev libssl-dev libsepol-dev libselinux1-dev libcap-dev libbsd-dev libkeyutils-dev liblzma-dev libunistring-dev libzstd-dev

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
exec /usr/bin/pkgconf.hidden --static "$@"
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
export DEB_BUILD_OPTIONS = nocheck nodoc noautodbgsym
override_dh_missing:
RULES_BLOCK
cat <<RULES_BLOCK >>./debian/rules.extra
export DEB_LDFLAGS_APPEND = -static -Wl,--build-id=$build_id
export HELP2MAN = true
override_dh_builddeb:
override_dh_compress:
override_dh_makeshlibs:
RULES_BLOCK
apt-get install --assume-yes lib{bz2,idn2,magic}-dev
add_static_dev lib{cryptsetup,devmapper,pam0g,udev}
declare lib_env='LIBS="-lm -laudit -lcap-ng -lcap -lidn2 -lunistring -lncursesw -ltinfo -lbsd -lmd -lcrypt -llzma -lz -lbz2 -lpcre2-8"'
${sed[@]} 's/\(dh_auto_configure --\)/\1 '$lib_env' --disable-asciidoc --disable-poman/' ./debian/rules
${sed[@]} 's/--with-systemd/--without-systemd/' ./debian/rules
${sed[@]} 's/\(override_dh_installsystemd\):/\1_skip:/' ./debian/rules
${sed[@]} 's/\(override_dh_installman\):/\1_skip:/' ./debian/rules
${sed[@]} 's/\(.*systemdsystemunitdir\)/#\1/' ./debian/{util-linux,uuid-runtime}.install
${sed[@]} 's|\(.*usr/lib/\)|#\1|' ./debian/{uuid-runtime,lastlog2}.install
rm --force ./debian/{libblkid,libfdisk,libmount,libsmartcols}{1,-dev}.install
rm --force ./debian/{libuuid1,uuid-dev,liblastlog2-{2,dev}}.install
cat <<RULES_BLOCK >>./debian/rules.extra
override_dh_auto_build:
${t}dh_auto_build -- $lib_env
${t}find . -maxdepth 1 -executable -type f ! -regex '\./\(config.*\|libtool\|autogen.sh\|.*\.static\)' -delete
${t}dh_auto_build -- $lib_env LDFLAGS="--static \$(DEB_LDFLAGS_APPEND)"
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
cp --archive ./debian/{bsdextrautils,bsdutils,eject,fdisk,fdisk,lastlog2,login,mount,rfkill,util-linux-extra,uuid-runtime}/. ./debian/util-linux/
# finally, copy the final output to the output mount
cp --archive ./debian/$package/. /output/
rm --recursive /output/DEBIAN

# cut out about 50% of space by removing docs and locales
rm --recursive --force /output/usr/share/{doc,info,lintian,locale,man}
rmdir --ignore-fail-on-non-empty /output/usr/share

# block libs/locale by mangling to uppercase
declare target
while read -r target; do
if [[ $(file --brief --mime-type /output/$target) != application/x-executable ]]; then
continue
fi
declare mangle
for mangle in libnss libsensors /gconv /locale; do
# locale only seems to crash lnav so far...
if [[ $mangle == /LOCALE && $package != LNAV ]]; then
continue
fi
if ! grep --quiet --binary --text $mangle /output/$target; then
continue
fi
_info Mangling $mangle in $package to enforce static.
${sed[@]} "s|$mangle|${mangle@U}|g" /output/$target
done
done < <(_cd /output; find . -type f -printf '%P\n')

declare time_str=''
printf -v time_str '%d:%02d' $((SECONDS/60)) $((SECONDS%60))
set +o xtrace

_config set title $package Done
_info Done building $package in $time_str. | tee /build/status
_exit 0
