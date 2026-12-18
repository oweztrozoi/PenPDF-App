#!/bin/bash
# Pictures to look at: vorschau-abend.png (with the system's rounded corners) and vorschau-alle.png.
cd "$(dirname "$0")"
magick montage files/IconPreview-*.png -tile 5x2 -geometry +10+10 -background '#1c1c1e' vorschau-alle.png
magick -size 1024x1024 xc:black -fill white -draw 'roundrectangle 0,0 1023,1023 230,230' mask.png
magick AppIcon.png mask.png -alpha off -compose CopyOpacity -composite PNG32:r.png
magick -size 1280x1280 xc:'#1c1c1e' r.png -gravity center -compose Over -composite -resize 640x640 vorschau-abend.png
magick r.png -resize 120x120 -background '#1c1c1e' -gravity center -extent 160x160 klein.png
magick vorschau-abend.png klein.png -background '#1c1c1e' -gravity south +append vorschau-abend.png
rm mask.png r.png klein.png
