#!/usr/bin/env bash
# OBS en la nube permanente: OBS + NOALBS (klamobot) + fuentes SRT/VOD + salida local nginx
# MODE=irl    : fuente vid = SRT PLAYER_URL1 (PC de Daniel via irl.com.de Stream 1)
# MODE=replay : bucle de VODs -> nginx src -> fuente vods en OBS
# GOLIVE=yes  : nginx empuja la salida a Twitch (rtmp push, sin recodificar)
# ENDHHMM opcional (HHMM UTC): si se pasa, el run NO relanza sucesor al terminar
set -u
[ -n "${PLAYER_URL_PC:-}" ] && export PLAYER_URL1="$PLAYER_URL_PC"
[ -n "${STATS_URL_PC:-}" ] && export STATS_URL1="$STATS_URL_PC"
case "${PLAYER_URL1:-}" in *://*|"") ;; *) export PLAYER_URL1="srt://$PLAYER_URL1"; echo "PLAYER_URL1 sin esquema, asumo srt://";; esac
case "${PLAYER_URL_MOB:-}" in *://*|"") ;; *) export PLAYER_URL_MOB="srt://$PLAYER_URL_MOB"; echo "PLAYER_URL_MOB sin esquema, asumo srt://";; esac
MODE="${MODE:-irl}"
GOLIVE="${GOLIVE:-no}"
MAXMIN="${MAXMIN:-345}"
cd "$GITHUB_WORKSPACE" 2>/dev/null || cd /tmp
echo "=== obs-cloud MODE=$MODE GOLIVE=$GOLIVE $(date -u) ==="

# ENDHHMM (HHMM UTC): recorta MAXMIN para terminar a esa hora; si ya paso, salir
if [ -n "${ENDHHMM:-}" ]; then
  e=${ENDHHMM//:/}; en=$((10#$e)); nw=$((10#$(date -u +%H%M)))
  [ $en -le $nw ] && en=$((en+2400))
  rem=$(( (en/100*60 + en%100) - (nw/100*60 + nw%100) ))
  echo "ENDHHMM=$ENDHHMM: quedan ${rem} min"
  [ $rem -le 5 ] && { echo "END already reached, exit"; exit 0; }
  [ $rem -lt $MAXMIN ] && MAXMIN=$rem
fi

sudo add-apt-repository -y ppa:obsproject/obs-studio > /dev/null 2>&1
sudo apt-get update -qq
sudo apt-get install -y -qq obs-studio xvfb ffmpeg libgl1-mesa-dri python3-websocket python3-pip curl ca-certificates nginx libnginx-mod-rtmp > /dev/null 2>&1
pip install --break-system-packages -q yt-dlp

# --- nginx: app src (fuentes internas) + app live (salida; push a Twitch si GOLIVE) ---
# nginx SOLO local: la salida a Twitch la hace un ffmpeg relevo que se arranca/para con !on / !off
printf 'rtmp { server { listen 1935; chunk_size 4096; application src { live on; record off; } application live { live on; record off; } } }\n' | sudo tee /etc/nginx/rtmp.conf
grep -q 'rtmp.conf' /etc/nginx/nginx.conf || echo 'include /etc/nginx/rtmp.conf;' | sudo tee -a /etc/nginx/nginx.conf
sudo nginx || { echo "FATAL: nginx start failed"; exit 1; }
sudo sysctl -w net.core.rmem_max=67108864 net.core.rmem_default=8388608 net.core.wmem_max=67108864 net.core.wmem_default=8388608 > /dev/null && echo "UDP buffers OK"
for n in $(seq 1 15); do ss -ltn 2>/dev/null | grep -q ':1935' && break; sleep 1; done
ss -ltn | grep ':1935' || { echo "FATAL: port 1935 not listening"; exit 1; }

# --- VOD pipeline (modo replay): descarga, remux y bucle hacia rtmp://127.0.0.1/src/vods ---
vodloop() {
  mkdir -p vod && cd vod
  VODS="v2948056239 v2945473283 v2946352364"
  rm -f *.ts list.txt
  i=0
  for V in $VODS; do
    i=$((i+1))
    f="vod$i"
    echo "=== download $V"
    yt-dlp -q --no-warnings -f "best[height<=720]" -o "$f.mp4" "https://www.twitch.tv/videos/${V#v}" || \
    yt-dlp -q --no-warnings --downloader ffmpeg -f "best[height<=720]" -o "$f.mp4" "https://www.twitch.tv/videos/${V#v}" || { echo "DROP $V (download)"; continue; }
    ffmpeg -y -loglevel error -i "$f.mp4" -c copy -bsf:v h264_mp4toannexb -bsf:a aac_adtstoasc -fflags +genpts -avoid_negative_ts make_zero "$f.ts" || { echo "DROP $V (remux)"; continue; }
    dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$f.ts" | cut -d. -f1)
    [ "${dur:-0}" -ge 60 ] || { echo "DROP $V (dur=$dur)"; continue; }
    yavg=$( (for t in 30 120 300; do ffmpeg -hide_banner -ss $t -i "$f.ts" -frames:v 1 -vf "signalstats,metadata=print:key=lavfi.signalstats.YAVG" -f null - 2>&1 | grep -o 'YAVG=[0-9.]*' | cut -d= -f2; done) | awk '{s+=$1;n++} END{ if(n) printf "%d", s/n; else print 99}')
    echo "LUMA $V yavg=$yavg"
    [ "${yavg:-99}" -ge 25 ] || { echo "DROP $V (negro, luma=$yavg)"; rm -f "$f.mp4" "$f.ts"; continue; }
    rm -f "$f.mp4"
    echo "OK $f.ts dur=${dur}s"
    echo "file '$PWD/$f.ts'" >> list.txt
  done
  [ -s list.txt ] || { echo "FATAL: no VODs"; return 1; }
  while :; do
    ffmpeg -hide_banner -loglevel error -stats_period 30 -re -fflags +genpts -f concat -safe 0 -i list.txt \
      -c:v libx264 -preset superfast -b:v 2500k -maxrate 2500k -bufsize 5000k \
      -c:a aac -b:a 128k -ar 44100 -g 60 -f mpegts "udp://127.0.0.1:1234?pkt_size=1316"
    echo "VOD LOOP ENDED, restarting in 5s"; sleep 5
  done
}
if [ "$MODE" = replay ]; then
  vodloop > /tmp/vodloop.log 2>&1 &
  echo "vodloop lanzado, esperando seÃ±al..."
  for n in $(seq 1 60); do
    sleep 5
    if grep -q "^OK " /tmp/vodloop.log 2>/dev/null; then sleep 8; echo "VODS PROBE OK (udp)"; break; fi
    [ "$n" = 60 ] && echo "WARN: vods aÃºn no legibles"
  done
fi

# --- fuentes SRT -> RTMP local (el Media Source de OBS no decodifica SRT de IRL4.me) ---
cat > /tmp/pull.sh <<'PULL'
#!/bin/bash
while :; do
  ffmpeg -hide_banner -loglevel error -timeout 8000000 -fflags +genpts -i "$2" -c:v copy -c:a aac -b:a 128k -ar 44100 -ac 2 -af aresample=44100:async=1000:first_pts=0 -f mpegts "udp://127.0.0.1:$3?pkt_size=1316" &
  echo $! > "/tmp/pull_$1.pid"
  wait $!
  echo "pull $1 caido, reintento en 3s"; sleep 3
done
PULL
chmod +x /tmp/pull.sh
VID_INPUT="${PLAYER_URL1:-}"
if [ "${PLAYER_URL1:-}" != "" ] && [ "${PLAYER_URL1#srt://}" != "$PLAYER_URL1" ]; then
  VID_INPUT="udp://127.0.0.1:1235?fifo_size=50000000&overrun_nonfatal=1&buffer_size=67108864"
  nohup /tmp/pull.sh pc "$PLAYER_URL1" 1235 > /tmp/pull_pc.log 2>&1 &
  echo "SRT->RTMP PC -> $VID_INPUT"
fi
VID2_INPUT="${PLAYER_URL_MOB:-}"
if [ -n "${PLAYER_URL_MOB:-}" ] && [ "${PLAYER_URL_MOB#srt://}" != "$PLAYER_URL_MOB" ]; then
  VID2_INPUT="udp://127.0.0.1:1236?fifo_size=50000000&overrun_nonfatal=1&buffer_size=67108864"
  nohup /tmp/pull.sh mob "$PLAYER_URL_MOB" 1236 > /tmp/pull_mob.log 2>&1 &
  echo "SRT->RTMP movil -> $VID2_INPUT"
fi
export VID_INPUT VID2_INPUT

# --- OBS profile ---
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
# servicio de salida: SIEMPRE local nginx (el push a Twitch lo hace nginx)
python3 - <<'PYSVC'
import json,os
json.dump({"settings":{"server":"rtmp://127.0.0.1/live","key":"main","use_auth":False},"type":"rtmp_custom"},open(os.path.expanduser("~/.config/obs-studio/basic/profiles/test/service.json"),"w"))
print("stream service -> local nginx (push twitch:", os.environ.get("GOLIVE"),")")
PYSVC
python3 - <<'PY'
import json,os
u="https://tools.irl4.me/qlipz/topclips.html?channel=klamojino123&list=randommo&year=from2026&bg=2&fwd=nologo,new,bg=2,tr=zoom"
marcador="https://marcador.danicoquete.workers.dev/"
mode=os.environ.get("MODE","irl")
def item(n,i,x=0.0,y=0.0,b=2,bx=1280.0,by=720.0):
    return {"name":n,"id":i,"visible":True,"pos":{"x":x,"y":y},"scale":{"x":1.0,"y":1.0},"rot":0.0,"bounds_type":b,"bounds":{"x":bx,"y":by},"bounds_alignment":0,"align":5}
def txt(n,t):
    return {"id":"text_ft2_source_v2","name":n,"versioned_id":"text_ft2_source_v2","enabled":True,"volume":1.0,"muted":False,"mixers":0,"settings":{"text":t,"font":{"face":"DejaVu Sans","size":96,"style":"Bold","flags":1},"color1":4294967295,"color2":4294967295,"outline":True}}
src=[{"id":"ffmpeg_source","name":"vid","versioned_id":"ffmpeg_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,"settings":{"is_local_file":False,"input":os.environ.get("VID_INPUT") or os.environ.get("PLAYER_URL1",""),"input_format":"mpegts" if (os.environ.get("VID_INPUT","").startswith("udp") ) else "","buffering_mb":4,"close_when_inactive":False,"restart_on_activate":False,"reconnect_delay_sec":3}},
{"id":"ffmpeg_source","name":"vods","versioned_id":"ffmpeg_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,"settings":{"is_local_file":False,"input":"udp://127.0.0.1:1234?fifo_size=50000000&overrun_nonfatal=1&buffer_size=67108864","input_format":"mpegts","buffering_mb":4,"close_when_inactive":False,"restart_on_activate":False,"reconnect_delay_sec":3}},
{"id":"ffmpeg_source","name":"vid2","versioned_id":"ffmpeg_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,"settings":{"is_local_file":False,"input":os.environ.get("VID2_INPUT") or os.environ.get("PLAYER_URL_MOB",""),"input_format":"","buffering_mb":4,"close_when_inactive":False,"restart_on_activate":False,"reconnect_delay_sec":3}},
{"id":"browser_source","name":"brbpage","versioned_id":"browser_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,"settings":{"url":u,"width":1280,"height":720,"fps":30,"reroute_audio":True,"shutdown":True,"restart_when_active":False}},
{"id":"browser_source","name":"marcador","versioned_id":"browser_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,"settings":{"url":marcador,"width":1280,"height":720,"fps":30,"reroute_audio":True,"shutdown":True,"restart_when_active":False}},
{"id":"browser_source","name":"startingpg","versioned_id":"browser_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,"settings":{"is_local_file":True,"local_file":os.path.join(os.environ.get("GITHUB_WORKSPACE","/tmp"),"starting.html"),"width":1280,"height":720,"fps":30,"reroute_audio":True,"shutdown":False,"restart_when_active":False}},
{"id":"browser_source","name":"seover","versioned_id":"browser_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,"settings":{"url":os.environ.get("SE_OVERLAY_URL") or "about:blank","width":1280,"height":720,"fps":30,"reroute_audio":True,"shutdown":False,"restart_when_active":False}},
{"id":"browser_source","name":"selive","versioned_id":"browser_source","enabled":True,"volume":1.0,"muted":False,"mixers":255,"settings":{"url":os.environ.get("SE_LIVE_URL") or "about:blank","width":1280,"height":720,"fps":30,"reroute_audio":True,"shutdown":False,"restart_when_active":False}},
txt("msg","Vuelvo enseguida"),
txt("lowmsg","Senal baja"),
txt("privmsg","Privacidad"),
{"id":"color_source_v3","name":"bg","versioned_id":"color_source_v3","enabled":True,"volume":1.0,"muted":False,"mixers":0,"settings":{"color":4278190080}},
{"id":"scene","name":"live","versioned_id":"scene","enabled":True,"settings":{"id_counter":2,"items":[item("vid",1),item("seover",2)]}},
{"id":"scene","name":"replay","versioned_id":"scene","enabled":True,"settings":{"id_counter":2,"items":[item("vods",1),item("seover",2)]}},
{"id":"scene","name":"starting","versioned_id":"scene","enabled":True,"settings":{"id_counter":1,"items":[item("startingpg",1)]}},
{"id":"scene","name":"pc","versioned_id":"scene","enabled":True,"settings":{"id_counter":3,"items":[item("vid",1),item("seover",2),item("selive",3)]}},
{"id":"scene","name":"futbol","versioned_id":"scene","enabled":True,"settings":{"id_counter":3,"items":[item("vid",1),item("marcador",2),item("seover",3)]}},
{"id":"scene","name":"irl","versioned_id":"scene","enabled":True,"settings":{"id_counter":2,"items":[item("vid2",1),item("seover",2)]}},
{"id":"scene","name":"low","versioned_id":"scene","enabled":True,"settings":{"id_counter":2,"items":[item("vid",1),item("lowmsg",2,300.0,300.0,0,0.0,0.0)]}},
{"id":"scene","name":"brb","versioned_id":"scene","enabled":True,"settings":{"id_counter":2,"items":[item("brbpage",1),item("msg",2,160.0,300.0,0,0.0,0.0)]}},
{"id":"scene","name":"privacy","versioned_id":"scene","enabled":True,"settings":{"id_counter":2,"items":[item("bg",1),item("privmsg",2,280.0,300.0,0,0.0,0.0)]}}]
start="replay" if mode=="replay" else "live"
sc={"current_scene":start,"current_program_scene":start,"scene_order":[{"name":"live"},{"name":"irl"},{"name":"replay"},{"name":"starting"},{"name":"pc"},{"name":"futbol"},{"name":"low"},{"name":"brb"},{"name":"privacy"}],"name":"test","sources":src}
json.dump(sc,open(os.path.expanduser("~/.config/obs-studio/basic/scenes/test.json"),"w"))
print("scenes: live/replay/futbol/low/brb/privacy, start=",start)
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
    key=sys.argv[3] if len(sys.argv)>3 else "inputName"
    rd={key:sys.argv[2]} if len(sys.argv)>2 else {}
    ws.send(json.dumps({"op":6,"d":{"requestType":sys.argv[1],"requestId":"1","requestData":rd}}))
    r=json.loads(ws.recv()); st=r["d"].get("requestStatus",{})
    print(sys.argv[1], "result=", st.get("result"), "code=", st.get("code"), "data=", r["d"].get("responseData"))
    ws.close()
except Exception as e:
    print("ERR",e)
PYWS
cat > /tmp/refreshsrc.py <<'PYR'
import json,os,sys,websocket,time
name=sys.argv[1]
env="VID_INPUT" if name=="vid" else "VID2_INPUT"
inp=os.environ.get(env,"")
try:
    ws=websocket.create_connection("ws://127.0.0.1:4455",timeout=8)
    ws.recv(); ws.send(json.dumps({"op":1,"d":{"rpcVersion":1}})); ws.recv()
    def req(i,rd):
        ws.send(json.dumps({"op":6,"d":{"requestType":"SetInputSettings","requestId":str(i),"requestData":rd}})); return ws.recv()
    req(1,{"inputName":name,"inputSettings":{"input":""},"overlay":True})
    time.sleep(1)
    req(2,{"inputName":name,"inputSettings":{"input":inp},"overlay":True})
    print("REFRESH SRC",name,"->",inp[:40],flush=True)
    ws.close()
except Exception as e:
    print("REFRESH ERR",e,flush=True)
PYR
# stats: real irl.com.de en modo irl si hay STATS_URL1; fake en replay
mkdir -p /tmp/noalbs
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
import json,os
stats='http://127.0.0.1:8888/stat'
cfg={
 'user':{'name':'test'},
 'switcher':{'bitrateSwitcherEnabled':True,'onlySwitchWhenStreaming':False,'instantlySwitchOnRecover':True,'autoSwitchNotification':False,'retryAttempts':3,
   'triggers':{'low':1000,'offline':0},
   'switchingScenes':{'normal':'live','low':'low','offline':'brb'},
   'streamServers':[{'streamServer':{'type':'Nginx','statsUrl':stats,'application':'publish','key':'live'},'name':'main','priority':0,'enabled':True}]},
 'software':{'type':'Obs','host':'127.0.0.1','port':4455},
 'optionalScenes':{'privacy':'privacy'},
 'chat':{'platform':'Twitch','username':'klamojino123','admins':['klamojino123'],'ignoreUsers':[],'language':'ES','prefix':'!','enablePublicCommands':False,'enableModCommands':False,'enableAutoStopStreamOnHostOrRaid':False,'announceRaidOnAutoStop':False,'commands':{'LiveScene':{'alias':['l']},'PrivacyScene':{'alias':['p']},'Switch':{'alias':['sw']},'Bitrate':{'alias':['b']},'Fix':{'alias':['f']},'Refresh':{'alias':['r']},'Start':{'alias':['nstart']},'Stop':{'alias':['nstop']}}},
 'optionalOptions':{'twitchTranscodingCheck':False,'twitchTranscodingRetries':5,'twitchTranscodingDelaySeconds':15,'offlineTimeout':None,'recordWhileStreaming':False,'switchToStartingSceneOnStreamStart':False,'switchFromStartingSceneToLiveScene':False},
 'logToFile': False}
json.dump(cfg,open('/tmp/noalbs/config.json','w'),indent=1)
print('noalbs stats source:', 'REAL' if stats!='http://127.0.0.1:8888/stat' else 'FAKE')
"
statxml() { printf '<rtmp><server><application><name>publish</name><live><stream><name>live</name><bw_video>%s</bw_video><meta><video><width>1280</width><height>720</height><frame_rate>30</frame_rate><codec>H264</codec></video><audio><codec>AAC</codec></audio></meta>%s</stream></live></application></server></rtmp>' "$1" "$2" > /tmp/stat.xml; }
statxml 0 ''
cat > /tmp/statpoll.py <<'PYPOLL'
import json,os,time,urllib.request,re
url=os.environ.get('STATS_URL1','')
urlm=os.environ.get('STATS_URL_MOB','')
def bitrate_of(u):
    if not u: return 0
    try:
        body=urllib.request.urlopen(u,timeout=5).read().decode('utf-8','replace')
        if body.lstrip().startswith('{'):
            d=json.loads(body); p=d.get('publisher') or {}
            return int(float(p.get('bitrate') or 0)*1000)
        if '<rtmp' in body:
            m=re.search(r'<bw_video>(\d+)</bw_video>',body)
            return int(m.group(1)) if m else 0
    except Exception as e:
        print('statpoll err',e,flush=True)
    return 0
def xml(bw,extra):
    return '<rtmp><server><application><name>publish</name><live><stream><name>live</name><bw_video>%d</bw_video><meta><video><width>1280</width><height>720</height><frame_rate>30</frame_rate><codec>H264</codec></video><audio><codec>AAC</codec></audio></meta>%s</stream></live></application></server></rtmp>' % (bw,extra)
while True:
    bw=bitrate_of(url)
    extra='<active/>' if bw>0 else ''
    open('/tmp/pc_bitrate','w').write(str(bw))
    open('/tmp/mob_bitrate','w').write(str(bitrate_of(urlm)))
    open('/tmp/stat.xml','w').write(xml(bw,extra))
    time.sleep(3)
PYPOLL
python3 /tmp/statpoll.py > /tmp/statpoll.log 2>&1 &
python3 /tmp/stats.py &
curl -sL -o n.tgz https://github.com/NOALBS/nginx-obs-automatic-low-bitrate-switching/releases/download/v2.21.1/noalbs-v2.21.1-x86_64-unknown-linux-musl.tar.gz
tar xzf n.tgz -C /tmp/noalbs 2>/dev/null || tar xzf n.tgz -C /tmp/noalbs --strip-components=1
BIN=$(find /tmp/noalbs -name noalbs -type f | head -1)
[ -n "$BIN" ] && cp "$BIN" /tmp/noalbs/noalbs && chmod +x /tmp/noalbs/noalbs
[ -x /tmp/noalbs/noalbs ] || { echo "FATAL: noalbs binary missing"; exit 1; }
export LIBGL_ALWAYS_SOFTWARE=1
xvfb-run -a -s "-screen 0 1280x720x24" obs --collection test --profile test --startstreaming --disable-shutdown-check --disable-updater > /tmp/obs.log 2>&1 &
echo "$(date +%s)" > /tmp/rec0
sleep 12
python3 /tmp/getscene.py
cd /tmp/noalbs
TWITCH_BOT_USERNAME=klamobot TWITCH_BOT_OAUTH="$TWITCH_BOT_OAUTH" RUST_LOG=info ./noalbs > /tmp/noalbs.log 2>&1 &
cd /
sleep 10
echo "=== noalbs startup"; head -20 /tmp/noalbs.log
echo "=== WATCH WINDOW OPEN (klamobot en chat, $(date -u)) ==="
sleep 5; for i in 1 2 3; do python3 /tmp/wscmd.py GetStreamStatus; sleep 5; done
if [ "$GOLIVE" != "yes" ]; then
  if timeout 20 ffmpeg -rtmp_live live -loglevel error -i rtmp://127.0.0.1/live/main -frames:v 30 -f null - 2>/tmp/probe.err; then echo "LOCAL PROBE OK"; else echo "LOCAL PROBE FAIL"; tail -2 /tmp/probe.err; fi
fi
# --- relevo a Twitch bajo demanda (!on / !off en el chat, solo klamojino123) ---
relay_start() {
  [ -n "${TWITCH_STREAM_KEY:-}" ] || { echo "RELAY: sin key"; return 1; }
  if pgrep -f 'ffmpeg.*live\.twitch\.tv' > /dev/null; then echo "RELAY: ya activo"; return 0; fi
  touch /tmp/relay_want; rm -f /tmp/relay.prog; date +%s > /tmp/relay_t0
  nohup ffmpeg -loglevel info -rtmp_live live -analyzeduration 8000000 -probesize 8000000 -progress /tmp/relay.prog -i rtmp://127.0.0.1/live/main -c:v libx264 -preset veryfast -b:v 2500k -maxrate 2500k -bufsize 5000k -g 60 -keyint_min 60 -sc_threshold 0 -pix_fmt yuv420p -c:a aac -b:a 128k -ar 44100 -f flv "rtmp://live.twitch.tv/app/${TWITCH_STREAM_KEY}" > /tmp/relay.log 2>&1 &
  echo "RELAY ON $(date -u)"
}
relay_stop() {
  rm -f /tmp/relay_want
  pkill -f 'ffmpeg.*live\.twitch\.tv' && echo "RELAY OFF $(date -u)" || echo "RELAY: no estaba activo"
}
cat > /tmp/chatcmd.py <<'PYCHAT'
import socket,os,time
def run():
    tok=os.environ.get("TWITCH_BOT_OAUTH","")
    if not tok: print("CHATCMD: sin oauth"); return
    while True:
        try:
            s=socket.create_connection(("irc.chat.twitch.tv",6697),timeout=30)
            import ssl; s=ssl.create_default_context().wrap_socket(s,server_hostname="irc.chat.twitch.tv")
            s.settimeout(None); print("CHATCMD conectado",time.strftime("%H:%M:%S"),flush=True)
            s.sendall(f"PASS {tok}\r\nNICK klamobot\r\nCAP REQ :twitch.tv/tags\r\nJOIN #klamojino123\r\n".encode())
            buf=b""
            while True:
                d=s.recv(4096)
                if not d: break
                buf+=d
                while b"\r\n" in buf:
                    line,buf=buf.split(b"\r\n",1)
                    line=line.decode("utf-8","replace")
                    if line.startswith("PING"): s.sendall(b"PONG :tmi.twitch.tv\r\n"); continue
                    if "PRIVMSG #klamojino123" not in line:
                        if " NOTICE " in line or " 001 " in line or " JOIN " in line or "RECONNECT" in line: print("IRC:",line[-120:],flush=True)
                        continue
                    import re
                    m=re.search(r":([A-Za-z0-9_]+)!\1@",line)
                    user=m.group(1) if m else ""
                    msg=line.split("PRIVMSG #klamojino123 :",1)[1].strip() if "PRIVMSG #klamojino123 :" in line else ""
                    cmd=msg.lower().split()[0] if msg else ""
                    if msg.startswith("!"): print("MSG de",user,":",msg[:40],flush=True)
                    if user!="klamojino123": continue
                    def say(m):
                        s.sendall(f"PRIVMSG #klamojino123 :{m}\r\n".encode())
                    if cmd in ("!on","!start","!emitir","!off","!stop","!parar","!rerun","!irl","!pc","!starting","!refresh","!refresco"):
                        try: say("klamobot: "+cmd+" recibido")
                        except Exception as e: print("say fallo",e,flush=True)
                    if cmd in ("!on","!emitir"):
                        open("/tmp/cmd_on","w").write("1"); print("CMD ON",time.strftime("%H:%M:%S"),flush=True)
                    elif cmd=="!start":
                        open("/tmp/cmd_start_seq","w").write("1"); print("CMD START SEQ",time.strftime("%H:%M:%S"),flush=True)
                    elif cmd in ("!off","!stop","!parar"):
                        open("/tmp/cmd_off","w").write("1"); print("CMD OFF",time.strftime("%H:%M:%S"),flush=True)
                    elif cmd=="!pc":
                        open("/tmp/cmd_pc_on","w").write("1"); print("CMD PC ON",time.strftime("%H:%M:%S"),flush=True)
                    elif cmd=="!starting":
                        open("/tmp/cmd_starting","w").write("1"); print("CMD STARTING",time.strftime("%H:%M:%S"),flush=True)
                    elif cmd=="!irl":
                        if len(msg.lower().split())>1 and msg.lower().split()[1]=="off":
                            open("/tmp/cmd_irl_off","w").write("1"); print("CMD IRL OFF",time.strftime("%H:%M:%S"),flush=True)
                        else:
                            open("/tmp/cmd_irl_on","w").write("1"); print("CMD IRL ON",time.strftime("%H:%M:%S"),flush=True)
                    elif cmd in ("!refresh","!refresco"):
                        open("/tmp/cmd_refresh","w").write("1"); print("CMD REFRESH",time.strftime("%H:%M:%S"),flush=True)
                    elif cmd=="!rerun":
                        if len(msg.lower().split())>1 and msg.lower().split()[1]=="off":
                            open("/tmp/cmd_rerun_off","w").write("1"); print("CMD RERUN OFF",time.strftime("%H:%M:%S"),flush=True)
                        else:
                            open("/tmp/cmd_rerun_on","w").write("1"); print("CMD RERUN ON",time.strftime("%H:%M:%S"),flush=True)
        except Exception as e:
            print("CHATCMD reconectando:",e,flush=True); time.sleep(10)
run()
PYCHAT
python3 /tmp/chatcmd.py > /tmp/chatcmd.log 2>&1 &
echo "chatcmd lanzado"

# --- bucle principal MAXMIN minutos con watchdog ---
ITER=$((MAXMIN*6))
restarted=0
[ "$GOLIVE" = "yes" ] && touch /tmp/cmd_on
for i in $(seq 1 $ITER); do
  sleep 10
  if [ -f /tmp/relay_want ] && ! pgrep -f 'ffmpeg.*live\.twitch\.tv' > /dev/null; then echo "RELAY WATCHDOG: ffmpeg caido, relog:"; tail -5 /tmp/relay.log; relay_start; fi
  if [ $((i % 6)) = 3 ]; then echo "UDP InErrors: $(awk '/^Udp: /{v=$4} END{print v}' /proc/net/snmp) RcvbufErrors: $(awk '/^Udp: /{w=$6} END{print w}' /proc/net/snmp)"; echo "AUDIO obs-out: $(timeout 12 ffmpeg -rtmp_live live -hide_banner -t 4 -i rtmp://127.0.0.1/live/main -vn -af volumedetect -f null - 2>&1 | grep -E 'mean_volume|max_volume|Audio:' | sed 's/^ *//' | tr '\n' ' ')"; fi
  if [ $((i % 6)) = 4 ] && [ $i -lt 60 ]; then echo "VODLOG: $(grep -E 'LUMA|DROP|OK vod' /tmp/vodloop.log 2>/dev/null | tr '\n' ' ')"; fi
  if [ $((i % 6)) = 4 ]; then echo "VIDEO obs-out luma: $(timeout 12 ffmpeg -rtmp_live live -hide_banner -i rtmp://127.0.0.1/live/main -frames:v 3 -vf 'signalstats,metadata=print:key=lavfi.signalstats.YAVG' -an -f null - 2>&1 | grep -o 'YAVG=[0-9.]*' | tr '\n' ' ')"; fi
  if [ $((i % 6)) = 0 ]; then echo "CHATCMD LOG: $(tail -3 /tmp/chatcmd.log | tr '\n' ' ')"; fi
  if [ $((i % 6)) = 0 ] && [ -f /tmp/relay_want ]; then echo "RELAY STATE: $(pgrep -f 'ffmpeg.*live\.twitch\.tv' | head -1) log: $(tail -6 /tmp/relay.log | tr '\n' ' ') prog: $(grep -E '^(frame|speed|out_time=)' /tmp/relay.prog 2>/dev/null | tail -3 | tr '\n' ' ')"; fi
  if [ -f /tmp/relay_want ] && [ -f /tmp/relay_t0 ] && pgrep -f 'ffmpeg.*live\.twitch\.tv' > /dev/null && [ $(( $(date +%s) - $(cat /tmp/relay_t0) )) -gt 45 ]; then
    FR=$(grep -E '^frame=' /tmp/relay.prog 2>/dev/null | tail -1 | cut -d= -f2)
    if [ "${FR:-0}" -lt 30 ] 2>/dev/null; then echo "RELAY SIN VIDEO (frame=${FR:-0}), reiniciando relevo"; pkill -f 'ffmpeg.*live\.twitch\.tv'; sleep 2; relay_start; fi
  fi
  if [ -f /tmp/cmd_on ]; then rm -f /tmp/cmd_on; relay_start; fi
  if [ -f /tmp/cmd_off ]; then rm -f /tmp/cmd_off; relay_stop; fi
  if [ -f /tmp/cmd_pc_on ]; then
    rm -f /tmp/cmd_pc_on
    python3 /tmp/wscmd.py SetCurrentProgramScene pc sceneName
    relay_start
    echo "PC ON (escena pc + relevo)"
  fi
  if [ -f /tmp/cmd_refresh ]; then
    rm -f /tmp/cmd_refresh
    kill "$(cat /tmp/pull_pc.pid 2>/dev/null)" 2>/dev/null
    [ -n "${PLAYER_URL_MOB:-}" ] && kill "$(cat /tmp/pull_mob.pid 2>/dev/null)" 2>/dev/null
    sleep 2
    python3 /tmp/refreshsrc.py vid
    [ -n "${PLAYER_URL_MOB:-}" ] && python3 /tmp/refreshsrc.py vid2
    echo "REFRESH: fuentes PC/movil recargadas"
  fi
  if [ -f /tmp/cmd_starting ]; then
    rm -f /tmp/cmd_starting
    python3 /tmp/wscmd.py SetCurrentProgramScene starting sceneName
    relay_start
    echo "STARTING (escena starting + relevo)"
  fi
  if [ -f /tmp/cmd_irl_on ]; then
    rm -f /tmp/cmd_irl_on
    python3 /tmp/wscmd.py SetCurrentProgramScene irl sceneName
    relay_start
    echo "IRL ON (escena irl movil + relevo)"
  fi
  if [ -f /tmp/cmd_start_seq ]; then
    rm -f /tmp/cmd_start_seq
    python3 /tmp/wscmd.py SetCurrentProgramScene starting sceneName
    relay_start
    date +%s > /tmp/starting_t0
    echo "START SEQ (escena starting + relevo)"
  fi
  if [ -f /tmp/starting_t0 ]; then
    NOWS=$(date +%s); T0S=$(cat /tmp/starting_t0)
    BND=$(( (T0S/300 + 1) * 300 ))
    if [ "$NOWS" -ge "$BND" ] || [ $((NOWS - T0S)) -ge 360 ]; then
      rm -f /tmp/starting_t0
      MB=$(cat /tmp/mob_bitrate 2>/dev/null || echo 0)
      if [ "${PB:-0}" -ge 1000000 ] 2>/dev/null; then
        python3 /tmp/wscmd.py SetCurrentProgramScene live sceneName; echo "START SEQ FIN -> live (PC)"
      elif [ "${MB:-0}" -ge 1000000 ] 2>/dev/null; then
        python3 /tmp/wscmd.py SetCurrentProgramScene irl sceneName; echo "START SEQ FIN -> irl (movil)"
      else
        python3 /tmp/wscmd.py SetCurrentProgramScene replay sceneName; echo "START SEQ FIN -> replay (sin senal)"
      fi
    fi
  fi
  if [ -f /tmp/cmd_irl_off ]; then
    rm -f /tmp/cmd_irl_off
    relay_stop
    echo "IRL OFF (relevo off)"
  fi
  if [ -f /tmp/cmd_rerun_on ]; then
    rm -f /tmp/cmd_rerun_on
    python3 /tmp/wscmd.py SetCurrentProgramScene replay sceneName
    relay_start
    echo "RERUN ON (escena replay + relevo)"
  fi
  if [ -f /tmp/cmd_rerun_off ]; then
    rm -f /tmp/cmd_rerun_off
    relay_stop
    python3 /tmp/wscmd.py SetCurrentProgramScene live sceneName
    echo "RERUN OFF (relevo off + escena live)"
  fi
  PB=$(cat /tmp/pc_bitrate 2>/dev/null || echo 0)
  if [ "${PB:-0}" -ge 1000000 ] 2>/dev/null; then
    CURS=$(python3 /tmp/getscene.py 2>/dev/null)
    if [ "$CURS" = "replay" ]; then
      python3 /tmp/wscmd.py SetCurrentProgramScene live sceneName
      echo "AUTO: PC con senal ($PB bps), $CURS -> live"
    fi
  else
    MB2=$(cat /tmp/mob_bitrate 2>/dev/null || echo 0)
    if [ "${MB2:-0}" -ge 1000000 ] 2>/dev/null; then
      CURS=$(python3 /tmp/getscene.py 2>/dev/null)
      if [ "$CURS" = "replay" ]; then
        python3 /tmp/wscmd.py SetCurrentProgramScene irl sceneName
        echo "AUTO: movil con senal ($MB2 bps), replay -> irl"
      fi
    fi
  fi
  line="$(date +%s) $(date +%H:%M:%S) scene=$(python3 /tmp/getscene.py)"
  echo "$line"; echo "$line" >> /tmp/scenes.log
  if ! pgrep -x obs > /dev/null; then
    echo "WATCHDOG: obs caido"
    if [ "$restarted" = 0 ]; then
      restarted=1
      export LIBGL_ALWAYS_SOFTWARE=1
      xvfb-run -a -s "-screen 0 1280x720x24" obs --collection test --profile test --startstreaming --disable-shutdown-check --disable-updater >> /tmp/obs.log 2>&1 &
      echo "WATCHDOG: obs relanzado"
    else
      echo "FATAL: obs caido dos veces"; exit 1
    fi
  fi
  if [ $((i % 18)) = 0 ]; then python3 /tmp/wscmd.py GetStreamStatus; fi
  if [ $((i % 3)) = 1 ] && pgrep -x obs > /dev/null && [ $i -gt 12 ]; then
    if python3 /tmp/wscmd.py GetStreamStatus | grep -q "'outputActive': False"; then
      echo "WATCHDOG: salida de OBS parada (p.ej. !stop de NOALBS), reiniciando OBS con --startstreaming"
      pkill -x obs; sleep 3; restarted=0
    fi
  fi
done
echo "=== window done $(date -u)"
python3 /tmp/wscmd.py StopStream; sleep 8
echo "=== noalbs log tail"; tail -40 /tmp/noalbs.log
# --- evidencias al repo ---
mkdir -p media
cp /tmp/scenes.log media/cloud-scenes.txt 2>/dev/null
cp /tmp/noalbs.log media/cloud-noalbs.log 2>/dev/null
tail -50 /tmp/obs.log > media/cloud-obs.log 2>/dev/null
[ -f /tmp/vodloop.log ] && tail -30 /tmp/vodloop.log > media/cloud-vodloop.log
[ -f /tmp/chatcmd.log ] && cp /tmp/chatcmd.log media/cloud-chatcmd.log
[ -f /tmp/relay.log ] && cp /tmp/relay.log media/cloud-relay.log
git config user.email "bot@users.noreply.github.com"; git config user.name "klamoasistente-bot"
git add media && git commit -qm "obs-cloud evidence $(date -u +%Y%m%d-%H%M)" && git push -q origin HEAD:main && echo "MEDIA PUSHED" || echo "MEDIA PUSH FAILED"
# estado de emision para el sucesor
if pgrep -f 'ffmpeg.*live\.twitch\.tv' > /dev/null; then echo yes > /tmp/next_golive; else echo no > /tmp/next_golive; fi
# decision de relevo para el paso relay del workflow
if [ -n "${ENDHHMM:-}" ]; then
  e=${ENDHHMM//:/}; en=$((10#$e)); nw=$((10#$(date -u +%H%M)))
  [ $en -le $nw ] && en=$((en+2400))
  rem=$(( (en/100*60 + en%100) - (nw/100*60 + nw%100) ))
  [ $rem -le 30 ] && touch /tmp/no_relay
fi
echo "=== RUN DONE $(date -u) ==="
