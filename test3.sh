#!/usr/bin/env bash
set +x
sudo apt-get update -qq
sudo apt-get install -y -qq ffmpeg > /dev/null 2>&1
ffmpeg -version | head -1
ffmpeg -hide_banner -protocols 2>/dev/null | grep -ci srt
U="$PLAYER_URL"
echo "scheme: ${U%%://*}  has_query: $([[ "$U" == *\?* ]] && echo yes || echo no)  has_mode: $([[ "$U" == *mode=* ]] && echo yes || echo no)  has_streamid: $([[ "$U" == *streamid=* ]] && echo yes || echo no)  len: ${#U}"
SEP='?'; [[ "$U" == *\?* ]] && SEP='&'
run() {
  echo "=== attempt: $1"
  shift
  timeout 40 ffmpeg -hide_banner -nostdin -loglevel info -i "$1" -t 12 -f null - 2>&1 | sed -E 's#srt://[^ ]*#<url>#g; s#(mode|latency|streamid|passphrase)=[^& ]*#\1=<x>#g' | grep -E 'Stream #|Input #|frame=|rror|nvalid|timeout|Connection|rejected|Could not|Duration|bitrate|SRT|srt' | tail -12
}
run "as is" "$U"
run "mode=caller latency=2s" "${U}${SEP}mode=caller&latency=2000000"
run "transtype live, latency 4s, rcvlatency" "${U}${SEP}transtype=live&latency=4000000&rcvlatency=4000000"
run "ts packet size forced" "${U}${SEP}pkt_size=1316&latency=2000000"
