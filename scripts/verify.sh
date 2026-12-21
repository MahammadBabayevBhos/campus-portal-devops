#!/usr/bin/env bash
# Checks the Kubernetes requirements of the assignment against the live cluster
# and prints a checklist. Exit code 1 if any check fails.
set -uo pipefail

pass=0; fail=0
ok()  { printf '  \e[32m✓\e[0m %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  \e[31m✗\e[0m %s\n' "$*"; fail=$((fail+1)); }
check() { local desc="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi; }

nodes_of() { kubectl -n "$1" get pods -l "app=$2" --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u; }
node_with_label() { kubectl get nodes -l "$1" -o jsonpath='{.items[*].metadata.name}'; }
svc_type() { kubectl -n "$1" get svc "$2" -o jsonpath='{.spec.type}'; }
ready_count() { kubectl -n "$1" get deploy "$2" -o jsonpath='{.status.readyReplicas}'; }

FE_NODE=$(node_with_label app=frontend)
BE_NODE=$(node_with_label app=backend)

echo "Placement"
check "Worker 1 ($FE_NODE) has taint app=frontend:NoSchedule" \
  bash -c "kubectl get node $FE_NODE -o jsonpath='{.spec.taints}' | grep -q '\"key\":\"app\",\"value\":\"frontend\"'"
check "front-end pods run only on $FE_NODE"   test "$(nodes_of portal-frontend frontend)" = "$FE_NODE"
check "back-end pods run only on $BE_NODE"    test "$(nodes_of portal-backend backend)" = "$BE_NODE"
check "database pod runs only on $BE_NODE"    test "$(nodes_of portal-db postgres)" = "$BE_NODE"

echo "Isolation"
for ns in portal-frontend portal-backend portal-db; do
  check "$ns has a ResourceQuota"   test -n "$(kubectl -n $ns get resourcequota -o name)"
  check "$ns has NetworkPolicies"   test -n "$(kubectl -n $ns get networkpolicy -o name)"
done
check "front-end Service is NodePort"         test "$(svc_type portal-frontend frontend)" = NodePort
check "back-end Service is ClusterIP only"    test "$(svc_type portal-backend backend)" = ClusterIP
check "database Service is ClusterIP only"    test "$(svc_type portal-db postgres)" = ClusterIP

echo "Resilience"
check "front-end has >= 2 ready pods"         test "$(ready_count portal-frontend frontend)" -ge 2
check "back-end has >= 2 ready pods"          test "$(ready_count portal-backend backend)" -ge 2
check "back-end autoscaler is configured"     kubectl -n portal-backend get hpa backend
check "database volume claim is Bound" \
  test "$(kubectl -n portal-db get pvc postgres-data -o jsonpath='{.status.phase}')" = Bound

echo
echo "  $pass passed, $fail failed"
[ "$fail" -eq 0 ]
