#!/bin/bash
# Renders the variants with VectorCraft (flatpak) and cuts the sizes the app bundle carries.
# IconFull-<name>.png (1024) is what the settings hand out as a picture, IconPreview-<name>.png (240) what they show.
# Icon-<name>@2x.png 120, @3x 180, @2x~ipad 152, -83.5@2x~ipad 167; AppIcon.png (1024) is the default icon.
set -e
cd "$(dirname "$0")"
python3 make.py
for svg in svg/*.svg; do
  n=$(basename "$svg" .svg)
  flatpak run "--filesystem=$PWD" --command=vectorcraft-cli ai.storyteller.vectorcraft convert "$PWD/$svg" "$PWD/svg/$n.png" --scale 1 >/dev/null
  flat() { magick "svg/$n.png" -background black -alpha remove -alpha off -resize "$1x$1!" "PNG24:$2"; }
  flat 120 "files/Icon-$n@2x.png"; flat 180 "files/Icon-$n@3x.png"
  flat 152 "files/Icon-$n@2x~ipad.png"; flat 167 "files/Icon-$n-83.5@2x~ipad.png"
  flat 240 "files/IconPreview-$n.png"
  flat 1024 "files/IconFull-$n.png"
  [ "$n" = abend ] && flat 1024 AppIcon.png
  rm "svg/$n.png"
done
