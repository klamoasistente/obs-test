#!/usr/bin/env bash
set -x
sudo apt-get update -qq
sudo apt-get install -y -qq obs-studio xvfb ffmpeg mesa-utils libgl1-mesa-dri
obs --version || true
ffmpeg -hide_banner -protocols 2>/dev/null | grep -i srt || echo "NO SRT in ffmpeg"
nproc; free -m
ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc2=size=1280x720:rate=30 -f lavfi -i sine=frequency=440 -t 30 -c:v libx264 -preset veryfast -c:a aac /tmp/test.mp4
mkdir -p ~/.config/obs-studio/basic/scenes ~/.config/obs-studio/basic/profiles/test /tmp/rec
cat > ~/.config/obs-studio/global.ini <<EOF
[General]
FirstRun=true
[Basic]
Profile=test
ProfileDir=test
SceneCollection=test
SceneCollectionFile=test
EOF
cat > ~/.config/obs-studio/basic/profiles/test/basic.ini <<EOF
[General]
Name=test
[Video]
BaseCX=1280
BaseCY=720
OutputCX=1280
OutputCY=720
FPSType=0
FPSCommon=30
[Output]
Mode=Simple
[SimpleOutput]
FilePath=/tmp/rec
RecFormat2=mkv
RecQuality=Small
RecEncoder=x264
EOF
cat > ~/.config/obs-studio/basic/scenes/test.json <<EOF
{"current_scene":"S","current_program_scene":"S","scene_order":[{"name":"S"}],"name":"test","sources":[{"id":"ffmpeg_source","name":"vid","versioned_id":"ffmpeg_source","enabled":true,"volume":1.0,"muted":false,"mixers":255,"settings":{"is_local_file":true,"local_file":"/tmp/test.mp4","looping":true}},{"id":"scene","name":"S","versioned_id":"scene","enabled":true,"settings":{"id_counter":1,"items":[{"name":"vid","id":1,"visible":true,"pos":{"x":0.0,"y":0.0},"scale":{"x":1.0,"y":1.0},"rot":0.0,"bounds_type":0,"align":5}]}}]}
EOF
export LIBGL_ALWAYS_SOFTWARE=1
xvfb-run -a -s "-screen 0 1280x720x24" obs --collection test --profile test --startrecording --disable-shutdown-check --disable-updater > /tmp/obs.log 2>&1 &
sleep 25
pkill -INT obs || true
sleep 5
tail -n 60 /tmp/obs.log
ls -la /tmp/rec
for f in /tmp/rec/*; do ffprobe -hide_banner "$f"; done
test -n "$(ls /tmp/rec)"
