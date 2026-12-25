#!/bin/sh
# In the container of a distribution: installs what a desktop has, starts the
# package made for it and takes a picture of the screen. Those with apt have a
# keyring, and show the login. The others have none, and iolite says so.
set -eu
mkdir -p screen
appimage=$(ls packages/*.AppImage)

if command -v apt-get > /dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq xvfb dbus-x11 imagemagick x11-apps libgl1-mesa-dri gnome-keyring ./packages/*.deb > /dev/null
  command="echo | gnome-keyring-daemon --unlock --components=secrets && exec iolite"
elif command -v dnf > /dev/null; then
  dnf install -y -q xorg-x11-server-Xvfb dbus-x11 ImageMagick xwd mesa-dri-drivers mesa-libGL mesa-libEGL \
    libglvnd-gles gtk3 gstreamer1-plugins-base gstreamer1-plugins-good google-noto-sans-fonts > /dev/null
  command="$appimage --appimage-extract-and-run"
else
  pacman -Syu --disable-sandbox --noconfirm --quiet xorg-server-xvfb dbus imagemagick xorg-xwd mesa \
    gtk3 gst-plugins-base gst-plugins-good noto-fonts > /dev/null
  command="$appimage --appimage-extract-and-run"
fi

Xvfb :99 -screen 0 1280x800x24 > /dev/null 2>&1 &
export DISPLAY=:99
sleep 2
dbus-run-session -- sh -c "$command" > screen/log.txt 2>&1 &
pid=$!
sleep 25
xwd -root -silent | convert xwd:- screen/screen.png
cat screen/log.txt
kill -0 $pid
colors=$(identify -format %k screen/screen.png)
echo "$colors colors on the screen"
test "$colors" -gt 20
