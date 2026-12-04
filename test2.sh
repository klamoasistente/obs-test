#!/usr/bin/env bash
set +x
DUR=${DURATION:-600}
sudo apt-get update -qq
sudo apt-get install -y -qq obs-studio xvfb ffmpeg libgl1-mesa-dri > /dev/null 2>&1
nproc; free -m | head -2
ffmpeg -hide_banner -protocols 2>/dev/null | grep -ci srt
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
python3 - <<'PY'
import json,os
sc={"current_scene":"S","current_program_scene":"S","scene_order":[{"name":"S"}],"name":"test",
"sources":[{"id":"ffmpeg_source","name":"vid","versioned_id":"ffmpeg_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,
"settings":{"is_local_file":False,"input":os.environ["PLAYER_URL"],"input_format":"","close_when_inactive":False,"restart_on_activate":False,"reconnect_delay_sec":3}},
{"id":"scene","name":"S","versioned_id":"scene","enabled":True,"settings":{"id_counter":1,"items":[{"name":"vid","id":1,"visible":True,"pos":{"x":0.0,"y":0.0},"scale":{"x":1.0,"y":1.0},"rot":0.0,"bounds_type":2,"bounds":{"x":1280.0,"y":720.0},"bounds_alignment":0,"align":5}]}}]}
json.dump(sc,open(os.path.expanduser("~/.config/obs-studio/basic/scenes/test.json"),"w"))
PY
export LIBGL_ALWAYS_SOFTWARE=1
xvfb-run -a -s "-screen 0 1280x720x24" obs --collection test --profile test --startrecording --disable-shutdown-check --disable-updater > /tmp/obs.log 2>&1 &
for i in $(seq 1 $((DUR/60))); do sleep 60; echo "--- min $i"; top -b -n1 | head -12 | tail -6; ls -la /tmp/rec | tail -1; done
pkill -INT obs || true
sleep 6
grep -vE 'input|http|srt://' /tmp/obs.log | tail -50
ls -la /tmp/rec
