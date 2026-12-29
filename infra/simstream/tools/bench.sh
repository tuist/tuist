#!/bin/bash
# Times each verb through AXe (one process per action, as the server's scripts run it) and
# through `simstream engine` (one process held open). Usage: tools/bench.sh <udid> [runs]
set -u
U=$1; N=${2:-20}; B=$(dirname "$0")/../.build/release/simstream; AXE=/opt/axe/axe
ms() { python3 -c 'import time;print(time.time()*1000)'; }
pct() { python3 -c "
import sys,statistics as s
v=sorted(float(x) for x in sys.argv[2:]); q=lambda p:v[min(len(v)-1,int(p*len(v)))]
print(f'{sys.argv[1]:<22} p50 {q(.5):8.1f}  p90 {q(.9):8.1f}  min {v[0]:8.1f} ms')" "$@"; }
reset() { xcrun simctl terminate "$U" com.apple.Preferences 2>/dev/null; xcrun simctl launch "$U" com.apple.Preferences >/dev/null; sleep 2; }
axe_time() { local t0 t1; t0=$(ms); "$@" >/dev/null 2>&1; t1=$(ms); python3 -c "print($t1-$t0)"; }

reset
for verb in describe tap_xy tap_label key screenshot; do
  r=()
  for _ in $(seq "$N"); do
    case $verb in
      describe) r+=($(axe_time $AXE describe-ui --minimal-keys --udid "$U")) ;;
      tap_xy) r+=($(axe_time $AXE tap -x 200 -y 60 --udid "$U")) ;;
      tap_label) r+=($(axe_time $AXE tap --label "Settings" --wait-timeout 5 --udid "$U")) ;;
      key) r+=($(axe_time $AXE key 225 --udid "$U")) ;;
      screenshot) r+=($(axe_time xcrun simctl io "$U" screenshot /tmp/b.png)) ;;
    esac
  done
  pct "axe $verb" "${r[@]}"
done

reset
python3 - "$B" "$U" "$N" <<'PY'
import json,subprocess,sys,time
b,u,n=sys.argv[1],sys.argv[2],int(sys.argv[3])
p=subprocess.Popen([b,'engine','--udid',u],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
assert json.loads(p.stdout.readline()).get('ready')
i=0
def call(op):
    global i; i+=1; op['id']=i; t=time.time()
    p.stdin.write(json.dumps(op)+'\n'); p.stdin.flush()
    o=json.loads(p.stdout.readline()); assert o['ok'],o
    return (time.time()-t)*1000
ops={'describe':{'op':'describe_ui'},'tap_xy':{'op':'tap','x':200,'y':60},'tap_label':{'op':'tap','label':'Settings'},
     'key':{'op':'key','usage':225},'screenshot':{'op':'screenshot','path':'/tmp/b.png'},'screenshot_jpeg_half':{'op':'screenshot','format':'jpeg','scale':0.5,'path':'/tmp/b.jpg'}}
for name,op in ops.items():
    v=sorted(call(dict(op)) for _ in range(n)); q=lambda f:v[min(len(v)-1,int(f*len(v)))]
    print(f'{"engine "+name:<22} p50 {q(.5):8.1f}  p90 {q(.9):8.1f}  min {v[0]:8.1f} ms')
p.stdin.close(); p.wait()
PY
