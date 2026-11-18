#!/usr/bin/bash
# Nightly logical backup of the fixedopsreports.com (dealer-detail) database to
# this machine, so recovery never depends on the Supabase plan's retention.
# READ-ONLY against prod (pg_dump). Keeps KEEP_DAYS days of dumps.
#
#   scripts/db-backup.sh            # dump public schema (structure + data)
#   scripts/db-backup.sh --verify   # dump, then restore into the local scratch
#                                   # cluster and compare row counts
#
# Restore (deliberate, by hand, never from cron):
#   pg_restore --clean --if-exists --no-owner -d "$DIRECT_URL_CLEAN" <file.dump>
set -uo pipefail
PG=/home/itadmin/dd-pgtools/root/envs/pg17
export LD_LIBRARY_PATH="$PG/lib"
OUT_DIR=/home/itadmin/dd-backups
KEEP_DAYS="${KEEP_DAYS:-14}"
LOG=/home/itadmin/dealer-detail/logs/db-backup.log
SCRATCH="postgresql://scratch@127.0.0.1:54329/restore_test"
mkdir -p "$OUT_DIR"; chmod 700 "$OUT_DIR"
set -a; . /home/itadmin/dealer-detail/apps/web/.env; set +a
# libpq rejects Prisma-only URL params (pgbouncer, connection_limit, ...): drop the query string.
URL="${DIRECT_URL%%\?*}"
TS=$(date +%Y%m%d-%H%M)
F="$OUT_DIR/dd-$TS.dump"
{
echo "===== $(date -Is) db-backup START ====="
"$PG/bin/pg_dump" --schema=public --no-owner --no-privileges -Fc -f "$F.part" "$URL"
rc=$?
if [ "$rc" -ne 0 ] || [ ! -s "$F.part" ]; then
  echo "===== $(date -Is) db-backup FAILED (pg_dump rc=$rc) ====="; rm -f "$F.part"; exit 1
fi
mv "$F.part" "$F"; chmod 600 "$F"
echo "dump: $F ($(du -h "$F" | cut -f1))"
if [ "${1:-}" = "--verify" ]; then
  "$PG/bin/pg_ctl" -D /home/itadmin/dd-pgtools/scratch-data status >/dev/null 2>&1 || \
    "$PG/bin/pg_ctl" -D /home/itadmin/dd-pgtools/scratch-data -l /home/itadmin/dd-pgtools/scratch.log -w start >/dev/null
  "$PG/bin/psql" -q "$SCRATCH" -c 'drop schema if exists public cascade' -c 'create schema public' -c 'create schema if not exists private' -c 'create schema if not exists auth' >/dev/null 2>&1
  "$PG/bin/pg_restore" --no-owner --no-privileges -d "$SCRATCH" "$F" > "$OUT_DIR/last-restore-test.log" 2>&1
  echo "restore-test pg_restore rc=$? (policy/role errors expected on a bare cluster; see $OUT_DIR/last-restore-test.log)"
  Q='select count(*) from "RoFact"'
  for t in Store RoFact RoOpFact RawRepairOrder GlAccountDaily Advisor; do
    a=$("$PG/bin/psql" -At "$URL" -c "select count(*) from \"$t\"" 2>/dev/null)
    b=$("$PG/bin/psql" -At "$SCRATCH" -c "select count(*) from \"$t\"" 2>/dev/null)
    echo "verify $t prod=$a restored=$b"
  done
fi
find "$OUT_DIR" -name 'dd-*.dump' -mtime +"$KEEP_DAYS" -delete
echo "kept: $(ls "$OUT_DIR"/dd-*.dump 2>/dev/null | wc -l) dumps"
echo "===== $(date -Is) db-backup DONE ====="
} >> "$LOG" 2>&1
tail -12 "$LOG"
