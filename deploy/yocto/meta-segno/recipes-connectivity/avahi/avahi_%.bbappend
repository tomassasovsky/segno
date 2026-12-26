# Avahi as Raspberry Pi OS sets it up (#1843).
#
# pi-gen announces the machine as a workstation on mDNS: stage2/01-sys-tweaks
# runs, on avahi-daemon.conf,
#
#   sed -i 's/^#\?publish-workstation=.*/publish-workstation=yes/'
#
# (RPi-Distro/pi-gen, arm64 c0d2c9f2). The same edit here; the rest of the
# file is upstream's, as Debian's is. The console is reachable as
# segno.local either way, since avahi publishes its address by default.
#
# The one file added announces the console to the companion app (SEG-295). It
# is static, so the console is announced also while "Phones and tablets" is
# off: the app then finds it and says that it is off. Upstream's recipe
# packages /etc/avahi/services with avahi-daemon.

FILESEXTRAPATHS:prepend := "${THISDIR}/files:"

SRC_URI += "file://segno.service"

do_install:append() {
    sed -i 's/^#\?publish-workstation=.*/publish-workstation=yes/' \
        ${D}${sysconfdir}/avahi/avahi-daemon.conf
    install -d ${D}${sysconfdir}/avahi/services
    install -m 0644 ${UNPACKDIR}/segno.service \
        ${D}${sysconfdir}/avahi/services/segno.service
}
