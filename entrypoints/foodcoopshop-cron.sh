#!/bin/sh
set -e

# Refuse to start with missing or placeholder secrets (script ships with the app image)
/usr/local/bin/check-secrets.sh mysql_fcsdbpass cakephp_salt cakephp_cookiekey email_pass

# Every 5 minutes: execute queue
echo "*/5 * * * * cd /app && bin/cake queue run >> /proc/1/fd/1 2>&1" > /etc/crontabs/root

# Every 10 minutes: call internal cron endpoint
echo "*/10 * * * * curl -s http://foodcoopshop-nginx/cron >> /proc/1/fd/1 2>&1" >> /etc/crontabs/root

# Start cron daemon in foreground (logs in stdout -> docker logs foodcoopshop-cron)
exec crond -f -L /dev/stdout
