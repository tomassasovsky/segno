SUMMARY = "Segno floor-console Plymouth boot splash (segno mark, determinate progress)"
DESCRIPTION = "A script-based Plymouth theme: the segno mark — the Bravura glyph \
(SMuFL U+E047), pre-rendered from smooth vectors; the wordmark was cut as \
unreadable at splash size — centred on the console's near-black (#08080A) with \
a determinate progress bar driven by the real boot progress. No text banners, \
no Raspberry Pi rainbow. Shown from early boot until the app takes the \
display: plymouth quits once everything segno.service waits for is done."
LICENSE = "CLOSED"

SRC_URI = "file://segno.plymouth \
           file://segno.script \
           file://segno-lockup.png \
           file://segno-bar-pixel.png \
           file://10-segno-until-app.conf"

RDEPENDS:${PN} = "plymouth"
PACKAGE_ARCH = "${MACHINE_ARCH}"

do_install() {
    install -d ${D}${datadir}/plymouth/themes/segno
    install -m 0644 ${UNPACKDIR}/segno.plymouth ${D}${datadir}/plymouth/themes/segno/segno.plymouth
    install -m 0644 ${UNPACKDIR}/segno.script   ${D}${datadir}/plymouth/themes/segno/segno.script
    install -m 0644 ${UNPACKDIR}/segno-lockup.png    ${D}${datadir}/plymouth/themes/segno/segno-lockup.png
    install -m 0644 ${UNPACKDIR}/segno-bar-pixel.png ${D}${datadir}/plymouth/themes/segno/segno-bar-pixel.png

    install -d ${D}${systemd_system_unitdir}/plymouth-quit.service.d
    install -m 0644 ${UNPACKDIR}/10-segno-until-app.conf ${D}${systemd_system_unitdir}/plymouth-quit.service.d/

    # Select segno as the active theme via the default.plymouth symlink (plymouth's
    # own plymouthd.conf leaves Theme= commented, so the symlink wins). Relative so
    # it resolves on-target.
    ln -sf segno/segno.plymouth ${D}${datadir}/plymouth/themes/default.plymouth
}

FILES:${PN} = "${systemd_system_unitdir}/plymouth-quit.service.d \
               ${datadir}/plymouth/themes/segno \
               ${datadir}/plymouth/themes/default.plymouth"
