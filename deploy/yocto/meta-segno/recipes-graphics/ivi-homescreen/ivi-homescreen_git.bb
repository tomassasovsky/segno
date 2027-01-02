SUMMARY = "ivi-homescreen: Flutter embedder for embedded Linux (DRM/KMS backend)"
DESCRIPTION = "Toyota Connected's Flutter embedder, built with only its \
compositor-less drm-kms-egl backend and no plugins: the embedder the \
appliance image runs Segno on (#1318, #1330). It loads libflutter_engine.so \
at runtime (flutter-engine-prebuilt) and runs one engine per configured view."
HOMEPAGE = "https://github.com/toyota-connected/ivi-homescreen"
LICENSE = "Apache-2.0"
LIC_FILES_CHKSUM = "file://LICENSE;md5=8a62644749cfcbf338f283868701902f"

# Pinned like every other source in this image (see kas-segno-common.yml);
# bump deliberately. v3.4.0 (e0bcbc4, on branch v3.0): the display waits for the
# GPU through a fence, where the raster thread used to wait
# (toyota-connected/ivi-homescreen#1077). That is on by default for vc4, and the
# startup log says so with "scene-fence=yes" (SEG-387). The MSAA backing store
# (#861) stays off by default on drm-kms-egl, so homescreen.toml turns it on
# with [global] msaa_samples.
# gitsm: the build needs every submodule (drm-cxx and its own, fmt,
# tomlplusplus, cxxopts, asio, rapidjson, Vulkan-Headers, sanitizers-cmake),
# and fetches nothing at configure or build time once they are present.
SRCREV = "e0bcbc49a550cf81985dabded1c2bf699fbdd48e"
SRC_URI = "gitsm://github.com/toyota-connected/ivi-homescreen.git;protocol=https;branch=v3.0"
PV = "3.4.0"
S = "${WORKDIR}/git"

inherit cmake pkgconfig

# No libseat: both views set no_seat, so the shell opens the DRM master and
# the input devices itself and never starts a seat session (see
# DRM_CXX_SESSION below).
# libdisplay-info must be >= 0.2.0 (walnascar's poky carries 0.2.0).
DEPENDS = "libdrm virtual/libgbm virtual/egl virtual/libgles2 libinput udev \
           libxkbcommon libdisplay-info"

# The minimal binary: drm-kms-egl plus the compositor it is meant to run with,
# and nothing else. Plain GCC/libstdc++ (C++17) builds it; clang is not needed.
# DRM_CXX_SESSION=OFF compiles drm-cxx's stub seat, whose open() fails, so
# libseat.so.1 is not linked; upstream supports it since 9f954858.
EXTRA_OECMAKE = " \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_BACKEND_DRM_KMS_EGL=ON -DBUILD_COMPOSITOR=ON \
    -DBUILD_BACKEND_WAYLAND_EGL=OFF -DBUILD_BACKEND_WAYLAND_VULKAN=OFF \
    -DBUILD_BACKEND_WAYLAND_LEASED_DRM=OFF -DBUILD_BACKEND_DRM_KMS_VULKAN=OFF \
    -DBUILD_DRM_KMS_VULKAN_PROBE=OFF -DBUILD_VULKAN_VALIDATION=OFF \
    -DBUILD_BACKEND_SOFTWARE=OFF -DBUILD_BACKEND_HEADLESS_EGL=OFF \
    -DBUILD_BACKEND_HEADLESS_VULKAN=OFF \
    -DBUILD_HUD=OFF -DBUILD_ACCESSIBILITY=OFF -DBUILD_MCP=OFF -DBUILD_ACCESSKIT=OFF \
    -DENABLE_OSGI=OFF -DBUILD_WATCHDOG=OFF -DBUILD_SYSTEMD_WATCHDOG=OFF \
    -DBUILD_CRASH_HANDLER=OFF -DENABLE_DLT=OFF \
    -DBUILD_UNIT_TESTS=OFF -DBUILD_FUZZERS=OFF -DBUILD_DOCS=OFF \
    -DDISABLE_PLUGINS=ON \
    -DDRM_CXX_SESSION=OFF \
"

# The engine is dlopened, so the shlib scan cannot see it. xkbcommon reads its
# keymaps from xkeyboard-config at runtime.
RDEPENDS:${PN} += "flutter-engine-prebuilt xkeyboard-config"

FILES:${PN}-dev += "${libdir}/cmake"

# Installed as /usr/bin/segno: this process is the Segno app, and the name is
# not cosmetic. With no GApplication in the process, path_provider_linux names
# the app's support directory, where shared_preferences keeps every setting,
# after the executable. As `homescreen` the app looked in
# $XDG_DATA_HOME/homescreen and started as a fresh install; every unit's
# settings are in $XDG_DATA_HOME/segno, where the earlier GTK runner kept them.
# The name is also what `pidof segno` (segno-profile-recorder) and the core
# dump names use.
do_install:append() {
    mv ${D}${bindir}/homescreen ${D}${bindir}/segno
}
