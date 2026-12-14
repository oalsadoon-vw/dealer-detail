#!/usr/bin/bash
# Re-sign-in for OMAR's Tekion lane (:9229), added Dec 11 2026.
# Joe's standing yes via Walter (Dec 11 10:26 AM) covers sign-ins on Omar's login.
# A shell script cannot reach the password vault or the code reader, so this starts a
# one-shot Jay session that follows the skill omar-lane-tekion-signin (vault fill +
# emailed-code reader, then copies the session into :9229).
# Rules: never Joe's session in :9229; one sign-in attempt per call; at most
# MAX_PER_DAY attempts a day (Tekion locks accounts on repeated bad sign-ins);
# at least MIN_GAP_S between attempts.
# Exit: 0 = lane answers OK; 1 = still signed out; 2 = not attempted (cap/gap/lock).
set -uo pipefail
ROOT=/home/itadmin/dealer-detail
B="http://127.0.0.1:9229"
L=$ROOT/logs/omar-lane; mkdir -p "$L"
LOG=$L/reauth.log
# Dec 14 2026 (Omar: "Lift whatever limits you need"): 6 a day / 10 min apart -> 12 a day /
# 3 min apart. The old cap was spent by 7:30 AM re-signing an IDLE lane every 90 minutes, so
# the 8 PM update had no attempt left three nights running. The lane is now kept from idling
# out by scripts/omar-lane-nudge.sh, so sign-ins should be rare; the cap stays only as a
# ceiling so a broken login cannot send Omar an endless run of code emails.
MAX_PER_DAY="${OMAR_REAUTH_MAX_PER_DAY:-12}"
MIN_GAP_S="${OMAR_REAUTH_MIN_GAP_S:-180}"
export PATH="/home/itadmin/.hermes/node/bin:/usr/local/bin:/usr/bin:/bin"
SEND="python3 /home/itadmin/.hermes/shared/agent_send.py jay walter"
say() { echo "$(date -Is) $*" | tee -a "$LOG"; }
probe() { bash "$ROOT/scripts/tekion-browser-probe.sh" "$B" 826 2>&1 | tail -1; }

exec 8>/tmp/omar-lane-reauth.lock
flock -n 8 || { echo "$(date -Is) another re-sign-in is running" >> "$LOG"; exit 2; }

p=$(probe)
[ "$p" = "OK" ] && exit 0
case "$p" in *429*) say "probe=429; not signing in"; exit 2;; esac

TODAY=$L/reauth-attempts-$(date +%Y%m%d)
n=0; [ -f "$TODAY" ] && n=$(wc -l < "$TODAY")
if [ "$n" -ge "$MAX_PER_DAY" ]; then
  say "signed out (probe=$p) but $n sign-in attempts already today (cap $MAX_PER_DAY); not trying"
  [ -e "$TODAY.told" ] || { $SEND "Omar lane (:9229) is signed out and has used its $MAX_PER_DAY sign-in attempts for today, so it will not try again until midnight. Night jobs fall back to Joe's lane after 10 PM. Jay must look: $LOG" >/dev/null 2>&1; : > "$TODAY.told"; }
  exit 2
fi
last=$(tail -1 "$TODAY" 2>/dev/null | cut -d' ' -f1)
if [ -n "${last:-}" ] && [ $(( $(date +%s) - last )) -lt "$MIN_GAP_S" ]; then
  say "signed out (probe=$p); last attempt under ${MIN_GAP_S}s ago; waiting"; exit 2
fi
echo "$(date +%s) $(date -Is)" >> "$TODAY"
say "signed out (probe=$p); sign-in attempt $((n+1))/$MAX_PER_DAY today"

PROMPT='The Omar Tekion lane on port 9229 is signed out. Load the skill omar-lane-tekion-signin with skill_view and follow it exactly, once. Use browser_vault for the login and the code; never type or print a password or code. Do not message anyone and do not change any file, schedule or Tekion setting. Final answer on one line: REAUTH OK or REAUTH FAILED: <exact reason>.'
OUT=$L/reauth-run-$(date +%Y%m%d-%H%M%S).out
timeout -k 20 540 /home/itadmin/hermes-bots/bin/bot-hermes jay chat -q "$PROMPT" -Q < /dev/null > "$OUT" 2>&1
rc=$?
# never keep a 6-digit code in the log
sed -i -E 's/\b[0-9]{6}\b/[code]/g' "$OUT" 2>/dev/null
say "sign-in session rc=$rc: $(grep -a -o 'REAUTH [A-Z]*.*' "$OUT" | tail -1 | cut -c1-200)"
sleep 3
p=$(probe)
if [ "$p" = "OK" ]; then say "lane signed in again (probe OK)"; exit 0; fi
say "lane STILL signed out (probe=$p); output $OUT"
$SEND "Omar lane (:9229) re-sign-in attempt $((n+1))/$MAX_PER_DAY FAILED at $(date +%H:%M) (probe=$p). $(grep -a -o 'REAUTH FAILED.*' "$OUT" | tail -1 | cut -c1-160) Log: $OUT" >/dev/null 2>&1
exit 1
