#!/usr/bin/env bash
# Puts in web/ the fonts Flutter downloads from Google when Roboto lacks a
# character: the ones the installed version of Flutter names, about 36 MB.
set -euo pipefail
cd "$(dirname "$0")/.."

flutter precache --web
sdk=$(flutter --version --machine | sed -n 's/.*"flutterRoot": "\(.*\)".*/\1/p')
list=$sdk/bin/cache/flutter_web_sdk/lib/_engine/engine/font_fallback_data.dart
out=web/fallback-fonts

fonts=$(grep -oE "'[a-z0-9]+/v[0-9]+/[^']+'" "$list" | tr -d "'" | sort -u)

rm -rf "$out"
xargs -P 16 -I{} curl -fsS --retry 3 --create-dirs -o "$out/{}" \
  "https://fonts.gstatic.com/s/{}" <<< "$fonts"
echo "$(wc -l <<< "$fonts" | tr -d ' ') fonts in $out"
