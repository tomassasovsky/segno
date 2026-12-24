# The v3d BO cache keeps large BOs (an offscreen render target's MSAA
# buffers) under a budget, so a page transition reuses the last one's instead
# of having the kernel zero 73 MB of pages under the audio callback (#1914).
# Buffers from 256 KB are kept, and serve an image a little smaller (SEG-251).
FILESEXTRAPATHS:prepend := "${THISDIR}/files:"
SRC_URI += "file://0001-v3d-keep-large-BOs-cached-under-a-budget.patch"

# A multisample buffer resolved on the chip is no longer written to memory as
# well, which took 4 ms of every picture at 1080p (SEG-251).
SRC_URI += "file://0002-v3d-don-t-store-a-multisample-buffer-resolved-on-the-chip.patch"

# A multisample buffer that never leaves the chip no longer has the kernel zero
# 33 MB for it in the first picture of an animation (SEG-251).
SRC_URI += "file://0003-v3d-give-a-multisample-image-its-memory-when-it-is-used.patch"
