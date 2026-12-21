#!/usr/bin/env bash
# Sends one request every 200 ms through the public entry point and prints
# what answered. Ctrl+C prints the summary used as zero-downtime evidence.
set -uo pipefail
URL="${1:-http://192.168.111.11:30080}"
total=0; failed=0; started=$(date +%T)

summary() {
  echo
  echo "== ${total} requests since ${started}, ${failed} failed =="
  exit 0
}
trap summary INT TERM

while true; do
  total=$((total + 1))
  resp=$(curl -s -m 2 -w '\n%{http_code}' "$URL/api/info") || resp=$'\n000'
  code=${resp##*$'\n'}; body=${resp%$'\n'*}
  if [ "$code" = 200 ]; then
    ver=$(sed -E 's/.*"version":"([^"]+)".*/\1/' <<<"$body")
    pod=$(sed -E 's/.*"pod":"([^"]+)".*/\1/' <<<"$body")
    printf '%s  %s  v%-7s %s\n' "$(date +%T)" "$code" "$ver" "$pod"
  else
    failed=$((failed + 1))
    printf '%s  %s  FAILED\n' "$(date +%T)" "$code"
  fi
  sleep 0.2
done
