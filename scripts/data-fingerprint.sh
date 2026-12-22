#!/usr/bin/env bash
# Prints a fingerprint of the portal data: same output before and after an
# incident means no row was lost or changed.
set -euo pipefail

sql=$(grep -v '^--' "$(dirname "$0")/fingerprint.sql")

kubectl -n portal-db exec statefulset/postgres -c postgres -- \
  psql -U portal -d portal -At -F ' | ' -c "$sql"
