#!/usr/bin/env bash
# Rolls the application back to the previous revision.
# In CI it only acts if this pipeline's image is what the cluster runs now, so a
# failure before deploy (test, scan) never rolls back a healthy production.
set -euo pipefail

SHA="${CI_COMMIT_SHORT_SHA:-}"
rolled=0

for t in portal-backend/backend portal-frontend/frontend; do
  ns="${t%/*}"; name="${t#*/}"
  current=$(kubectl -n "$ns" get deployment "$name" -o jsonpath='{.spec.template.spec.containers[0].image}')
  if [ -n "$SHA" ] && [[ "$current" != *":${SHA}" ]]; then
    echo "==> ${name}: running ${current##*/}, not from this pipeline - left as is"
    continue
  fi
  echo "==> ${name}: rolling back from ${current##*/}"
  kubectl -n "$ns" rollout undo "deployment/$name"
  kubectl -n "$ns" rollout status "deployment/$name" --timeout=120s
  echo "    now running: $(kubectl -n "$ns" get deployment "$name" -o jsonpath='{.spec.template.spec.containers[0].image}' | sed 's#.*/##')"
  rolled=1
done

[ "$rolled" = 1 ] && echo "==> Rollback finished" || echo "==> Nothing to roll back"
