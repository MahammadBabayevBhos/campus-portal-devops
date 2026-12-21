# Runbook

What to do when a Grafana alert fires. Every command runs on the control node
(`kubectl` there uses the admin kubeconfig written by Ansible).

Alert notifications are visible with:

```bash
kubectl -n monitoring logs deploy/alert-receiver -f
```

## Portal is down

The synthetic check through the front-end (`/api/health/deep`) has failed for a minute:
students cannot load announcements or the visit counter.

1. Which tier is missing?
   ```bash
   kubectl get pods -A -o wide | grep portal-
   make smoke
   ```
2. If the front-end pods are fine but the API or the database is not running, check Worker 2:
   `kubectl get nodes`. A drained or stopped Worker 2 is expected during maintenance
   (`make maintenance-end` brings it back).
3. If a rollout just happened, compare revisions and roll back:
   ```bash
   kubectl -n portal-backend rollout history deploy/backend
   kubectl -n portal-backend rollout undo deploy/backend
   ```
   The pipeline does this automatically when the post-deploy checks fail.

## Pod keeps crashing

A container in `portal-*` is in `CrashLoopBackOff`.

```bash
kubectl get pods -A | grep -i crash
kubectl -n <namespace> logs <pod> --previous
kubectl -n <namespace> describe pod <pod>     # events at the bottom
```

Typical causes: a missing or renamed environment variable, wrong database credentials,
the database not reachable (NetworkPolicy, Worker 2 down). The old ReplicaSet keeps serving
while new pods crash, because the rollout never removes a ready pod before its replacement is ready.

## High CPU

Back-end pods use more than 80% of their requested CPU for a minute.

```bash
kubectl -n portal-backend get hpa backend
kubectl top pods -n portal-backend
```

The autoscaler adds pods up to 4. If it is already at 4, raise `maxReplicas` in
`k8s/app/backend.yaml` (and the `pods` quota in `k8s/platform/quotas.yaml`) through a merge request.

## Node not ready

```bash
kubectl get nodes
kubectl describe node <node>      # Conditions and recent events
ssh devops@<node-ip> 'systemctl status k3s-agent --no-pager'   # k3s on the master
```

If the VM is stopped, start it from VMware (`vmrun start`) and wait for `Ready`.
Pods on Worker 2 (API, database) come back by themselves; the database data is on the NFS
share of the master and is not affected.
