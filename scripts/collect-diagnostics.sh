#!/usr/bin/env bash
# Captures the evidence of a failed release before it is rolled back.
# Output goes to stdout; CI saves it as the diagnostics.txt artifact.
set -uo pipefail

section() { printf '\n===== %s =====\n' "$*"; }

for ns in portal-backend portal-frontend portal-db; do
  section "$ns: pods"
  kubectl -n "$ns" get pods -o wide
  section "$ns: rollout history"
  kubectl -n "$ns" rollout history deployment 2>/dev/null | tail -6
  for pod in $(kubectl -n "$ns" get pods -o jsonpath='{range .items[?(@.status.containerStatuses[0].ready==false)]}{.metadata.name}{"\n"}{end}'); do
    section "$ns/$pod: describe (last events)"
    kubectl -n "$ns" describe pod "$pod" | sed -n '/^Events:/,$p'
    section "$ns/$pod: logs of the crashed container"
    kubectl -n "$ns" logs "$pod" --previous --tail=40 2>/dev/null || kubectl -n "$ns" logs "$pod" --tail=40
  done
  section "$ns: warning events"
  kubectl -n "$ns" get events --field-selector type=Warning --sort-by=.lastTimestamp | tail -15
done
