-- Row count + checksum of the portal data. Used by data-fingerprint.sh (live
-- database) and restore-test.sh (restored copy), so both compare the same thing.
SELECT 'announcements', count(*), md5(coalesce(string_agg(id::text || ':' || title, ',' ORDER BY id), ''))
  FROM announcements
UNION ALL
SELECT 'visits', value, md5(value::text) FROM counters WHERE name = 'visits';
