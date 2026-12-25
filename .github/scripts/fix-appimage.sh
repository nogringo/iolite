#!/usr/bin/env bash
# Repacks the AppImage of fastforge: fix-appimage.sh <from fastforge> <fixed>
set -euo pipefail

source=$(realpath "$1")
target=$(realpath -m "$2")
export APPIMAGE_EXTRACT_AND_RUN=1 ARCH=x86_64

cd "$(mktemp -d)"
"$source" --appimage-extract > /dev/null
cd squashfs-root

# What iolite takes from the system: glibc, the drivers, X11, Wayland, GTK,
# GStreamer and PulseAudio. A second copy would clash with their plugins.
# https://github.com/AppImageCommunity/pkg2appimage/blob/master/excludelist
# libjvm.so is linked by a library that only Android uses.
system='c|m|dl|pthread|rt|resolv|util|anl|mvec|stdc\+\+|gcc_s|jvm'
system+='|GL|EGL|GLX|GLdispatch|OpenGL|drm|gbm|asound|pulse(-simple)?|gst[a-z]+-1.0|orc-.*'
system+='|X11|X11-xcb|xcb|Xi|Xext|Xfixes|Xrandr|Xrender|Xcomposite|Xdamage|Xcursor|Xinerama'
system+='|wayland-(client|cursor|egl)|xkbcommon|fontconfig|freetype|harfbuzz|fribidi|expat|z|uuid'
system+='|(glib|gobject|gio|gmodule|gthread)-2.0|gtk-3|gdk-3|gdk_pixbuf-2.0|pango.*|cairo.*|atk.*'
system+='|epoxy|png16|pixman-1|dbus-1|systemd|udev|selinux|gpg-error'
system="^(ld-linux-x86-64|lib($system))\.so"

# fastforge leaves out what the GTK of Ubuntu needs, which other systems lack,
# and carries what only the libraries of the system need.
declare -A files
while read -r name file; do
  files[$name]=$file
done < <(ldd lib/*.so 2> /dev/null | awk '$2 == "=>" && $3 ~ "^/" {print $1, $3}')
rm -f usr/lib/*
carry() {
  local name
  for name in $(patchelf --print-needed "$1"); do
    if [[ $name =~ $system || -e lib/$name || -e usr/lib/$name ]]; then continue; fi
    cp -L "${files[$name]}" "usr/lib/$name"
    carry "usr/lib/$name"
  done
}
for library in lib/*.so; do carry "$library"; done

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
rm -f AppRun
cat > AppRun <<'APPRUN'
#!/bin/sh
exec "$(dirname "$(readlink -f "$0")")/iolite" "$@"
APPRUN
chmod +x AppRun
sed -i 's|^Exec=.*|Exec=iolite %u\nStartupWMClass=com.nogringo.iolite|' iolite.desktop

# The extracted folders are only readable by their owner.
chmod -R a+rX .
appimagetool --no-appstream . "$target"
