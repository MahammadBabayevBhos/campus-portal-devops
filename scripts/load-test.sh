#!/usr/bin/env bash
# Puts CPU load on the back-end (/api/work) so the autoscaler adds pods.
# Usage: load-test.sh [portal-url] [seconds] [parallel-clients]
set -euo pipefail
URL="${1:-http://192.168.111.11:30080}"
SECONDS_TOTAL="${2:-120}"
CLIENTS="${3:-6}"

echo "Load: ${CLIENTS} clients for ${SECONDS_TOTAL}s on ${URL}/api/work"
echo "Watch it:  kubectl -n portal-backend get hpa backend -w"
end=$((SECONDS + SECONDS_TOTAL))
for _ in $(seq "$CLIENTS"); do
  ( while [ $SECONDS -lt $end ]; do curl -s -o /dev/null -m 5 "$URL/api/work?ms=200"; done ) &
done
wait
echo "Load finished; the autoscaler scales back down after about a minute."
