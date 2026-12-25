#!/bin/sh
# In the container of a distribution: installs what a desktop has, starts the
# package made for it and takes a picture of the screen.
set -eu
mkdir -p screen
appimage=$(ls packages/*.AppImage)

if command -v apt-get > /dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq xvfb dbus-x11 imagemagick x11-apps libgl1-mesa-dri ./packages/*.deb > /dev/null
  command=iolite
elif command -v dnf > /dev/null; then
  dnf install -y -q xorg-x11-server-Xvfb dbus-x11 ImageMagick xwd mesa-dri-drivers mesa-libGL \
    gtk3 libsecret gstreamer1-plugins-base gstreamer1-plugins-good google-noto-sans-fonts
  command="$appimage --appimage-extract-and-run"
else
  pacman -Syu --noconfirm --quiet xorg-server-xvfb dbus imagemagick xorg-xwd mesa \
    gtk3 libsecret gst-plugins-base gst-plugins-good noto-fonts > /dev/null
  command="$appimage --appimage-extract-and-run"
fi
chmod +x "$appimage"

Xvfb :99 -screen 0 1280x800x24 > /dev/null 2>&1 &
export DISPLAY=:99
sleep 2
dbus-run-session -- $command > screen/log.txt 2>&1 &
pid=$!
sleep 25
xwd -root -silent | convert xwd:- screen/screen.png
cat screen/log.txt
kill -0 $pid
colors=$(identify -format %k screen/screen.png)
echo "$colors colors on the screen"
test "$colors" -gt 20
