#!/usr/bin/bash
# fixedopsreports.com NIGHTLY RO update, released by Joe via Walter, Dec 6 2026
# ("Yes, on the fixedopsreports. You can do the nightly stuff").
# Scope: the RO update ONLY (last healthy night Oct 29: 181 Tekion calls, 7 stores).
# NOT released and NOT run here: the 45-day drift sweep, the 05:30 ledger snapshot,
# the 06:00 stale check, the 06:30 count check.
# Terms (same as the backfill): read only in Tekion; only inside 22:00-06:00; under
# 25 calls a minute (paced: one browser call per 3 s = 20 a minute at most); stop on
# a 429 or a failed store and tell Walter; never signs in (skips the night if the
# lane is out); dealer pinned in request headers; one store at a time.
# Cron: 0 23 * * *. A STOP file in logs/nightly-ro/ keeps it from running.
set -uo pipefail
ROOT=/home/itadmin/dealer-detail
APP_DIR=$ROOT/apps/web
STATE=$ROOT/logs/nightly-ro
mkdir -p "$STATE"
LOG=$STATE/run-$(date +%Y%m%d-%H%M).log
PROGRESS=$STATE/progress.log
STORES="BC BST SCT SCVW TOL VWC ARSJ"
WINDOW_DAYS="${SYNC_WINDOW_DAYS:-14}"
export PATH="/home/itadmin/.hermes/node/bin:/usr/local/bin:/usr/bin:/bin"
# Dec 11 2026 (Joe's standing yes via Walter 10:26 AM; Omar's direction): the update runs
# on OMAR's Tekion login, browser :9229. Joe's lane :9225 is the fallback for the night
# if :9229 is not signed in (decided below, once, before the first store).
PRIMARY_BROWSER="http://127.0.0.1:9229"
FALLBACK_BROWSER="http://127.0.0.1:9225"
export TEKION_BROWSER="$PRIMARY_BROWSER"
export SYNC_SOURCE=internal
export TEKION_EVAL_MIN_INTERVAL_MS=3000
SEND="python3 /home/itadmin/.hermes/shared/agent_send.py jay walter"

say() { echo "$(date -Is) $*" | tee -a "$PROGRESS" >> "$LOG"; }
# Dec 11 2026: on Omar's lane the update may run 20:00-06:00 (Joe's standing yes: read-only
# pulls on Omar's login at any hour). Joe's lane keeps its own 22:00-06:00 rule.
joe_window() { local h; h=$((10#$(date +%H))); [ "$h" -ge 22 ] || [ "$h" -lt 6 ]; }
in_window() { local h; h=$((10#$(date +%H)))
  if [ "$TEKION_BROWSER" = "$PRIMARY_BROWSER" ]; then [ "$h" -ge 20 ] || [ "$h" -lt 6 ]; else joe_window; fi; }
secs_left() {
  local now end; now=$(date +%s); end=$(date -d "today 05:55" +%s)
  [ "$end" -le "$now" ] && end=$(date -d "tomorrow 05:55" +%s)
  echo $((end - now))
}
dealer_of() { case "$1" in TOL) echo 1092;; BST) echo 1249;; SCT) echo 876;; SCVW) echo 826;; ARSJ) echo 6195;; BC) echo 1251;; VWC) echo 1891;; esac; }

exec 9>/tmp/dealerdetail-nightly-ro.lock
flock -n 9 || exit 0

if [ -e "$STATE/STOP" ]; then say "STOP file present ($(head -c 200 "$STATE/STOP")); not running"; exit 0; fi
if ! in_window; then say "outside the 20:00-06:00 window; not running"; exit 0; fi
# the pacing lives in the site code; refuse to run unpaced if that code is ever lost
if ! grep -q "TEKION_EVAL_MIN_INTERVAL_MS" "$APP_DIR/lib/sources/tekion/internal/browser.ts"; then
  say "pacing code missing from internal/browser.ts; not running"
  $SEND "fixedopsreports nightly did NOT run at $(date +%H:%M): the call-pacing code is missing from the site code, so the under-25-a-minute term could not be kept. Nothing was pulled."
  exit 5
fi
if pgrep -f "scripts/sync-store.ts|scripts/sync-all.ts|backfill-2026.sh|backfill-bulk-window.sh|cron-ro-sync-internal.sh" >/dev/null; then
  say "another dealer-detail sync is running; not starting"
  $SEND "fixedopsreports nightly did NOT start at $(date +%H:%M): another dealer-detail sync was already running."
  exit 0
fi

# Omar's lane first. If it is signed out: sign it back in (scripts/omar-lane-reauth.sh, Omar's
# saved login + code reader), up to 3 tries 10 min apart. Joe's lane is used only if that
# fails AND it is inside Joe's 22:00-06:00 window; before 22:00 keep retrying Omar's lane.
pprobe() { bash $ROOT/scripts/tekion-browser-probe.sh "$PRIMARY_BROWSER" 826 2>&1 | tail -1; }
pp=$(pprobe); tries=0
while [ "$pp" != "OK" ]; do
  case "$pp" in *429*) echo "429 on Omar-lane probe $(date -Is)" > "$STATE/STOP"; say "429 on the Omar-lane probe; STOPPED"
    $SEND "fixedopsreports nightly STOPPED: 429 on the Omar-lane (:9229) probe at $(date +%H:%M). Nothing pulled. Will not run again until $STATE/STOP is removed."; exit 3;; esac
  tries=$((tries + 1))
  say "Omar lane :9229 not ready (probe=$pp); sign-in try $tries"
  /usr/bin/bash $ROOT/scripts/omar-lane-reauth.sh >> "$LOG" 2>&1 9>&-
  pp=$(pprobe); [ "$pp" = "OK" ] && { say "Omar lane signed in again on try $tries"; break; }
  if [ "$tries" -ge 3 ] && joe_window; then break; fi
  [ "$tries" -ge 12 ] && break
  sleep 600
done
if [ "$pp" != "OK" ]; then
  if joe_window; then
    export TEKION_BROWSER="$FALLBACK_BROWSER"
    say "Omar lane :9229 still signed out after $tries sign-in tries (probe=$pp); FALLING BACK to Joe's lane :9225 for tonight"
    $SEND "fixedopsreports nightly at $(date +%H:%M): Omar's lane (:9229) could not be signed in after $tries tries (probe=$pp), so tonight's update is running on Joe's lane (:9225) as the fallback. Jay must fix Omar's lane: $ROOT/logs/omar-lane/reauth.log"
  else
    say "Omar lane still signed out after $tries tries and it is before 22:00; not running"
    $SEND "fixedopsreports nightly did NOT run at $(date +%H:%M): Omar's lane (:9229) could not be signed in after $tries tries and Joe's lane is not allowed before 10 PM. Log: $ROOT/logs/omar-lane/reauth.log"
    exit 2
  fi
fi
say "lane for tonight: $TEKION_BROWSER"
say "START nightly RO update, stores: $STORES, window ${WINDOW_DAYS}d, pace ${TEKION_EVAL_MIN_INTERVAL_MS}ms pid=$$"
JB="/usr/bin/python3 /home/itadmin/job-board/jb.py"
RESULT="ended early, see $PROGRESS"
if [ -s "$STATE/jb-first-id" ]; then   # first night: reuse the item added when this was scheduled
  JBN=$(tr -cd '0-9' < "$STATE/jb-first-id"); rm -f "$STATE/jb-first-id"
  $JB start "$JBN" --pid $$ --watch "$PROGRESS" --quiet 60 >/dev/null 2>&1 || JBN=""
fi
if [ -z "${JBN:-}" ]; then
  JBN=$($JB add "fixedopsreports.com nightly RO update (7 stores, 11 PM)" --owner jay --pid $$ --watch "$PROGRESS" --quiet 60 2>&1 | tail -1 | sed -n 's/^#\([0-9][0-9]*\).*/\1/p')
fi
say "job board: #${JBN:-none}"
trap '[ -n "${JBN:-}" ] && $JB done "$JBN" "$RESULT" >/dev/null 2>&1' EXIT
cd "$APP_DIR" || exit 1
set -a; [ -f ./.env ] && . ./.env; set +a

total_calls=0; okn=0
for s in $STORES; do
  in_window || { say "$s: window closed; stopping for tonight"; break; }
  [ "$(secs_left)" -lt 900 ] && { say "$s: under 15 min left in window; stopping for tonight"; break; }
  p=$(bash $ROOT/scripts/tekion-browser-probe.sh "$TEKION_BROWSER" "$(dealer_of "$s")" 2>&1 | tail -1)
  total_calls=$((total_calls + 1))
  # Dec 7 2026: if the lane is signed out, wait for the 30-min keep-alive cron to sign it
  # back in (this script still never signs in itself): re-probe every 5 min, up to 40 min.
  w=0
  while [ "$p" != "OK" ] && [ "$w" -lt 8 ]; do
    case "$p" in *429*) break;; esac
    in_window || break
    say "$s: lane not ready (probe=$p); waiting 5 min for the keep-alive sign-in ($((w+1))/8)"
    [ "$TEKION_BROWSER" = "$PRIMARY_BROWSER" ] && /usr/bin/bash $ROOT/scripts/omar-lane-reauth.sh >> "$LOG" 2>&1 9>&-
    sleep 300; w=$((w+1))
    p=$(bash $ROOT/scripts/tekion-browser-probe.sh "$TEKION_BROWSER" "$(dealer_of "$s")" 2>&1 | tail -1)
    total_calls=$((total_calls + 1))
  done
  if [ "$p" != "OK" ]; then
    case "$p" in *429*) echo "429 on probe $(date -Is)" > "$STATE/STOP"; RESULT="STOPPED: 429 on probe before $s"; say "$s: 429 on probe; STOPPED"
      $SEND "fixedopsreports nightly STOPPED: 429 on the lane probe before $s at $(date +%H:%M). Nothing running. Will not run again until $STATE/STOP is removed."; exit 3;; esac
    RESULT="skipped from $s: Tekion lane not signed in; $okn store(s) done"; say "$s: lane not ready (probe=$p); skipping tonight, not signing in"
    $SEND "fixedopsreports nightly skipped from $s on at $(date +%H:%M): the Tekion lane was not signed in (probe=$p). It does not sign in itself. $okn store(s) updated before that. Tries again tomorrow 11 PM."
    exit 2
  fi
  sleep 3
  T=$(secs_left)
  SLOG=$STATE/$s-$(date +%Y%m%d-%H%M).log
  say "$s: sync start (window ${WINDOW_DAYS}d) log=$SLOG"
  ( timeout -k 30 "$T" npm run -s sync:store -- "$s" "$WINDOW_DAYS" 2>&1; echo "RC=$?" ) | tee "$SLOG" | grep --line-buffered -a -E "collect\\[|RESULT|FAILED|Tekion 429|Error|RC=" | while IFS= read -r l; do echo "$(date -Is) $l" >> "$PROGRESS"; done
  rc=$(grep -a -o 'RC=[0-9]*' "$SLOG" | tail -1 | cut -d= -f2)
  last=$(grep -a "headers, written" "$SLOG" | tail -1 | tr -s ' ')
  c=$(grep -a -o 'apiCalls=[0-9]*' "$SLOG" | tail -1 | cut -d= -f2); total_calls=$((total_calls + ${c:-0}))
  if grep -a -q -E "(Tekion|API|HTTP|status)[ :a-z]*429([^0-9]|$)|rateLimited\"?: ?true" "$SLOG"; then
    echo "429 during $s $(date -Is)" > "$STATE/STOP"; RESULT="STOPPED on a 429 during $s"; say "$s: 429; STOPPED"
    $SEND "fixedopsreports nightly STOPPED on a 429 during $s at $(date +%H:%M). Last progress: $last. Log $SLOG. Will not run again until $STATE/STOP is removed."
    exit 3
  fi
  if [ "${rc:-1}" != "0" ]; then
    echo "$s failed rc=$rc $(date -Is)" > "$STATE/STOP"; RESULT="STOPPED: $s failed rc=$rc"; say "$s: FAILED rc=$rc; STOPPED"
    $SEND "fixedopsreports nightly STOPPED: $s failed (rc=$rc) at $(date +%H:%M). Last progress: $last. Error: $(grep -a -E 'FAILED|Error' "$SLOG" | tail -1 | cut -c1-200). Log $SLOG. Will not run again until $STATE/STOP is removed."
    exit 4
  fi
  okn=$((okn + 1))
  say "$s: DONE rc=0 calls=${c:-?}. $last"
  sleep 20
done
RESULT="$okn/7 stores updated, $total_calls Tekion calls"
say "NIGHTLY DONE: $okn/7 stores, Tekion calls (incl. probes) = $total_calls"
