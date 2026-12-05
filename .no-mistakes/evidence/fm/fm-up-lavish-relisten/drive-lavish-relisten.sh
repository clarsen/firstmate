#!/usr/bin/env bash
# Live driver: real lavish-axi 0.1.80 server (isolated port + state dir), real
# headless Chrome attach then close, real fm-procevent runner from <code-root>.
# usage: drive-lavish-relisten.sh <code-root> <label> <port> <workdir>
set -u
CODE=$1; LABEL=$2; PORT=$3; T=$4
export LAVISH_AXI_STATE_DIR="$T/lavish" LAVISH_AXI_PORT="$PORT" LAVISH_AXI_NO_OPEN=1
export FM_PROCEVENT_CLAIM_ROOT="$T/claims"
export FM_HOME="$T/home"
unset FM_ROOT_OVERRIDE FM_STATE_OVERRIDE FM_DATA_OVERRIDE FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE
mkdir -p "$LAVISH_AXI_STATE_DIR" "$FM_HOME/state" "$T/art"
ART="$T/art/board.html"; printf '<h1>relisten board</h1>\n' > "$ART"
log() { printf '[%s %s] %s\n' "$(date +%H:%M:%S)" "$LABEL" "$*"; }
polls() { pgrep -f -- "lavish-axi poll $ART" | wc -l; }
runner_pids() { for p in $(pgrep -f -- "$CODE/bin/fm-procevent.sh"); do grep -qz "FM_HOME=$FM_HOME" /proc/$p/environ 2>/dev/null && echo "$p"; done | sort -u | tr '\n' ' '; }
results() { ls "$FM_HOME/state/procevent-inbox/" 2>/dev/null | grep -c '\.result$'; }
wakes() { awk -F '\t' '{print $5}' "$FM_HOME/state/.wake-queue" 2>/dev/null; }
listener() { lavish-axi 2>/dev/null | grep -F "$ART" | awk -F, '{print $2","$4","$5}'; }
snap() { log "poll_procs=$(polls) runner_pids=[$(runner_pids)] results=$(results) wakes=$(wakes | grep -c .) lavish(status,pending,listener)=$(listener)"; }

log "code=$CODE rev=$(cat "$CODE/.rev")  lavish-axi $(lavish-axi --version)"
out=$(cd "$T/art" && lavish-axi "$ART" 2>&1); URL=$(printf '%s\n' "$out" | grep -o "http://[^ \"]*/session/[0-9a-f]*" | head -1)
log "session url=$URL"
# Browser lives exactly 25s, then exits: that is the captain closing the tab.
timeout 25 google-chrome --headless=new --no-sandbox --disable-gpu --no-first-run --user-data-dir="$T/chrome" "$URL" >/dev/null 2>&1 &
sleep 6; log "headless chrome attached (auto-closes at t=25s)"; snap
id=$("$CODE/bin/fm-procevent-lavish.sh" source-id "$ART"); log "source-id=$id"
log "arm: $("$CODE/bin/fm-procevent-lavish.sh" arm "$ART" 2>&1 | tr '\n' ' ')"
"$CODE/bin/fm-procevent.sh" reconcile >/dev/null 2>&1
sleep 3; snap; R0=$(runner_pids)
wait; log "browser closed"
for i in $(seq 1 40); do sleep 1; [ "$(results)" -ge 1 ] && break; done
log "first round captured ~${i}s after close"
sleep 2; snap
for f in "$FM_HOME/state/procevent-inbox/"*.result; do [ -e "$f" ] && { log "result $(basename "$f"):"; sed 's/^/    /' "$f"; }; done
log "observing 30s (pacing + listener persistence, no reconcile)"
for k in 1 2 3; do sleep 10; snap; done
log "second arm: $("$CODE/bin/fm-procevent-lavish.sh" arm "$ART" 2>&1 | tr '\n' ' ')"
sleep 3; snap
KEY=${URL##*/}
log "browser-equivalent feedback POST: $(curl -s -X POST -H 'content-type: application/json' -H "Origin: http://127.0.0.1:$PORT" --data '{"prompts":[{"text":"live answer"}]}' "http://127.0.0.1:$PORT/api/$KEY/prompts" | head -c 160)"
for _ in $(seq 1 20); do sleep 1; [ -n "$(wakes)" ] && break; done
sleep 2; snap
log "wake rows:"; wakes | sed 's/^/    /'
log "runner at arm=[$R0] now=[$(runner_pids)]"
log "teardown: lavish-axi end + stop"
lavish-axi end "$ART" >/dev/null 2>&1; sleep 3; lavish-axi stop >/dev/null 2>&1; sleep 2; snap
