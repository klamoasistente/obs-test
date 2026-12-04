#!/usr/bin/env bash
set +x
DUR=${DURATION:-240}
sudo add-apt-repository -y ppa:obsproject/obs-studio > /dev/null 2>&1
sudo apt-get update -qq
sudo apt-get install -y -qq obs-studio xvfb ffmpeg libgl1-mesa-dri > /dev/null 2>&1
obs --version
find / -iname '*obs-browser*' -not -path '/proc/*' 2>/dev/null | head -5
nproc; free -m | head -2
mkdir -p ~/.config/obs-studio/basic/scenes ~/.config/obs-studio/basic/profiles/test /tmp/rec
cat > ~/.config/obs-studio/global.ini <<EOF
[General]
FirstRun=true
BrowserHWAccel=false
EnableBrowserHardwareAcceleration=false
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
u="https://tools.irl4.me/qlipz/topclips.html?channel=klamojino123&list=randommo&year=from2026&bg=2&fwd=nologo,new,bg=2,tr=zoom"
sc={"current_scene":"S","current_program_scene":"S","scene_order":[{"name":"S"}],"name":"test",
"sources":[{"id":"browser_source","name":"brb","versioned_id":"browser_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,
"settings":{"url":u,"width":1280,"height":720,"fps":30,"reroute_audio":True,"shutdown":False,"restart_when_active":False}},
{"id":"text_ft2_source_v2","name":"msg","versioned_id":"text_ft2_source_v2","enabled":True,"volume":1.0,"muted":False,"mixers":0,"settings":{"text":"Vuelvo enseguida","font":{"face":"DejaVu Sans","size":96,"style":"Bold","flags":1},"color1":4294967295,"color2":4294967295,"outline":True}},
{"id":"scene","name":"S","versioned_id":"scene","enabled":True,"settings":{"id_counter":2,"items":[{"name":"brb","id":1,"visible":True,"pos":{"x":0.0,"y":0.0},"scale":{"x":1.0,"y":1.0},"rot":0.0,"bounds_type":2,"bounds":{"x":1280.0,"y":720.0},"bounds_alignment":0,"align":5},{"name":"msg","id":2,"visible":True,"pos":{"x":160.0,"y":300.0},"scale":{"x":1.0,"y":1.0},"rot":0.0,"bounds_type":0,"bounds":{"x":0.0,"y":0.0},"bounds_alignment":0,"align":5}]}}]}
json.dump(sc,open(os.path.expanduser("~/.config/obs-studio/basic/scenes/test.json"),"w"))
PY
export LIBGL_ALWAYS_SOFTWARE=1
xvfb-run -a -s "-screen 0 1280x720x24" obs --collection test --profile test --startrecording --disable-shutdown-check --disable-updater > /tmp/obs.log 2>&1 &
for i in $(seq 1 $((DUR/60))); do sleep 60; echo "--- min $i"; top -b -n1 | head -14 | tail -8; ls -la /tmp/rec | tail -1; done
pkill -INT obs || true
sleep 6
grep -iE 'browser|cef|chrom|module|plugin' /tmp/obs.log | grep -vi 'http' | head -20
grep -vE 'http|srt://' /tmp/obs.log | tail -25
ls -la /tmp/rec
F=$(ls /tmp/rec/*.mkv | head -1)
ffmpeg -y -loglevel error -ss 225 -i "$F" -frames:v 1 -vf scale=640:-1 -q:v 8 /tmp/f.jpg
ls -la /tmp/f.jpg
ffmpeg -y -loglevel error -ss 200 -t 10 -i "$F" -vf scale=640:-2 -c:v libx264 -preset veryfast -crf 30 -c:a aac -b:a 64k -movflags +faststart /tmp/brb.mp4
ls -la /tmp/brb.mp4
mkdir -p media && cp /tmp/brb.mp4 media/brb.mp4 && cp /tmp/f.jpg media/brb.jpg
git config user.name bot; git config user.email bot@users.noreply.github.com; git pull -q --rebase
git add media && git commit -qm "media" && git push -q && echo PUSHED
