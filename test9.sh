#!/usr/bin/env bash
set +x
sudo add-apt-repository -y ppa:obsproject/obs-studio > /dev/null 2>&1
sudo apt-get update -qq
sudo apt-get install -y -qq obs-studio xvfb ffmpeg libgl1-mesa-dri python3-websocket > /dev/null 2>&1
obs --version | head -1
nproc
# sample 1080p HEVC like the iPhone (about 2 Mbps), looped to local UDP
ffmpeg -y -loglevel error -f lavfi -i "testsrc2=size=1920x1080:rate=30" -f lavfi -i "sine=frequency=440" -t 20 -vf "noise=alls=12:allf=t" -c:v libx265 -preset ultrafast -b:v 2000k -x265-params log-level=error -pix_fmt yuv420p -c:a aac -ar 48000 -ac 1 -f mpegts /tmp/s.ts
ffmpeg -loglevel error -re -stream_loop -1 -i /tmp/s.ts -c copy -f mpegts "udp://127.0.0.1:5000?pkt_size=1316" &
mkdir -p ~/.config/obs-studio/basic/scenes ~/.config/obs-studio/basic/profiles/test /tmp/rec ~/.config/obs-studio/plugin_config/obs-websocket
echo '{"server_enabled":true,"server_port":4455,"auth_required":false,"alerts_enabled":false}' > ~/.config/obs-studio/plugin_config/obs-websocket/config.json
cat > ~/.config/obs-studio/global.ini <<EOF
[General]
FirstRun=true
BrowserHWAccel=false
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
RecQuality=Stream
StreamEncoder=x264
VBitrate=2500
ABitrate=160
Preset=superfast
EOF
python3 - <<'PY'
import json,os
u="https://tools.irl4.me/qlipz/topclips.html?channel=klamojino123&list=randommo&year=from2026&bg=2&fwd=nologo,new,bg=2,tr=zoom"
def item(n,i,x=0.0,y=0.0,b=2,bx=1280.0,by=720.0):
    return {"name":n,"id":i,"visible":True,"pos":{"x":x,"y":y},"scale":{"x":1.0,"y":1.0},"rot":0.0,"bounds_type":b,"bounds":{"x":bx,"y":by},"bounds_alignment":0,"align":5}
src=[{"id":"ffmpeg_source","name":"vid","versioned_id":"ffmpeg_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,"settings":{"is_local_file":False,"input":"udp://127.0.0.1:5000","input_format":"mpegts","close_when_inactive":False,"restart_on_activate":False,"reconnect_delay_sec":3}},
{"id":"browser_source","name":"brbpage","versioned_id":"browser_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,"settings":{"url":u,"width":1280,"height":720,"fps":30,"reroute_audio":True,"shutdown":True,"restart_when_active":False}},
{"id":"text_ft2_source_v2","name":"msg","versioned_id":"text_ft2_source_v2","enabled":True,"volume":1.0,"muted":False,"mixers":0,"settings":{"text":"Vuelvo enseguida","font":{"face":"DejaVu Sans","size":96,"style":"Bold","flags":1},"color1":4294967295,"color2":4294967295,"outline":True}},
{"id":"scene","name":"live","versioned_id":"scene","enabled":True,"settings":{"id_counter":1,"items":[item("vid",1)]}},
{"id":"scene","name":"brb","versioned_id":"scene","enabled":True,"settings":{"id_counter":2,"items":[item("brbpage",1),item("msg",2,160.0,300.0,0,0.0,0.0)]}}]
sc={"current_scene":"live","current_program_scene":"live","scene_order":[{"name":"live"},{"name":"brb"}],"name":"test","sources":src}
json.dump(sc,open(os.path.expanduser("~/.config/obs-studio/basic/scenes/test.json"),"w"))
PY
cat > /tmp/sw.py <<'PY'
import json,sys,websocket
ws=websocket.create_connection("ws://127.0.0.1:4455",timeout=10)
ws.recv(); ws.send(json.dumps({"op":1,"d":{"rpcVersion":1}})); ws.recv()
ws.send(json.dumps({"op":6,"d":{"requestType":"SetCurrentProgramScene","requestId":"1","requestData":{"sceneName":sys.argv[1]}}}))
print(ws.recv()[:120])
PY
export LIBGL_ALWAYS_SOFTWARE=1
xvfb-run -a -s "-screen 0 1280x720x24" obs --collection test --profile test --startrecording --disable-shutdown-check --disable-updater > /tmp/obs.log 2>&1 &
sleep 5
for i in 1 2 3; do sleep 60; echo "--- LIVE scene min $i"; top -b -n1 | head -12 | tail -5; done
python3 /tmp/sw.py brb
for i in 1 2 3; do sleep 60; echo "--- BRB scene min $i"; top -b -n1 | head -12 | tail -5; done
python3 /tmp/sw.py live
for i in 1 2; do sleep 60; echo "--- back LIVE min $i"; top -b -n1 | head -12 | tail -5; done
pkill -INT obs || true
sleep 6
grep -iE 'skipped|dropped|lagged|Output.*stopped' /tmp/obs.log | head -8
ls -la /tmp/rec
