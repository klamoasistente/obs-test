#!/usr/bin/env bash
set +x
sudo apt-get update -qq
sudo apt-get install -y -qq ffmpeg > /dev/null 2>&1
U="$PLAYER_URL"
H=${U#*://}; H=${H%%[?/]*}; HOST=${H%%:*}; PORT=${H##*:}
echo "port: $PORT"
getent hosts "$HOST" > /dev/null && echo "dns ok" || echo "dns FAIL"
for i in 1 2 3; do
  echo "=== debug attempt $i"
  timeout 30 ffmpeg -hide_banner -nostdin -loglevel debug -i "$U" -t 8 -f null - 2>&1 | sed -E "s#srt://[^ ]*#<url>#g; s#$HOST#<host>#g; s#streamid=[^& ]*#streamid=<x>#g" | grep -iE 'libsrt|srt|reject|rejected|connect|timeout|error|REJ|stream' | head -15
  sleep 5
done
