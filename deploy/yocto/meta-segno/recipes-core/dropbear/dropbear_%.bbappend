# Only approved computers get in, by SSH key (SEG-304).
#
# files/dropbear.default replaces poky's /etc/default/dropbear. Poky ships
# `-w` (no root login) there, and its image features rewrite it:
# allow-empty-password adds `-B`, allow-root-login drops `-w`. The image uses
# neither, so what this file says is what dropbear runs with.
#
# `-s` and not `-g`: `-g` refuses passwords for root only. With `-s` the
# server does not offer the password method at all, and it also refuses the
# `none` method, which is how an empty password logs in without being asked.
FILESEXTRAPATHS:prepend := "${THISDIR}/files:"
