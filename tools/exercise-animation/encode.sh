#!/bin/sh
set -eu
cd "$1"
name=${2:-$(node -p "require('./render.json').name.replaceAll(' ', '-')")}
frames=$(node -p "require('./render.json').frames")
ffmpeg -v error -y -framerate 20 -start_number 1 -i '%03d.png' -frames:v "$frames" \
  -c:v libx264 -preset slow -crf 16 -pix_fmt yuv420p -movflags +faststart -an "$name.mp4"
ffmpeg -v error -y -framerate 20 -start_number 1 -i '%03d.png' -frames:v "$frames" \
  -filter_complex 'split[a][b];[a]palettegen[p];[b][p]paletteuse=dither=bayer:bayer_scale=4' \
  -loop 0 "$name.gif"
ffprobe -v error -show_entries stream=codec_type,codec_name,width,height,pix_fmt,r_frame_rate,nb_frames:format=duration,size "$name.mp4"
