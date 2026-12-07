An attempt to create static binaries for use in limited (SoC, router/WAP) and
isolated (chroot, containers) environments. Goal is a monolithic binary that has
no/minimal dependencies. Built from current debian packages. Minimal changes
were made with this goal in mind. Built using docker and has support for several
architectures using tonistiigi/binfmt (QEMU). Built on x86-64. Folders named
based on the debian variant name. Most output aside from the binaries is put in
a root squashfs. Downloads at https://smd-bin.net.

Example use:
wget https://smd-bin.net/$(uname -m)/bash
chmod u+x ./bash
./bash --version

General changes:
- edited build to target static output
- try to skip documentation and testing
- install missing dependencies/libraries
- add missing library link flags to build
- disable shared library output/packages
- remove development targets and output
- rename functions that conflict on link
- skip systemd related functions/install
- mangle paths to prevent dynamic loading
- move contents of sbin to bin, fix links

Package changes:
- coreutils: --enable-single-binary
- mtr: uses mtr-tiny target
- tcpflow: uses "no X" variant
- util-linux: --without-systemd
- wget: --with-ssl=gnutls

Notes:
- curl: need /etc/ssl/certs/ca-certificates.crt
- gpg: /usr/lib/gnupg moved/linked to /usr/bin
- ssh: /usr/lib/openssh moved/linked to /usr/sbin
- wget: need /etc/ssl/certs/ca-certificates.crt

Info:
- version.txt: the package build script version
- timestamp.txt: binary build date, UTC midnight
- BuildID.txt: binary BuildID for this version
- largest_link.txt: maximum link size (bytes)
- smallest_exec.txt: minimum binary/script size
- binary_names.txt: list of all binaries output
- script_names.txt: list of all scripts output
- link_names.txt: list of symbolic links output
- link_map.txt: link map like "target source"
- suid.txt: list of binaries needing SUID (u+s)

TODO:
- add test cases for binaries, feature parity
- add packages (gdbserver, libc-bin, perl)
- expand to loongarch64, mips64el, and mipsel
- automate builds and upload updated output

Architecture specific binaries:
aarch64:  amd64:     armhf:    ppc64el:  s390x:   riscv64:  i386:      armel:
dmidecode biosdecode dmidecode lnav      lnav     dmidecode biosdecode peekfd
lnav      dmidecode  peekfd    ltrace    ltrace   lnav      dmidecode  proot
ltrace    i386       proot     peekfd    s390     ltrace    i386       sysbench
peekfd    isadump    sysbench  ppc       s390x    sysbench  isadump    ---
proot     isaset     ---       ppc32     sysbench ---       isaset     ---
sysbench  lnav       ---       ppc64     ---      ---       lnav       ---
---       ltrace     ---       ---       ---      ---       ltrace     ---
---       ownership  ---       ---       ---      ---       ownership  ---
---       peekfd     ---       ---       ---      ---       peekfd     ---
---       proot      ---       ---       ---      ---       proot      ---
---       sysbench   ---       ---       ---      ---       strace64   ---
---       vpddecode  ---       ---       ---      ---       sysbench   ---
---       x86_64     ---       ---       ---      ---       vpddecode  ---

Example build:
# commented code: optional cross architecture emulation
dock_run=( docker run -v ./out:/output -v ./tmp:/build --init --rm  )
url=https://github.com/gembert/smd-bin/raw/refs/heads/main
mkdir --parents ./static/tmp && cd ./static
# docker run --privileged --rm tonistiigi/binfmt --install all
wget -O- $url/base/libonig-dev.sh >./tmp/libonig-dev.sh
${dock_run[@]} debian:trixie-slim bash /build/libonig-dev.sh
# ${dock_run[@]} --platform linux/s390x debian:trixie-slim bash /build/libonig-dev.sh
dpkg -c ./out/libonig-dev*.deb | grep -C 50 libonig.a
mkdir --parents ./lib/libonig-dev
sudo mv ./out/libonig* ./lib/libonig-dev/
sudo rm --recursive ./{out,tmp}
mkdir ./tmp
wget -O- $url/base/jq.sh >./tmp/jq.sh
${dock_run[@]} -v ./lib:/library:ro debian:trixie-slim bash /build/jq.sh
# ${dock_run[@]} -v ./lib:/library:ro --platform linux/s390x debian:trixie-slim bash /build/jq.sh
file ./out/usr/bin/jq | grep -E '^|statically'
