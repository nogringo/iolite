#!/usr/bin/env bash
# Installs packages on a runner: apt-install.sh <package>...
set -euo pipefail

download() {
  sudo timeout "$1" sh -c 'apt-get update && apt-get install -y --download-only "$@"' sh "${@:2}"
}

# The mirror of Azure sometimes sends 100 kB/s for a whole run. apt only leaves
# a mirror that stops answering. It keeps what it already has for the next one.
if ! download 60 "$@"; then
  echo "::warning::The mirror of Azure failed or is too slow, archive.ubuntu.com takes over"
  sudo sed -i '/azure/d' /etc/apt/apt-mirrors.txt
  download 300 "$@"
fi

sudo apt-get install -y "$@"
