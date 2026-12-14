#!/usr/bin/bash
# Keep OMAR's Tekion lane (:9229) from idling out. Added Dec 14 2026 (Omar's direction).
#
# Measured Dec 14 2026: Omar's login has a 60-minute INACTIVE-session timer. Tekion keeps
# it in the page (localStorage.expiryTime = last activity + 60 min) and signs the page out
# when it passes. Data calls made by the jobs do NOT reset it; a mouse move in the page
# does. That is why every sign-in died about an hour later, also mid-job.
#
# This does ONLY that: if the lane is signed in, move the mouse inside the page (no click,
# no key, no navigation, no Tekion data call). If the lane is signed out it does nothing:
# it never signs in (the jobs do that themselves through omar-lane-reauth.sh).
# Cron: every 5 minutes. Log: one line when the state changes, plus one line an hour.
set -uo pipefail
B="http://127.0.0.1:9229"
L=/home/itadmin/dealer-detail/logs/omar-lane; mkdir -p "$L"
LOG=$L/nudge.log
STATE=/tmp/omar-lane-nudge.state
ev() { curl -s -m 15 -X POST "$B/eval" -H 'Content-Type: application/json' --data-binary "$1" 2>/dev/null; }
Q='{"js":"(()=>{var t=!!localStorage.getItem(\"t_token\");var e=+localStorage.getItem(\"expiryTime\")||0;return (location.hostname===\"app.tekioncloud.com\"&&t&&location.pathname.indexOf(\"/login\")!==0)?\"IN \"+Math.round((e-Date.now())/60000):\"OUT\"})()"}'
st() { ev "$Q" | python3 -c 'import json,sys
try: print(json.load(sys.stdin).get("result") or "NORESP")
except Exception: print("NORESP")'; }

before=$(st)
case "$before" in
  IN*)
    x=$((500 + RANDOM % 300)); y=$((520 + RANDOM % 120))
    curl -s -m 15 -X POST "$B/mouse" -H 'Content-Type: application/json' -d "{\"x\":$x,\"y\":$y,\"move\":true}" >/dev/null 2>&1
    sleep 1
    curl -s -m 15 -X POST "$B/mouse" -H 'Content-Type: application/json' -d "{\"x\":$((x+25)),\"y\":$((y+15)),\"move\":true}" >/dev/null 2>&1
    sleep 3
    after=$(st); now="IN" ;;
  *) after="$before"; now="$before" ;;
esac
prev=$(cat "$STATE" 2>/dev/null || echo "")
if [ "$now" != "$prev" ] || [ "$(date +%M)" -lt 5 ]; then
  echo "$(date -Is) lane=$now idle-timer before='${before#IN }' after='${after#IN }' (minutes left)" >> "$LOG"
fi
# the nudge did not take: say so every time, this is the thing that must not fail silently
case "$now:$after" in
  IN:IN*) m=${after#IN }; [ "${m:-0}" -lt 55 ] 2>/dev/null && echo "$(date -Is) WARNING nudge did not reset the idle timer (minutes left $m)" >> "$LOG" ;;
  IN:*)   echo "$(date -Is) WARNING lane went '$after' right after the nudge" >> "$LOG" ;;
esac
echo "$now" > "$STATE"
exit 0
