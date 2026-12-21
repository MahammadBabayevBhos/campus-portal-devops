#!/usr/bin/env bash
# Planned maintenance of Worker 2 (back-end + database node).
#   start: fingerprint the data, drain the node, shut the VM down
#   end:   start the VM, wait for Ready, uncordon, compare the fingerprint
set -euo pipefail
cd "$(dirname "$0")/.."

NODE=k8s-worker2
NODE_IP=192.168.111.12
VMRUN="/mnt/c/Program Files (x86)/VMware/VMware Workstation/vmrun.exe"
VMX='D:\VMs\campus\k8s-worker2\k8s-worker2.vmx'
STATE_FILE=/tmp/campus-fingerprint.before

case "${1:-}" in
  start)
    echo "==> Data fingerprint before maintenance"
    scripts/data-fingerprint.sh | tee "$STATE_FILE"
    echo "==> Draining $NODE (pods are evicted; they cannot move: no other node has app=backend)"
    kubectl drain "$NODE" --ignore-daemonsets --delete-emptydir-data --timeout=90s
    echo "==> Shutting down $NODE"
    ssh -o BatchMode=yes "devops@$NODE_IP" 'sudo systemctl poweroff' || true
    kubectl get pods -n portal-backend -o wide
    kubectl get pods -n portal-db -o wide
    ;;
  end)
    echo "==> Starting $NODE"
    # vmrun.exe runs through WSL interop; when that is unavailable the VM is
    # started on the Windows side and this script just waits for the node
    if ! "$VMRUN" -T ws start "$VMX" nogui 2>/dev/null; then
      echo "    vmrun not reachable from here - start the VM on the host:"
      echo "    vmrun -T ws start $VMX nogui"
    fi
    echo "==> Waiting for $NODE to be Ready"
    kubectl wait --for=condition=Ready "node/$NODE" --timeout=300s
    kubectl uncordon "$NODE"
    echo "==> Waiting for the database and the API"
    kubectl -n portal-db rollout status statefulset/postgres --timeout=300s
    kubectl -n portal-backend rollout status deployment/backend --timeout=300s
    echo "==> Data fingerprint after maintenance"
    scripts/data-fingerprint.sh | tee /tmp/campus-fingerprint.after
    if diff -q "$STATE_FILE" /tmp/campus-fingerprint.after >/dev/null; then
      echo "==> Identical: no data was lost"
    else
      echo "==> Fingerprint changed (new rows were written during the test?)"; diff "$STATE_FILE" /tmp/campus-fingerprint.after || true
    fi
    ;;
  *) echo "usage: $0 start|end" >&2; exit 2 ;;
esac
