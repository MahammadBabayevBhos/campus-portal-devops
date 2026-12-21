#!/usr/bin/env bash
# Prints a fingerprint of the portal data: same output before and after an
# incident means no row was lost or changed.
set -euo pipefail

kubectl -n portal-db exec statefulset/postgres -c postgres -- \
  psql -U portal -d portal -At -F ' | ' -c "
    SELECT 'announcements', count(*), md5(coalesce(string_agg(id::text || ':' || title, ',' ORDER BY id), ''))
      FROM announcements
    UNION ALL
    SELECT 'visits', value, md5(value::text) FROM counters WHERE name = 'visits';"
