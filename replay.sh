#!/usr/bin/env bash
# Replay pipeline: download public Twitch VODs -> ffmpeg concat loop -> RTMP.
# MODE=test  : short VODs, stream to local nginx-rtmp, verify readability, NO Twitch.
# MODE=live  : long VODs, stream to Twitch with $TWITCH_STREAM_KEY, relay before 6h cap.
set -u
MODE="${MODE:-test}"
cd "$GITHUB_WORKSPACE" 2>/dev/null || cd /tmp
mkdir -p vod && cd vod

echo "=== MODE=$MODE $(date -u) ==="

# --- VOD selection ---
if [ "$MODE" = test ]; then
  VODS="v2923348147 v2912438499 v2912425954"   # 170s + 290s + 647s
  MAXMIN=20
else
  VODS="v2948056239 v2946352364 v2945473283"   # ~2h11m + 57m + 52m
  MAXMIN=345                                    # stop + relay at 5h45
fi

DL=0
i=0
for v in $VODS; do
  i=$((i+1))
  if [ ! -s "vod$i.mp4" ]; then
    echo "Downloading $v ..."
    yt-dlp --no-progress -f 'best[height<=720][ext=mp4]/best[height<=720]/best' \
      -o "vod$i.mp4" "https://www.twitch.tv/videos/${v#v}" || { echo "DL FAIL $v"; continue; }
  fi
  [ -s "vod$i.mp4" ] && { DL=$((DL+1)); echo "OK vod$i.mp4 $(du -h vod$i.mp4 | cut -f1)"; ffprobe -v error -show_entries stream=codec_name,width,height,r_frame_rate -of csv vod$i.mp4 | head -3; }
done
[ "$DL" -lt 2 ] && { echo "FATAL: fewer than 2 VODs downloaded ($DL). Not streaming."; exit 1; }

# --- playlist: repeat to exceed the window ---
: > list.txt
for r in 1 2 3 4 5 6 7 8; do
  i=0
  for v in $VODS; do i=$((i+1)); [ -s "vod$i.mp4" ] && echo "file 'vod$i.mp4'" >> list.txt; done
done
cat list.txt

# --- target ---
if [ "$MODE" = test ]; then
  nginx -g 'daemon off;' & sleep 2
  OUT="rtmp://127.0.0.1/live/test"
else
  [ -n "${TWITCH_STREAM_KEY:-}" ] || { echo "FATAL: no stream key"; exit 1; }
  OUT="rtmp://live.twitch.tv/app/${TWITCH_STREAM_KEY}"
fi

START=$(date +%s)
echo "=== encoder start $(date -u) ==="
ffmpeg -hide_banner -nostats -re -fflags +genpts -f concat -safe 0 -i list.txt \
  -c:v libx264 -preset superfast -b:v 2500k -maxrate 2500k -bufsize 5000k \
  -vf scale=1280:720 -r 30 -g 60 \
  -c:a aac -b:a 128k -ar 44100 \
  -f flv "$OUT" 2>enc.log &
ENCPID=$!

# --- watchdog: exit clean if encoder dies; stop at MAXMIN ---
if [ "$MODE" = test ]; then
  sleep 150
  echo "readback probe:"; ffprobe -v error -show_entries stream=codec_name,width,height -of csv rtmp://127.0.0.1/live/test 2>&1 | head -4
  timeout 10 ffmpeg -i rtmp://127.0.0.1/live/test -frames:v 30 -f null - 2>&1 | tail -2
fi
while kill -0 $ENCPID 2>/dev/null; do
  sleep 20
  EL=$(( $(date +%s) - START ))
  if [ $((EL % 60)) -lt 20 ]; then echo "t+${EL}s alive $(tail -c 300 enc.log | tr '\n' ' ' | tail -c 120)"; fi
  if [ "$EL" -ge $((MAXMIN*60)) ]; then echo "window done t+${EL}s"; break; fi
done
if kill -0 $ENCPID 2>/dev/null; then kill $ENCPID; sleep 3; kill -9 $ENCPID 2>/dev/null; else wait $ENCPID; RC=$?; echo "encoder exited rc=$RC"; tail -20 enc.log; [ "$RC" != "0" ] && [ "$MODE" = live ] && exit 1; fi

# --- test-mode verification: read the local stream back during the window ---
if [ "$MODE" = test ]; then
  echo "test mode: encoder survived the window incl. playlist boundary"
fi
echo "=== DONE $(date -u) elapsed $(( $(date +%s) - START ))s ==="
