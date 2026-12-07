#!/usr/bin/env bash
# Clean up a raw window capture for the site: colour traffic lights, native rounded corners, a faint top sheen and a
# hairline edge, on a transparent background. No card, wallpaper, shadow or icon: the page adds its own shadow and icon.
# Deterministic. Output is 2400 px wide.
# Usage: frame-shot.sh <window.png> <models|containers|runners|overview> <out.webp> [light|dark]
set -euo pipefail
in=$1 out=$3 mode=${4:-dark}
W=2400
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
# Window: paint colour traffic lights (the capture is an inactive window, so they come out grey), fit inside the
# padded area, keep the native corners and add a faint top glass sheen.
magick "$in" -alpha set "$t/raw.png"
lights=(); i=0
for col in "#ff5f57" "#febc2e" "#28c840"; do
  cx=$((52 + i*46)); cy=52; r=14; i=$((i+1)) # 2x capture: lights at 26, 49 and 72 pt, 7 pt radius
  lights+=(-fill "$col" -stroke "#00000026" -strokewidth 1 -draw "circle $cx,$cy $cx,$((cy-r))")
done
magick "$t/raw.png" "${lights[@]}" "$t/raw.png"
# Shave the capture's own 2 px rim (its anti-aliased corner pixels leave a pale halo once resized), then cut one clean
# rounded corner at macOS's radius, scaled with the resize.
magick "$t/raw.png" -shave 3x3 +repage "$t/raw.png"
sx2=$(magick identify -format '%w' "$t/raw.png")
magick "$t/raw.png" -resize "${W}x" "$t/win.png"
read -r ww wh < <(magick identify -format '%w %h\n' "$t/win.png")
winr=$((50*ww/sx2))
magick -size "${ww}x${wh}" xc:black -fill white -draw "roundrectangle 0,0 $((ww-1)),$((wh-1)) $winr,$winr" "$t/mask.png"
# Faint top glass sheen fading over the top 120 px, then the mask.
magick -size "${ww}x120" gradient:"#ffffff22-#ffffff00" -background none -gravity north -extent "${ww}x${wh}" "$t/sheen.png"
magick "$t/win.png" -alpha off "$t/sheen.png" -compose Over -composite "$t/mask.png" -compose CopyOpacity -composite "$t/win.png"
# One hairline on the window edge: dark on a light window, light on a dark one.
if [[ $mode == light ]]; then edge="#00000052"; else edge="#ffffff38"; fi
magick -size "${ww}x${wh}" xc:none -fill none -stroke "$edge" -strokewidth 2 \
  -draw "roundrectangle 1,1 $((ww-2)),$((wh-2)) $winr,$winr" "$t/edge.png"
magick "$t/win.png" "$t/edge.png" -compose Over -composite "$t/win.png"
cwebp -quiet -q 90 -alpha_q 100 "$t/win.png" -o "$out"
