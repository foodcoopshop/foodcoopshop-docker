#!/bin/sh
set -e

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"
}

# Refuse to start with missing or placeholder secrets
/usr/local/bin/check-secrets.sh mysql_fcsdbpass cakephp_salt cakephp_cookiekey email_pass

# Release code
SRC_DIR="/usr/src/app"
# Copy of release code for access of Nginx service
DST_DIR="/app"
# Version file to check if copying is required
VERSION_FILE="$DST_DIR/.fcs_version"
# Directories FoodCoopShop writes to at runtime (keep in sync with Dockerfile-app)
WRITABLE_DIRS="tmp logs webroot/files webroot/cache webroot/js webroot/tmp files_private"

# If volume is empty or holds another version copy from SRC_DIR to DST_DIR
if [ ! -f "$VERSION_FILE" ] || [ "$(cat "$VERSION_FILE")" != "$FCS_VERSION" ]; then
  log "[Update] Starting syncing release code into volume..."
  cp -R "$SRC_DIR"/* "$DST_DIR"/
  # Only the writable directories belong to the application user. The rest of
  # the code stays owned by root, so PHP-FPM workers cannot modify it, and the
  # read-only bind-mounted config files below /app/config are never touched
  # (a chown on them fails and aborted this script before).
  for dir in $WRITABLE_DIRS; do
    mkdir -p "$DST_DIR/$dir"
    chown -R application:application "$DST_DIR/$dir"
  done
  # Write the version marker last: if a step above fails, the sync is retried
  # on the next start instead of being skipped.
  echo "$FCS_VERSION" > "$VERSION_FILE"
  log "[Update] Updated to release version $FCS_VERSION."
else
  log "[Init] Volume (/app) already contains data of version $FCS_VERSION - no update required."
fi

# Start PHP-FPM in foreground
#   Master process runs as root per default so that it can open ports and manage resources
#   Worker processes are started as application user (see www.conf)
exec php-fpm -F
