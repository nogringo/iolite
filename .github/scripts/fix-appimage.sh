#!/usr/bin/env bash
# Repacks the AppImage of fastforge: fix-appimage.sh <from fastforge> <fixed>
set -euo pipefail

source=$(realpath "$1")
target=$(realpath -m "$2")
export APPIMAGE_EXTRACT_AND_RUN=1 ARCH=x86_64

cd "$(mktemp -d)"
"$source" --appimage-extract > /dev/null
cd squashfs-root

# These must be the ones of the system, for its drivers and GStreamer plugins.
# https://github.com/AppImageCommunity/pkg2appimage/blob/master/excludelist
# libjvm.so is the runner's Java, linked by a library that only Android uses.
(
  cd usr/lib
  rm -f libstdc++.so.6 libgcc_s.so.1 libgpg-error.so.0 libjvm.so \
    libGL.so.1 libEGL.so.1 libGLdispatch.so.0 libGLX.so.0 libOpenGL.so.0 \
    libdrm.so.2 libgbm.so.1 libasound.so.2 libwayland-client.so.0 \
    libX11.so.6 libX11-xcb.so.1 libxcb.so.1 libxcb-dri2.so.0 libxcb-dri3.so.0 \
    libfontconfig.so.1 libfreetype.so.6 libharfbuzz.so.0 libfribidi.so.0 \
    libexpat.so.1 libuuid.so.1 libz.so.1 libICE.so.6 libSM.so.6 \
    libgst*.so.* liborc-*.so.*
)

# fastforge sets LD_LIBRARY_PATH, which the ffmpeg, parecord and browser that
# iolite starts would inherit, and drops the arguments, such as --hidden.
for library in usr/lib/*; do
  patchelf --force-rpath --set-rpath '$ORIGIN' "$library"
done
for library in lib/*.so; do
  case $library in
    lib/libapp.so | lib/libflutter_linux_gtk.so | lib/libwebrtc.so) ;;
    *) patchelf --force-rpath --set-rpath '$ORIGIN:$ORIGIN/../usr/lib' "$library" ;;
  esac
done
cat > AppRun <<'APPRUN'
#!/bin/sh
exec "$(dirname "$(readlink -f "$0")")/iolite" "$@"
APPRUN
sed -i 's|^Exec=.*|Exec=iolite %u\nStartupWMClass=com.nogringo.iolite|' iolite.desktop

# The extracted folders are only readable by their owner.
chmod -R a+rX .
appimagetool --no-appstream . "$target"
