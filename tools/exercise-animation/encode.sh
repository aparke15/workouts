#!/bin/sh
set -eu
cd "$1"
name=${2:-bicep-curl}
ffmpeg -v error -y -framerate 20 -start_number 1 -i '%03d.png' -frames:v 72 \
  -c:v libx264 -preset slow -crf 16 -pix_fmt yuv420p -movflags +faststart -an "$name.mp4"
ffmpeg -v error -y -framerate 20 -start_number 1 -i '%03d.png' -frames:v 72 \
  -filter_complex 'split[a][b];[a]palettegen[p];[b][p]paletteuse=dither=bayer:bayer_scale=4' \
  -loop 0 "$name.gif"
ffprobe -v error -show_entries stream=codec_type,codec_name,width,height,pix_fmt,r_frame_rate,nb_frames:format=duration,size "$name.mp4"
