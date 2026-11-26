#!/usr/bin/env bash
# Generates a small media library covering the player's codec matrix, laid out the way
# Plex/Jellyfin/Emby expect (Movies/, TV Shows/, Music/). Uses only ffmpeg test sources.
# Usage: Scripts/test-media/generate.sh <output-dir> [seconds]
set -euo pipefail
OUT="${1:?output directory required}"
DUR="${2:-20}"
command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 1; }
mkdir -p "$OUT/Movies" "$OUT/TV Shows" "$OUT/Music"

V="-f lavfi -i testsrc2=size=1920x1080:rate=24000/1001:duration=$DUR"
V4K="-f lavfi -i testsrc2=size=3840x2160:rate=24000/1001:duration=$DUR"
A="-f lavfi -i sine=frequency=440:sample_rate=48000:duration=$DUR"
A6="-f lavfi -i sine=frequency=330:sample_rate=48000:duration=$DUR"
Q="-loglevel error -y"

mk() { mkdir -p "$(dirname "$1")"; }

# Chapters file
CH=$(mktemp)
cat > "$CH" <<CHAP
;FFMETADATA1
[CHAPTER]
TIMEBASE=1/1000
START=0
END=$((DUR*1000/3))
title=Opening
[CHAPTER]
TIMEBASE=1/1000
START=$((DUR*1000/3))
END=$((DUR*2000/3))
title=Middle
[CHAPTER]
TIMEBASE=1/1000
START=$((DUR*2000/3))
END=$((DUR*1000))
title=Ending
CHAP

SRT=$(mktemp).srt
printf '1\n00:00:01,000 --> 00:00:04,000\nHello from the test subtitles.\n\n2\n00:00:05,000 --> 00:00:09,000\nSecond line, with <i>italics</i>.\n' > "$SRT"
ASS=$(mktemp).ass
cat > "$ASS" <<'ASSF'
[Script Info]
ScriptType: v4.00+
PlayResX: 1920
PlayResY: 1080
[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Helvetica,64,&H0000FFFF,&H000000FF,&H00000000,&H64000000,-1,0,0,0,100,100,0,0,1,3,1,2,20,20,40,1
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:05.00,Default,,0,0,0,,{\fad(300,300)}Styled ASS subtitle
ASSF

# 1. MP4 H.264 + AAC (native direct play)
f="$OUT/Movies/Direct Play Sample (2001)/Direct Play Sample (2001).mp4"; mk "$f"
ffmpeg $Q $V $A -i "$CH" -map 0:v -map 1:a -map_metadata 2 -c:v libx264 -preset veryfast -crf 30 -c:a aac -b:a 128k -metadata:s:a:0 language=eng -movflags +faststart "$f"

# 2. MKV HEVC 10-bit (HDR10-tagged) + E-AC-3 5.1 + AC-3 + SRT (remux path)
f="$OUT/Movies/HDR Remux Sample (2002)/HDR Remux Sample (2002).mkv"; mk "$f"
ffmpeg $Q $V $A6 $A -i "$SRT" -i "$CH" -map 0:v -map 1:a -map 2:a -map 3:s -map_metadata 4 \
  -c:v libx265 -preset ultrafast -crf 32 -pix_fmt yuv420p10le -x265-params "colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:hdr10=1:log-level=error" \
  -c:a:0 eac3 -ac:a:0 6 -b:a:0 384k -c:a:1 ac3 -b:a:1 192k -c:s srt \
  -metadata:s:a:0 language=eng -metadata:s:a:0 title="English 5.1" -metadata:s:a:1 language=fre -metadata:s:a:1 title="Français" \
  -metadata:s:s:0 language=fre -disposition:a:0 default "$f"

# 3. MKV HEVC 4K + TrueHD + DTS + ASS (lossless path)
f="$OUT/Movies/Lossless Sample (2003)/Lossless Sample (2003).mkv"; mk "$f"
ffmpeg $Q $V4K $A6 $A -i "$ASS" -map 0:v -map 1:a -map 2:a -map 3:s \
  -c:v libx265 -preset ultrafast -crf 34 -pix_fmt yuv420p10le -x265-params log-level=error \
  -c:a:0 truehd -strict -2 -ac:a:0 6 -c:a:1 dca -strict -2 -c:s ass \
  -metadata:s:a:0 language=eng -metadata:s:a:0 title="TrueHD 5.1" -metadata:s:a:1 language=jpn -metadata:s:s:0 language=eng "$f"

# 4. Multi-version movie (1080p + 720p)
for res in 1080 720; do
  f="$OUT/Movies/Two Versions Sample (2004)/Two Versions Sample (2004) - ${res}p.mp4"; mk "$f"
  ffmpeg $Q -f lavfi -i "testsrc2=size=$((res*16/9))x$res:rate=25:duration=$DUR" $A -c:v libx264 -preset veryfast -crf 32 -c:a aac "$f"
done

# 5. A short series (2 seasons × 3 episodes), H.264 MKV with FLAC + forced subtitles
for s in 1 2; do for e in 1 2 3; do
  f="$OUT/TV Shows/Sample Show (2020)/Season 0$s/Sample Show - S0${s}E0${e}.mkv"; mk "$f"
  ffmpeg $Q -f lavfi -i "testsrc=size=1280x720:rate=25:duration=$DUR" $A -i "$SRT" -map 0:v -map 1:a -map 2:s \
    -c:v libx264 -preset veryfast -crf 32 -c:a flac -c:s srt -metadata:s:s:0 language=eng -disposition:s:0 forced "$f"
done; done

# 6. Music album (FLAC + ALAC)
for t in 1 2 3; do
  f="$OUT/Music/Sample Artist/Sample Album (2019)/0$t - Track $t.flac"; mk "$f"
  ffmpeg $Q -f lavfi -i "sine=frequency=$((220*t)):sample_rate=44100:duration=$DUR" -c:a flac \
    -metadata artist="Sample Artist" -metadata album="Sample Album" -metadata title="Track $t" -metadata track="$t" -metadata date=2019 "$f"
done

rm -f "$CH" "$SRT" "$ASS"
echo "Generated test library in $OUT"
find "$OUT" -type f | sed "s|$OUT/||" | sort
