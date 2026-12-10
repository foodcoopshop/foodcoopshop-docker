#!/bin/sh
set -eu

# Call this script manually as follows:
# docker exec -it foodcoopshop-backup sh /restore-script.sh \
#  [--dry-run] /backups/daily/db_2025-10-03_02-00.sql.zst \
#              /backups/daily/files_2025-10-03_02-00.tar.zst
#
# Nothing is changed until all checks have passed:
#  1. both archives exist and pass the zstd integrity check
#  2. the database is reachable
#  3. the dump can be imported by the DB user (see stored functions/triggers below)
# Then, after confirmation, the database is restored first and the files only
# if the database import succeeded. --dry-run runs all checks and stops before
# changing anything, so it can also be used to verify a backup.

usage() {
  echo "Usage: $0 [--dry-run] <db_dump.sql.zst> <files_archive.tar.zst>" >&2
  exit 1
}

fail() {
  echo "[ERROR] $*" >&2
  exit 1
}

DRYRUN=0
if [ "${1:-}" = "--dry-run" ]; then
  DRYRUN=1
  shift
fi
[ $# -eq 2 ] || usage
DB_DUMP=$1
FILES_ARCHIVE=$2

# DB connection (provided via docker-compose environment; defaults as fallback)
DB_HOST="${DB_HOST:-foodcoopshop-db}"
DB_USER="${DB_USER:-foodcoop}"
DB_NAME="${DB_NAME:-foodcoopshop}"

# --ssl-verify-server-cert=0: keep TLS but skip verifying the server's
# self-signed certificate (newer mariadb-client verifies by default)
db() {
  mysql --ssl-verify-server-cert=0 -h "$DB_HOST" -u "$DB_USER" \
    -p"$(cat /run/secrets/mysql_fcsdbpass)" "$@"
}

echo "--- Checking backup ---"
for archive in "$DB_DUMP" "$FILES_ARCHIVE"; do
  [ -f "$archive" ] && [ -r "$archive" ] || fail "File not found or not readable: $archive"
  # Decompressing straight into mysql/tar would not notice a damaged archive:
  # dash has no pipefail, so mysql would happily import a truncated dump.
  zstd -tq "$archive" || fail "Archive is damaged or not a zstd file: $archive"
done
echo "Archives are intact."

db -e 'SELECT 1' "$DB_NAME" > /dev/null || fail "Cannot connect to database '$DB_NAME' on '$DB_HOST' as '$DB_USER'."
echo "Database is reachable."

# With binary logging enabled (MySQL 8.4 default) only users with SUPER may
# create triggers and stored functions (ERROR 1419). The import would stop
# halfway with some tables already replaced, so refuse up front instead.
if zstd -dc "$DB_DUMP" | grep -qE '^(/\*!50003 CREATE\*/ .*TRIGGER `|CREATE DEFINER=[^ ]+ FUNCTION `)'; then
  blocked=$(db -N -e 'SELECT @@log_bin = 1 AND @@log_bin_trust_function_creators = 0')
  if [ "$blocked" = "1" ]; then
    fail "The dump contains triggers or stored functions, which '$DB_USER' cannot create while binary logging is enabled (ERROR 1419). Import it as root instead, or set log_bin_trust_function_creators=1 on the server first."
  fi
fi
echo "Dump can be imported by '$DB_USER'."

if [ "$DRYRUN" -eq 1 ]; then
  echo "[DRY-RUN] All checks passed - nothing was changed."
  echo "[DRY-RUN] -> would import $DB_DUMP into '$DB_NAME'"
  echo "[DRY-RUN] -> would then unpack $FILES_ARCHIVE to /app/webroot/files and /app/files_private"
  echo "[DRY-RUN] -> would also fix ownership and permissions for application user"
  exit 0
fi

# Safety check: confirm backup is created
echo "Did you create a backup before? (yes/no)"
read -r CONFIRM || CONFIRM=""
if [ "$CONFIRM" != "yes" ]; then
  echo "Stopped restore - create a backup first!"
  exit 1
fi

echo "--- Starting restore ---"

# 1. restore database
# Decompress to a temporary file first so mysql never sees a truncated stream.
echo "Restoring database from: $DB_DUMP"
DUMP_TMP=$(mktemp /tmp/restore-db.XXXXXX)
trap 'rm -f "$DUMP_TMP"' EXIT
zstd -dqf -o "$DUMP_TMP" "$DB_DUMP"
if ! db "$DB_NAME" < "$DUMP_TMP"; then
  fail "Database import failed - the database may be partially restored. Files were NOT touched. Fix the cause and run the restore again."
fi
rm -f "$DUMP_TMP"
trap - EXIT

# 2. restore files (only reached if the database import succeeded)
echo "Restoring files from: $FILES_ARCHIVE"
# Only extract relevant dirs
tar -I zstd -xf "$FILES_ARCHIVE" -C /app webroot/files files_private

# Set ownership und permissions
echo "Fixing ownership and permissions for user files"
chown -R 1000:1000 /app/webroot/files /app/files_private
chmod -R 775 /app/webroot/files /app/files_private

echo "--- Finished restore ---"
echo "--- Consider restarting the foodcoopshop-app container ---"
