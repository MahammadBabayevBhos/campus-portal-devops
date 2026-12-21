#!/usr/bin/env bash
# Post-deploy smoke test through the public entry point (Worker 1 NodePort).
set -euo pipefail

URL="${PORTAL_URL:-http://192.168.111.11:30080}"
WANT="${APP_VERSION:?}"

check() {
  local name="$1" got="$2" want="$3"
  if [ "$got" = "$want" ]; then printf '  ✓ %-28s %s\n' "$name" "$got"
  else printf '  ✗ %-28s got "%s", want "%s"\n' "$name" "$got" "$want"; exit 1; fi
}

echo "==> Smoke test against ${URL}"
check "front-end health"        "$(curl -fsS "$URL/healthz")" "ok"
check "front-end version"       "$(curl -fsS "$URL/frontend-info" | jq -r .version)" "$WANT"
info=$(curl -fsS "$URL/api/info")
check "back-end version"        "$(jq -r .version <<<"$info")" "$WANT"
check "database reachable"      "$(jq -r .database <<<"$info")" "up"
check "announcements endpoint"  "$(curl -s -o /dev/null -w '%{http_code}' "$URL/api/announcements")" "200"
