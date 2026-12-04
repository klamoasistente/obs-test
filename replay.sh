#!/usr/bin/env bash
# Replay pipeline: download public Twitch VODs -> ffmpeg concat loop -> RTMP.
# MODE=test  : short VODs, stream to local nginx-rtmp, verify readability, NO Twitch.
# MODE=live  : long VODs, stream to Twitch with $TWITCH_STREAM_KEY.
set -u
MODE="${MODE:-test}"
cd "$GITHUB_WORKSPACE" 2>/dev/null || cd /tmp
mkdir -p vod && cd vod

echo "=== MODE=$MODE $(date -u) ==="

if [ "$MODE" = test ]; then
  VODS="v2923348147 v2912438499 v2912425954"   # 170s + 290s + 647s
  MAXMIN=20
else
  VODS="v2948056239 v2946352364 v2945473283"   # ~2h11m + 57m + 52m
  MAXMIN=345
fi

DL=0
i=0
for v in $VODS; do
  i=$((i+1))
  if [ ! -s "vod$i.mp4" ]; then
    echo "Downloading $v ..."
    yt-dlp --no-progress -f 'best[height<=720][ext=mp4]/best[height<=720]/best' \
      -o "vod$i.mp4" "https://www.twitch.tv/videos/${v#v}" || \
    yt-dlp --no-progress --downloader ffmpeg -f 'best[height<=720]/best' \
      -o "vod$i.mp4" "https://www.twitch.tv/videos/${v#v}" || echo "DL FAIL $v"
  fi
  if [ -s "vod$i.mp4" ]; then
    DL=$((DL+1)); echo "OK vod$i.mp4 $(du -h vod$i.mp4 | cut -f1)"
    ffprobe -v error -show_entries stream=codec_name,width,height,r_frame_rate -of csv vod$i.mp4 | head -3
  fi
done
if [ "$DL" -lt 2 ]; then echo "FATAL: fewer than 2 VODs downloaded ($DL). Not streaming."; exit 1; fi

: > list.txt
for r in 1 2 3 4 5 6 7 8; do
  i=0
  for v in $VODS; do i=$((i+1)); [ -s "vod$i.mp4" ] && echo "file 'vod$i.mp4'" >> list.txt; done
done
grep -c file list.txt

if [ "$MODE" = test ]; then
  sudo nginx || { echo "FATAL: nginx start failed"; exit 1; }
  for n in $(seq 1 15); do ss -ltn 2>/dev/null | grep -q ':1935' && break; sleep 1; done
  ss -ltn | grep ':1935' || { echo "FATAL: port 1935 not listening"; exit 1; }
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

PROBED=0; PROBEOK=0
while kill -0 $ENCPID 2>/dev/null; do
  sleep 20
  EL=$(( $(date +%s) - START ))
  if [ "$MODE" = test ] && [ "$PROBED" = 0 ] && [ "$EL" -ge 150 ]; then
    PROBED=1
    echo "readback probe at t+${EL}s:"
    if timeout 15 ffmpeg -i rtmp://127.0.0.1/live/test -frames:v 30 -f null - 2>probe.err; then PROBEOK=1; echo "PROBE OK"; else echo "PROBE FAIL"; tail -3 probe.err; fi
  fi
  if [ $((EL % 120)) -lt 20 ]; then echo "t+${EL}s alive :: $(tail -c 200 enc.log | tr '\n' ' ' | tail -c 100)"; fi
  if [ "$EL" -ge $((MAXMIN*60)) ]; then echo "window done t+${EL}s"; break; fi
done

if kill -0 $ENCPID 2>/dev/null; then
  kill $ENCPID; sleep 3; kill -9 $ENCPID 2>/dev/null
  ELAPSED=$(( $(date +%s) - START ))
else
  wait $ENCPID; RC=$?
  ELAPSED=$(( $(date +%s) - START ))
  echo "ENCODER DIED rc=$RC after ${ELAPSED}s"
  tail -15 enc.log
  echo "=== FAIL $(date -u) elapsed ${ELAPSED}s ==="
  exit 1
fi

if [ "$MODE" = test ]; then
  if [ "$PROBEOK" = 1 ]; then echo "TEST PASS: window completed and stream readable"; else echo "TEST FAIL: probe failed"; exit 1; fi
fi
echo "=== DONE $(date -u) elapsed ${ELAPSED}s ==="
