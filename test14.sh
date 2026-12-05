#!/usr/bin/env bash
set +x
sudo add-apt-repository -y ppa:obsproject/obs-studio > /dev/null 2>&1
sudo apt-get update -qq
sudo apt-get install -y -qq obs-studio xvfb ffmpeg libgl1-mesa-dri python3-websocket curl ca-certificates nginx libnginx-mod-rtmp > /dev/null 2>&1
if [ "${STREAM_TO_TWITCH:-no}" != "yes" ]; then
  printf 'rtmp { server { listen 1935; application live { live on; record off; } } }\n' | sudo tee /etc/nginx/rtmp.conf
  echo 'include /etc/nginx/rtmp.conf;' | sudo tee -a /etc/nginx/nginx.conf
  sudo nginx || { echo "FATAL: nginx start failed"; exit 1; }
  for n in $(seq 1 15); do ss -ltn 2>/dev/null | grep -q ':1935' && break; sleep 1; done
  ss -ltn | grep ':1935' || { echo "FATAL: port 1935 not listening"; exit 1; }
fi
obs --version | head -1
# NOALBS linux binary
mkdir -p /tmp/noalbs && cd /tmp/noalbs
curl -sL -o n.tgz https://github.com/NOALBS/nginx-obs-automatic-low-bitrate-switching/releases/download/v2.21.1/noalbs-v2.21.1-x86_64-unknown-linux-musl.tar.gz
tar xzf n.tgz && mv noalbs-*/noalbs ./noalbs && chmod +x ./noalbs && ls -la
find . -type f -name 'noalbs*' -exec chmod +x {} \; -exec ls -la {} \;
cd /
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
python3 - <<'PYSVC'
import json,os
if os.environ.get("STREAM_TO_TWITCH")=="yes" and os.environ.get("TWITCH_STREAM_KEY"):
    srv="rtmp://live.twitch.tv/app"; key=os.environ["TWITCH_STREAM_KEY"]; mode="TWITCH"
else:
    srv="rtmp://127.0.0.1/live"; key="test"; mode="LOCAL"
json.dump({"settings":{"server":srv,"key":key,"use_auth":False},"type":"rtmp_custom"},open(os.path.expanduser("~/.config/obs-studio/basic/profiles/test/service.json"),"w"))
print("stream service configured mode=",mode,"(key not shown)")
PYSVC
python3 - <<'PY'
import json,os
u="https://tools.irl4.me/qlipz/topclips.html?channel=klamojino123&list=randommo&year=from2026&bg=2&fwd=nologo,new,bg=2,tr=zoom"
def item(n,i,x=0.0,y=0.0,b=2,bx=1280.0,by=720.0):
    return {"name":n,"id":i,"visible":True,"pos":{"x":x,"y":y},"scale":{"x":1.0,"y":1.0},"rot":0.0,"bounds_type":b,"bounds":{"x":bx,"y":by},"bounds_alignment":0,"align":5}
def txt(n,t):
    return {"id":"text_ft2_source_v2","name":n,"versioned_id":"text_ft2_source_v2","enabled":True,"volume":1.0,"muted":False,"mixers":0,"settings":{"text":t,"font":{"face":"DejaVu Sans","size":96,"style":"Bold","flags":1},"color1":4294967295,"color2":4294967295,"outline":True}}
src=[{"id":"ffmpeg_source","name":"vid","versioned_id":"ffmpeg_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,"settings":{"is_local_file":False,"input":os.environ.get("PLAYER_URL1",""),"input_format":"","buffering_mb":4,"close_when_inactive":False,"restart_on_activate":False,"reconnect_delay_sec":3}},
{"id":"browser_source","name":"brbpage","versioned_id":"browser_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,"settings":{"url":u,"width":1280,"height":720,"fps":30,"reroute_audio":True,"shutdown":True,"restart_when_active":False}},
txt("msg","Vuelvo enseguida"),
txt("lowmsg","Senal baja"),
txt("privmsg","Privacidad"),
{"id":"color_source_v3","name":"bg","versioned_id":"color_source_v3","enabled":True,"volume":1.0,"muted":False,"mixers":0,"settings":{"color":4278190080}},
{"id":"scene","name":"live","versioned_id":"scene","enabled":True,"settings":{"id_counter":1,"items":[item("vid",1)]}},
{"id":"scene","name":"low","versioned_id":"scene","enabled":True,"settings":{"id_counter":2,"items":[item("vid",1),item("lowmsg",2,300.0,300.0,0,0.0,0.0)]}},
{"id":"scene","name":"brb","versioned_id":"scene","enabled":True,"settings":{"id_counter":2,"items":[item("brbpage",1),item("msg",2,160.0,300.0,0,0.0,0.0)]}},
{"id":"scene","name":"privacy","versioned_id":"scene","enabled":True,"settings":{"id_counter":2,"items":[item("bg",1),item("privmsg",2,280.0,300.0,0,0.0,0.0)]}}]
sc={"current_scene":"live","current_program_scene":"live","scene_order":[{"name":"live"},{"name":"low"},{"name":"brb"},{"name":"privacy"}],"name":"test","sources":src}
json.dump(sc,open(os.path.expanduser("~/.config/obs-studio/basic/scenes/test.json"),"w"))
PY
cat > /tmp/getscene.py <<'PY'
import json,websocket
try:
    ws=websocket.create_connection("ws://127.0.0.1:4455",timeout=5)
    ws.recv(); ws.send(json.dumps({"op":1,"d":{"rpcVersion":1}})); ws.recv()
    ws.send(json.dumps({"op":6,"d":{"requestType":"GetCurrentProgramScene","requestId":"1","requestData":{}}}))
    r=json.loads(ws.recv()); print(r["d"]["responseData"]["sceneName"])
    ws.close()
except Exception as e:
    print("ERR",e)
PY
cat > /tmp/wscmd.py <<'PYWS'
import json,sys,websocket
try:
    ws=websocket.create_connection("ws://127.0.0.1:4455",timeout=8)
    ws.recv(); ws.send(json.dumps({"op":1,"d":{"rpcVersion":1}})); ws.recv()
    rd={"inputName":sys.argv[2]} if len(sys.argv)>2 else {}
    ws.send(json.dumps({"op":6,"d":{"requestType":sys.argv[1],"requestId":"1","requestData":rd}}))
    r=json.loads(ws.recv()); st=r["d"].get("requestStatus",{})
    print(sys.argv[1], "result=", st.get("result"), "code=", st.get("code"), "data=", r["d"].get("responseData"))
    ws.close()
except Exception as e:
    print("ERR",e)
PYWS
# fake nginx stats server
cat > /tmp/stats.py <<'PY'
from http.server import BaseHTTPRequestHandler,HTTPServer
class H(BaseHTTPRequestHandler):
    def do_GET(self):
        try: body=open('/tmp/stat.xml','rb').read()
        except Exception: body=b''
        self.send_response(200); self.send_header('Content-Type','text/xml'); self.send_header('Content-Length',str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self,*a): pass
HTTPServer(('127.0.0.1',8888),H).serve_forever()
PY
python3 -c "
import json
cfg={
 'user':{'name':'test'},
 'switcher':{'bitrateSwitcherEnabled':True,'onlySwitchWhenStreaming':False,'instantlySwitchOnRecover':True,'autoSwitchNotification':False,'retryAttempts':3,
   'triggers':{'low':1000,'offline':0},
   'switchingScenes':{'normal':'live','low':'low','offline':'brb'},
   'streamServers':[{'streamServer':{'type':'Nginx','statsUrl':'http://127.0.0.1:8888/stat','application':'publish','key':'live'},'name':'local','priority':0,'enabled':True}]},
 'software':{'type':'Obs','host':'127.0.0.1','port':4455},
 'optionalScenes':{'privacy':'privacy'},
 'chat':{'platform':'Twitch','username':'klamojino123','admins':['klamojino123'],'ignoreUsers':[],'language':'ES','prefix':'!','enablePublicCommands':False,'enableModCommands':False,'enableAutoStopStreamOnHostOrRaid':False,'announceRaidOnAutoStop':False,'commands':{'LiveScene':{'alias':['l']},'PrivacyScene':{'alias':['p']},'Switch':{'alias':['sw']},'Bitrate':{'alias':['b']},'Fix':{'alias':['f']},'Refresh':{'alias':['r']}}},
 'optionalOptions':{'twitchTranscodingCheck':False,'twitchTranscodingRetries':5,'twitchTranscodingDelaySeconds':15,'offlineTimeout':None,'recordWhileStreaming':False,'switchToStartingSceneOnStreamStart':False,'switchFromStartingSceneToLiveScene':False},
 'logToFile': False}
json.dump(cfg,open('/tmp/noalbs/config.json','w'),indent=1)
print(open('/tmp/noalbs/config.json').read())
"
statxml() { printf '<rtmp><server><application><name>publish</name><live><stream><name>live</name><bw_video>%s</bw_video><meta><video><width>1920</width><height>1080</height><frame_rate>30</frame_rate><codec>H265</codec></video><audio><codec>AAC</codec></audio></meta>%s</stream></live></application></server></rtmp>' "$1" "$2" > /tmp/stat.xml; }
statxml 2500000 '<active/>'
python3 /tmp/stats.py &
export LIBGL_ALWAYS_SOFTWARE=1
xvfb-run -a -s "-screen 0 1280x720x24" obs --collection test --profile test --startrecording --startstreaming --disable-shutdown-check --disable-updater > /tmp/obs.log 2>&1 &
echo "$(date +%s)" > /tmp/rec0
sleep 12
python3 /tmp/getscene.py
cd /tmp/noalbs
TWITCH_BOT_USERNAME=klamobot TWITCH_BOT_OAUTH="$TWITCH_BOT_OAUTH" RUST_LOG=info ./noalbs > /tmp/noalbs.log 2>&1 &
cd /
sleep 10
echo "=== noalbs startup"; head -30 /tmp/noalbs.log
phase() { echo "--- phase $1"; for i in 1 2 3 4 5 6; do sleep 10; line="$(date +%s) $(date +%H:%M:%S) scene=$(python3 /tmp/getscene.py)"; echo "$line"; echo "$line" >> /tmp/scenes.log; done; top -b -n1 | head -12 | tail -5; }
echo "=== WATCH WINDOW OPEN (Daniel can type commands in Twitch chat now)"
( for i in $(seq 1 19); do echo "--- media status $i"; python3 /tmp/wscmd.py GetMediaInputStatus vid; sleep 30; done ) &
echo "stream output started via --startstreaming at OBS launch"
sleep 5; for i in 1 2 3 4 5 6; do python3 /tmp/wscmd.py GetStreamStatus; sleep 5; done
if [ "${STREAM_TO_TWITCH:-no}" != "yes" ]; then
  if timeout 20 ffmpeg -i rtmp://127.0.0.1/live/test -frames:v 30 -f null - 2>probe.err; then echo "LOCAL PROBE OK"; else echo "LOCAL PROBE FAIL"; tail -2 probe.err; fi
fi
echo "--- obs.log rtmp lines"; grep -iE 'rtmp|connect|error|stream' /tmp/obs.log | grep -vi websocket | tail -20
for i in $(seq 1 60); do sleep 10; line="$(date +%s) $(date +%H:%M:%S) scene=$(python3 /tmp/getscene.py)"; echo "$line"; echo "$line" >> /tmp/scenes.log; done
echo "stopping stream output"; python3 /tmp/wscmd.py StopStream; sleep 8
top -b -n1 | head -12 | tail -5
echo "=== noalbs log tail"; tail -60 /tmp/noalbs.log
python3 - <<'PYN3'
import subprocess, os
rec0 = int(open('/tmp/rec0').read().strip())
rows = [l.split() for l in open('/tmp/scenes.log')]
mkvs = sorted(f for f in os.listdir('/tmp/rec') if f.endswith('.mkv'))
print('mkvs found:', mkvs)
mkv = '/tmp/rec/' + mkvs[-1]
os.makedirs('/tmp/obsmedia', exist_ok=True)
changes = []
prev = None
for ep, hh, kv in rows:
    sc = kv.split('=',1)[1]
    if sc != prev and not sc.startswith('ERR'):
        changes.append((int(ep), hh, sc)); prev = sc
print('changes:', changes)
for i,(ep,hh,sc) in enumerate(changes[:6]):
    off = max(1, ep - rec0 + 3)
    subprocess.run(['ffmpeg','-y','-loglevel','error','-ss',str(off),'-i',mkv,'-frames:v','1','-vf','scale=640:-1','-q:v','8','/tmp/obsmedia/chat-%d-%s.jpg' % (i, sc)])
    print('frame', i, sc, 'at', off)
if len(changes) >= 2:
    ep, hh, sc = changes[1]
    off = max(1, ep - rec0 - 8)
    subprocess.run(['ffmpeg','-y','-loglevel','error','-ss',str(off),'-t','16','-i',mkv,'-vf','scale=640:-2','-c:v','libx264','-preset','veryfast','-crf','30','-c:a','aac','-b:a','64k','-movflags','+faststart','/tmp/obsmedia/chat-switch.mp4'])
    print('clip at', off)
PYN3
ls -la /tmp/obsmedia
cd "$GITHUB_WORKSPACE" || exit 1
mkdir -p media
cp /tmp/obsmedia/* media/ 2>/dev/null
cp /tmp/scenes.log media/chat-scenes.txt 2>/dev/null
cp /tmp/noalbs.log media/chat-noalbs.log 2>/dev/null
git config user.name bot; git config user.email bot@users.noreply.github.com; git pull -q --rebase
git add media && git commit -qm "media test13" && git push -q && echo PUSHED
pkill -INT obs || true
pkill -f 'noalbs$' || pkill noalbs || true
sleep 5
grep -iE 'skipped|dropped|lagged' /tmp/obs.log | head -5
ls -la /tmp/rec
