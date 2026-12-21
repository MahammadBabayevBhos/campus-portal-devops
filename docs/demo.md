# 15-minute demo

Before the demo: VMs running, control node open, two browser tabs (portal and Grafana
dashboard *Campus Portal — Health*), GitLab project open. Every command runs on the control node
from the repository root.

| Minute | Show | Command / page |
|---|---|---|
| 0–2 | **The goal and the result**: portal live, architecture picture | portal tab; [architecture](architecture.md) |
| 2–4 | **Cluster built by Ansible**: three nodes, labels, taint, pods per node | `kubectl get nodes -L app` · `make status` · `make verify` |
| 4–6 | **Isolation**: only the front-end has a NodePort; trying to expose the API is refused by the quota | `kubectl get svc -A \| grep portal` · `kubectl -n portal-backend create service nodeport api-test --tcp=8000:8000 --dry-run=server` → *exceeded quota: services.nodeports=0* |
| 6–9 | **Pipeline**: merge request → lint, test, build, Trivy, deploy, verify. Red Trivy run and the fix | GitLab → Pipelines; pipeline 3230322057, job `scan:frontend` |
| 9–11 | **Zero-downtime release**: probe in one terminal, deploy in another; versions switch, no failed requests | `make probe` · merge a change, or `make deploy` |
| 11–13 | **Broken release and rollback**: failed pipeline 3230549919, `diagnostics.txt` with the `KeyError`, rollback | GitLab → job `deploy:production` → artifacts · `kubectl -n portal-backend rollout history deploy/backend` |
| 13–14 | **Resilience and data**: delete a pod while probing; fingerprint | `kubectl -n portal-backend delete pod <one>` · `make fingerprint` |
| 14–15 | **Monitoring and bonuses**: dashboard, alerts, autoscaling | Grafana; `make load` and watch *Back-end autoscaler: pods* |

Keep in reserve (if asked):

- Worker 2 maintenance: `make maintenance-start`, `make maintenance-end` (about 7 minutes; the
  release-night report has the recorded run with screenshots).
- The master memory incident and what was changed — [release night §7](release-night.md#7-incident-master-out-of-memory-after-a-monitoring-change).
- How the pipeline reaches the cluster without storing a credential in GitLab —
  [architecture → Delivery](architecture.md#delivery).
