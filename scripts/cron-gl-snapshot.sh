#!/usr/bin/env bash
# Nightly DealerDetail GL / financial-statement snapshot (all 7 stores).
#
# Pulls each store's financial-statement cell values for YESTERDAY and TODAY
# from Tekion's internal financial-statements API via the persistent browser
# on :9225 (SuperAdmin session; cross-dealer by header, no UI switching).
# Zero OpenAPI quota, so it does NOT need the quota probe and can run at any
# time. Re-snapshotting today+yesterday keeps late postings (reopened ROs,
# warranty settles) accurate — each snapshot REPLACES that day's rows.
#
# Schedule: 05:30 PT — after the 23:00 RO sync + 02:00 VI pull, before Joe's
# 6 AM reports. ~1 min per store.
set -euo pipefail

APP_DIR="/home/itadmin/dealer-detail/apps/web"
LOG_DIR="/home/itadmin/dealer-detail/logs"
mkdir -p "$LOG_DIR"
export PATH="/home/itadmin/.hermes/node/bin:$PATH"
export GL_BROWSER="${GL_BROWSER:-http://127.0.0.1:9225}"

cd "$APP_DIR"
set -a
# shellcheck disable=SC1091
[ -f ./.env ] && . ./.env
set +a

echo "===== $(date -Is) GL snapshot START ====="
# Best-effort auto re-auth of :9225 (login.py OTP flow) before the hard check below. Added 2026-10-23
# after three consecutive 05:30 SKIPs because the browser logged itself out overnight.
bash /home/itadmin/dealer-detail/scripts/ensure-tekion-browser-auth.sh "$GL_BROWSER" || true
# Browser must be logged in; if not, say so loudly and exit non-zero so the
# gap shows in the log (Jay re-auths :9225 via restore_9223_session-style flow).
auth=$(bash /home/itadmin/dealer-detail/scripts/tekion-browser-probe.sh "$GL_BROWSER" 2>/dev/null || true)
if [ "$auth" != "OK" ]; then
  echo "===== $(date -Is) GL snapshot SKIPPED: $GL_BROWSER Tekion session not live (probe: ${auth:-no response}) ====="
  exit 2
fi

set +e
timeout -k 30 1800 npm run -s gl:snapshot -- ALL
rc=$?
# Dec 14 2026: if it failed because the lane got signed out mid-run (Dec 13 and 14: the
# 60-min idle timer ran out at 05:31, all 7 stores failed), sign back in and run it once
# more. Each snapshot REPLACES that day's rows, so a second run is safe.
if [ "$rc" != "0" ]; then
  auth=$(bash /home/itadmin/dealer-detail/scripts/tekion-browser-probe.sh "$GL_BROWSER" 2>/dev/null || true)
  if [ "$auth" != "OK" ]; then
    echo "===== $(date -Is) GL snapshot failed (rc=$rc) and the lane is signed out (probe: ${auth:-no response}); signing in and running once more ====="
    bash /home/itadmin/dealer-detail/scripts/ensure-tekion-browser-auth.sh "$GL_BROWSER" || true
    auth=$(bash /home/itadmin/dealer-detail/scripts/tekion-browser-probe.sh "$GL_BROWSER" 2>/dev/null || true)
    if [ "$auth" = "OK" ]; then
      timeout -k 30 1800 npm run -s gl:snapshot -- ALL
      rc=$?
    fi
  fi
fi
set -e
echo "===== $(date -Is) GL snapshot DONE (rc=$rc) ====="
exit $rc
