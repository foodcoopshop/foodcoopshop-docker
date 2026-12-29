#!/bin/sh
set -eu
# Backups contain all member data: readable for root only (files 600,
# directories 700). Tools that copy them off the host must read them as root.
umask 077

# Call this script manually as follows:
# docker exec -it foodcoopshop-backup sh /backup-script.sh [daily,weekly,monthly]
#
# Check results in the logs:
# docker logs -f foodcoopshop-backup
#
# Time zone: the container runs in UTC on purpose (no TZ set). Cron times and
# file names are UTC, so there is no skipped or doubled run when daylight
# saving time starts or ends.
#
# Every archive is written to a hidden temporary file (.<name>.part), checked
# with "zstd -t" and only then renamed to its final name in one step: readers
# (e.g. a job copying them off the host) never see a half-written archive, and the
# rotation only runs after both archives were written successfully.
#
# Failures and interruptions:
# - Any error, and HUP/INT/TERM sent to this script (e.g. Ctrl+C on a manual
#   run), remove the temporary files and log an ERROR.
# - "docker stop" or a reboot does NOT reach this script: Docker signals only
#   the container's main process (cron) and then kills all other processes
#   with SIGKILL, which no trap can catch. The hidden .part files of such a run
#   stay behind (never under a final name; the rotation ignores them). The next run of the same type removes them and logs it.
# - Only one run per type at a time (flock); a second one is refused, so the
#   cleanup above can never delete the files of a run that is still working.
# - If the database dump succeeds but the file archive fails, the verified
#   database dump stays without a matching file archive and the run fails
#   (exit != 0, no rotation). The dump is usable on its own; restore the files
#   from the previous backup if needed.

# Method for logging timestamp + message
log() {
  echo "[INFO] $(date +%F_%T) - $1" > /proc/1/fd/1
}

if [ $# -ge 1 ]; then
  TYPE="$1"
else
  TYPE="manual"
fi
TS=$(date +%F_%H-%M)
TARGET_DIR="/backups/$TYPE"

# DB connection (provided via docker-compose environment; defaults as fallback)
DB_HOST="${DB_HOST:-foodcoopshop-db}"
DB_USER="${DB_USER:-foodcoop}"
DB_NAME="${DB_NAME:-foodcoopshop}"

mkdir -p "$TARGET_DIR"
# Also tightens directories created before umask 077 was set.
chmod 700 /backups "$TARGET_DIR"

# One run per type at a time (container-local lock, released on exit).
exec 9>"/tmp/backup-${TYPE}.lock"
if ! flock -n 9; then
  log "ERROR: another ${TYPE} backup run is still in progress - not started"
  exit 1
fi

# Leftovers of a run that was killed (docker stop, reboot): see header.
STALE=$(find "$TARGET_DIR" -maxdepth 1 -type f -name '.*.part' | wc -l)
if [ "$STALE" -gt 0 ]; then
  find "$TARGET_DIR" -maxdepth 1 -type f -name '.*.part' -delete
  log "Removed $STALE leftover temporary file(s) of an interrupted earlier run"
fi
log "Starting ${TYPE} backup run (foodcoopshop-backup ${BACKUP_VERSION:-unknown})..."

# DB dump with fast and efficient compression (zstd).
# Dump to a temporary file first and only compress on success: piping mysqldump
# straight into zstd would hide mysqldump's exit status behind zstd (dash has no
# pipefail) and leave a bogus, near-empty "successful" archive - and the rotation
# below would then happily delete older, good backups.
# --ssl-verify-server-cert=0 keeps the connection encrypted but skips verifying
# the server's certificate: newer mariadb-client (>= 11.x) verifies by default
# and otherwise fails against mysql's auto-generated self-signed certificate
# ("TLS/SSL error: self-signed certificate in certificate chain").
# --routines --triggers --events include stored procedures/functions, triggers
# and scheduled events (FoodCoopShop itself defines none so far). All of them
# must be owned (DEFINER) by the DB user: mysqldump cannot read a routine of
# another definer (e.g. root) and then aborts the whole run.
DB_FILE="${TARGET_DIR}/db_${TS}.sql.zst"
FILES_FILE="${TARGET_DIR}/files_${TS}.tar.zst"
DUMP_TMP="${TARGET_DIR}/.db_${TS}.sql.part"
DB_PART="${TARGET_DIR}/.db_${TS}.sql.zst.part"
FILES_PART="${TARGET_DIR}/.files_${TS}.tar.zst.part"

# Remove temporary files on every exit; report failures in the log.
cleanup() {
  rc=$?
  rm -f "$DUMP_TMP" "$DB_PART" "$FILES_PART"
  if [ "$rc" -ne 0 ]; then
    log "ERROR: ${TYPE} backup failed (exit $rc) - no new archive, older backups untouched"
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# Two runs within the same minute would collide: refuse instead of overwriting.
for f in "$DB_FILE" "$FILES_FILE"; do
  if [ -e "$f" ]; then
    log "ERROR: $f already exists"
    exit 1
  fi
done

# publish <temporary file> <final file>: verify the archive, then rename it.
publish() {
  zstd -q -t "$1"
  mv -f "$1" "$2"
}

mysqldump --no-tablespaces --ssl-verify-server-cert=0 --routines --triggers --events \
  -h "$DB_HOST" -u "$DB_USER" -p"$(cat /run/secrets/mysql_fcsdbpass)" "$DB_NAME" > "$DUMP_TMP"
# mysqldump writes this line only after a complete dump.
if ! tail -n 1 "$DUMP_TMP" | grep -q '^-- Dump completed'; then
  log "ERROR: database dump is incomplete (no '-- Dump completed' at the end)"
  exit 1
fi
zstd -q -19 -T0 -o "$DB_PART" "$DUMP_TMP"
rm -f "$DUMP_TMP"
publish "$DB_PART" "$DB_FILE"
log "Database dump completed: $DB_FILE"

# Make archive of directories webroot/files and files_private
tar -I 'zstd -19 -T0' -cf "$FILES_PART" -C /app webroot/files files_private
publish "$FILES_PART" "$FILES_FILE"
log "File archive completed: $FILES_FILE"

# Rotation by type (essentially cleanup based on grandfather/father/son principle)
case "$TYPE" in
  daily)
    # List one file per line (newest first)
    # Show entries starting with
    ## 8th (first 7 stay - daily routine),
    ## 5th (first 4 stay -> weekly routine),
    ## 13th (first 12 stay -> monthly routine)
    # Delete those entries
    ls -1t "$TARGET_DIR"/db_*.sql.zst    2>/dev/null | tail -n +8  | xargs -r rm -- || true
    ls -1t "$TARGET_DIR"/files_*.tar.zst 2>/dev/null | tail -n +8  | xargs -r rm -- || true
    LABEL="Daily"
    ;;
  weekly)
    ls -1t "$TARGET_DIR"/db_*.sql.zst    2>/dev/null | tail -n +5  | xargs -r rm -- || true
    ls -1t "$TARGET_DIR"/files_*.tar.zst 2>/dev/null | tail -n +5  | xargs -r rm -- || true
    LABEL="Weekly"
    ;;
  monthly)
    ls -1t "$TARGET_DIR"/db_*.sql.zst    2>/dev/null | tail -n +13 | xargs -r rm -- || true
    ls -1t "$TARGET_DIR"/files_*.tar.zst 2>/dev/null | tail -n +13 | xargs -r rm -- || true
    LABEL="Monthly"
    ;;
  *)
    LABEL="manual"
    # no rotation for manual backups
    ;;
esac

log "Rotation and backup for $LABEL backups done."
