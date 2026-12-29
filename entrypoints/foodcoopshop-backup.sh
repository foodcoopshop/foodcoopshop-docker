#!/bin/sh
set -e

# Refuse to start with a missing or placeholder DB secret
/usr/local/bin/check-secrets.sh mysql_fcsdbpass

# cron starts jobs with a minimal environment of its own, so the variables of
# the container have to be written into the crontab. Only the ones needed by
# backup-script.sh; the password stays in its secret file.
# Unset or empty: no line, backup-script.sh uses its default.
cron_env() {
  case "$2" in
    '') ;;
    *[[:cntrl:]\"]*)
      # crontab has no escaping: such a value could break or add lines
      echo "ERROR: $1 contains a double quote or control character - refusing to start" >&2
      exit 1
      ;;
    *) printf '%s="%s"\n' "$1" "$2" ;;
  esac
}

# Assigned first (not piped directly), so that set -e catches an error above
CRON_ENV=$(
  cron_env DB_HOST "${DB_HOST:-}"
  cron_env DB_NAME "${DB_NAME:-}"
  cron_env DB_USER "${DB_USER:-}"
  cron_env BACKUP_VERSION "${BACKUP_VERSION:-}"
)

# Set cronjobs via crontab command
cat <<CRONTAB | crontab -
$CRON_ENV
0 2 * * * /backup-script.sh daily >> /proc/1/fd/1 2>&1
0 3 * * 0 /backup-script.sh weekly >> /proc/1/fd/1 2>&1
0 4 1 * * /backup-script.sh monthly >> /proc/1/fd/1 2>&1
CRONTAB

# Start cron in foreground and write to stdout (visible in docker logs)
exec cron -f -L 0
