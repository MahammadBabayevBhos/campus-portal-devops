# Runbook

What to do when a Grafana alert fires. Every command runs on the control node
(`kubectl` there uses the admin kubeconfig written by Ansible).

Alert notifications arrive in Slack `#portal-alerts`. Without internet they are still visible in
the cluster:

```bash
kubectl -n monitoring logs deploy/alert-receiver -f
```

New or changed Slack webhook URL (it is stored only in the encrypted vault):

```bash
make slack-webhook       # paste the URL; it is not echoed
make monitoring          # creates the Secret and restarts Grafana with it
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
   The pipeline does this automatically when the deploy or the post-deploy checks fail
   (`rollback:production`). If that job did not run, `make rollback` does the same by hand.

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

## Failed release (pipeline red in `deploy:production`)

Users are normally not affected: a new pod only replaces an old one once it is ready.

1. Open the failed job and download the `diagnostics.txt` artifact: pods, rollout history,
   events and the logs of the crashed container. The cause is usually in the last lines.
   GitLab keeps it for 30 days; copy anything worth keeping to `docs/evidence/`
   ([example from v1.2.0](evidence/v1.2.0-diagnostics.txt)).
2. `rollback:production` in the same pipeline should have run. Check what is live:
   ```bash
   kubectl -n portal-backend rollout history deployment/backend | tail -3
   curl -s http://192.168.111.11:30080/api/info
   ```
   If the broken version is still the current revision: `make rollback`.
3. Fix forward with a merge request; add a test that fails on the broken code.

## Planned maintenance of Worker 2

Worker 2 runs the API and the database, so the API is offline while it is down; the front-end
stays up and shows a maintenance notice.

```bash
make maintenance-start   # fingerprint, drain, power off
# ... maintenance ...
make maintenance-end     # start the VM, wait, uncordon, compare the fingerprint
```

If `vmrun` cannot be called from WSL (interop disabled), start the VM on the Windows host with
`vmrun -T ws start D:\VMs\campus\k8s-worker2\k8s-worker2.vmx nogui`; the script waits for the node.
Expect the alerts *Portal is down* and *Node not ready* during the window.

## Master short on memory

Symptoms: `kubectl` timeouts, Grafana not loading, portal errors while all portal pods look fine
(CoreDNS runs on the master).

```bash
ssh devops@192.168.111.10 'free -m; uptime'
kubectl top pods -n monitoring
```

Quick relief: `kubectl -n monitoring scale deploy kps-grafana --replicas=0`, then bring it back
once the master has recovered. On the laptop, free memory for the VMs
(`wsl -d control-node -u root -- sh -c "echo 3 > /proc/sys/vm/drop_caches"`).
Never run two Grafana pods at once (the chart uses the Recreate strategy for that reason).

## Restore the database from a backup

Check first that the backups restore (safe at any time, the live database is not touched):

```bash
make restore-test        # fresh dump → throwaway PostgreSQL → compare with live
```

Real restore into the live database. This has not been drilled; only the restore step itself is
what `restore-test` runs. The old database is renamed, not dropped, so it can be put back.

```bash
F=portal-YYYYMMDD-HHMMSS.sql.gz     # sudo ls -lt /srv/nfs/campus/backups on the master
kubectl -n portal-backend scale deploy backend --replicas=0      # stop writers
kubectl -n portal-db exec statefulset/postgres -c postgres -- \
  sh -c 'psql -U portal -d postgres -c "ALTER DATABASE portal RENAME TO portal_old" && createdb -U portal portal'
ssh devops@192.168.111.10 "sudo cat /srv/nfs/campus/backups/$F" | gunzip \
  | kubectl -n portal-db exec -i statefulset/postgres -c postgres -- psql -U portal -d portal -q -v ON_ERROR_STOP=1
make fingerprint
kubectl -n portal-backend scale deploy backend --replicas=2
```
