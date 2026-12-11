#!/bin/sh
# Fail fast if a Docker secret is missing, empty or still a template value.
#
# Usage: check-secrets.sh <secret-name>...
#
# If secrets/<name>.txt does not exist on the host, Docker Compose silently
# mounts an empty directory at /run/secrets/<name> and starts the container
# anyway. The *.txt.example templates hold placeholders such as YOURDBPASSWORD.
# Both would only surface later as obscure errors, so stop right at startup.
# Secret values are never printed.
set -eu

rc=0
for name in "$@"; do
  file="/run/secrets/$name"
  if [ ! -f "$file" ]; then
    echo "[ERROR] Secret '$name' is missing ($file is not a file)." >&2
    echo "        Create secrets/$name.txt from secrets/$name.txt.example and fill in the real value." >&2
    rc=1
  elif [ -z "$(tr -d '[:space:]' < "$file")" ]; then
    echo "[ERROR] Secret '$name' is empty ($file)." >&2
    rc=1
  elif grep -qx 'YOUR[A-Z]*' "$file"; then
    echo "[ERROR] Secret '$name' still contains the template placeholder ($file)." >&2
    rc=1
  fi
done

exit "$rc"
