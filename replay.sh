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
  MAXMIN=8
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
    # normalize to clean MPEG-TS (fixes broken HLS timestamps that hang the concat demuxer)
    if timeout 300 ffmpeg -y -loglevel error -i "vod$i.mp4" -c copy -bsf:v h264_mp4toannexb -bsf:a aac_adtstoasc -fflags +genpts -avoid_negative_ts make_zero -f mpegts "vod$i.ts" && [ -s "vod$i.ts" ]; then
      dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "vod$i.ts" | cut -d. -f1)
      if [ "${dur:-0}" -ge 60 ]; then
        DL=$((DL+1)); echo "OK vod$i.ts dur=${dur}s $(du -h vod$i.ts | cut -f1)"
        ffprobe -v error -show_entries stream=codec_name,width,height,r_frame_rate -of csv "vod$i.ts" | head -3
      else
        echo "DROP vod$i (bad duration ${dur:-?})"; rm -f "vod$i.ts"
      fi
    else
      echo "DROP vod$i (remux failed)"; rm -f "vod$i.ts"
    fi
  fi
done
if [ "$DL" -lt 2 ]; then echo "FATAL: fewer than 2 usable VODs ($DL). Not streaming."; exit 1; fi

: > list.txt
for r in 1 2 3 4 5 6 7 8; do
  i=0
  for v in $VODS; do i=$((i+1)); [ -s "vod$i.ts" ] && echo "file 'vod$i.ts'" >> list.txt; done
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
ffmpeg -hide_banner -stats_period 10 -re -fflags +genpts -f concat -safe 0 -i list.txt \
  -c:v libx264 -preset superfast -b:v 2500k -maxrate 2500k -bufsize 5000k \
  -vf scale=1280:720 -r 30 -g 60 \
  -c:a aac -b:a 128k -ar 44100 \
  -f flv "$OUT" 2>enc.log &
ENCPID=$!

PROBED=0; PROBEOK=0
while kill -0 $ENCPID 2>/dev/null; do
  sleep 20
  EL=$(( $(date +%s) - START ))
  if [ "$MODE" = test ] && [ "$PROBED" -lt 4 ] && [ "$EL" -ge $((90 + PROBED*60)) ]; then
    PROBED=$((PROBED+1))
    echo "readback probe $PROBED at t+${EL}s:"
    if timeout 20 ffmpeg -i rtmp://127.0.0.1/live/test -frames:v 30 -f null - 2>probe.err; then PROBEOK=1; echo "PROBE OK"; else echo "PROBE FAIL $PROBED"; tail -2 probe.err; fi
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
