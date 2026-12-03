#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
VIDEO="$ROOT/docs/video"
SOURCE="$VIDEO/production"
BUILD="${1:-${COMMANDCODE_SCRATCHPAD:-$HOME/Library/Caches/HDRViewerPromo}}"
LANGUAGE="${2:-en}"
if [[ "$LANGUAGE" != "en" && "$LANGUAGE" != "zh" ]]; then
  printf 'Language must be en or zh.\n' >&2
  exit 2
fi
OUTPUT="$VIDEO/HDRViewer-for-Mac-promo_${LANGUAGE}.mp4"
POSTER="$VIDEO/poster_${LANGUAGE}.jpg"
mkdir -p "$BUILD"

swift "$SOURCE/Storyboard.swift" "$ROOT" "$BUILD" "$LANGUAGE"

if [[ "$LANGUAGE" == "en" ]]; then
  CAPTIONS="$VIDEO/production/voiceover_en.srt"
  cat > "$CAPTIONS" <<'SRT'
1
00:00:00,300 --> 00:00:04,400
HDRViewer for Mac. Explore every image.

2
00:00:05,000 --> 00:00:10,000
Browse folders with a filmstrip and full-size previews.

3
00:00:10,650 --> 00:00:15,650
See HDR highlights with clear headroom and histogram insights.

4
00:00:16,300 --> 00:00:21,300
Optionally enhance SDR stills with local SDR-to-HDR processing.

5
00:00:21,950 --> 00:00:25,950
Find images fast with a visual grid, filters, and sorting.

6
00:00:26,600 --> 00:00:30,600
Open HEIF, AVIF, Ultra HDR, RAW, and more.

7
00:00:31,250 --> 00:00:38,000
Choose the look that feels right. Light or dark.

8
00:00:38,550 --> 00:00:44,500
Fine-tune your image. Save HDR or SDR. HDRViewer for Mac. See more in every image.
SRT
else
  CAPTIONS="$VIDEO/production/voiceover_zh.srt"
  cat > "$CAPTIONS" <<'SRT'
1
00:00:00,300 --> 00:00:04,400
HDRViewer for Mac，探索每一张影像。

2
00:00:05,000 --> 00:00:10,000
浏览文件夹，胶片栏与大图预览自然衔接。

3
00:00:10,650 --> 00:00:15,650
通过 Headroom 与直方图，读懂 HDR 高光与显示范围。

4
00:00:16,300 --> 00:00:21,300
可选 SDR 转 HDR 增强，仅适用于 SDR 静态图像。

5
00:00:21,950 --> 00:00:25,950
用网格、筛选和排序，快速找到想看的照片。

6
00:00:26,600 --> 00:00:30,600
支持 HEIF、AVIF、Ultra HDR、RAW 等多种格式。

7
00:00:31,250 --> 00:00:40,500
选择你喜欢的外观：浅色或深色。

8
00:00:41,000 --> 00:00:44,600
微调画面，保存为 HDR 或 SDR。HDRViewer for Mac，让每一张影像都呈现更多细节。
SRT
fi

filter=""
for index in 0 1 2 3 4 5 6 7 8; do
  duration=(5 6 6 6 5 5 4 4 7)
  fade_start=$(awk -v n="${duration[$index]}" 'BEGIN {printf "%.3f", n - 0.35}')
  filter+="[$index:v]format=yuv420p,fade=t=in:st=0:d=0.35,fade=t=out:st=$fade_start:d=0.35[v$index];"
done
filter+="[v0][v1]xfade=transition=fade:duration=0.35:offset=4.65[v01];"
filter+="[v01][v2]xfade=transition=fade:duration=0.35:offset=10.3[v12];"
filter+="[v12][v3]xfade=transition=fade:duration=0.35:offset=15.95[v23];"
filter+="[v23][v4]xfade=transition=fade:duration=0.35:offset=21.6[v34];"
filter+="[v34][v5]xfade=transition=fade:duration=0.35:offset=26.25[v45];"
filter+="[v45][v6]xfade=transition=fade:duration=0.35:offset=30.9[v56];"
filter+="[v56][v7]xfade=transition=fade:duration=0.35:offset=34.55[v67];"
filter+="[v67][v8]xfade=transition=fade:duration=0.35:offset=38.2[v78]"

inputs=( -loop 1 -framerate 30 -t 5 -i "$BUILD/scene-01.png" -loop 1 -framerate 30 -t 6 -i "$BUILD/scene-02.png" -loop 1 -framerate 30 -t 6 -i "$BUILD/scene-03.png" -loop 1 -framerate 30 -t 6 -i "$BUILD/scene-04.png" -loop 1 -framerate 30 -t 5 -i "$BUILD/scene-05.png" -loop 1 -framerate 30 -t 5 -i "$BUILD/scene-06.png" -loop 1 -framerate 30 -t 4 -i "$BUILD/scene-07.png" -loop 1 -framerate 30 -t 4 -i "$BUILD/scene-08.png" -loop 1 -framerate 30 -t 7 -i "$BUILD/scene-09.png" )
ffmpeg -y "${inputs[@]}" -filter_complex "$filter" -map '[v78]' -t 44.85 -r 30 -c:v libx264 -preset medium -crf 19 -pix_fmt yuv420p -movflags +faststart "$OUTPUT"
ffmpeg -y -ss 42 -i "$OUTPUT" -frames:v 1 -update 1 -q:v 2 "$POSTER"
printf '\nCreated silent promo %s\n' "$OUTPUT"
printf 'Narration timing: %s\n' "$CAPTIONS"
ffprobe -v error -show_entries format=duration:stream=codec_name,width,height,r_frame_rate,codec_type -of default=noprint_wrappers=1 "$OUTPUT"
