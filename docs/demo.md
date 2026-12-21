# 15-minute demo

Before the demo: VMs running, control node open, two browser tabs (portal and Grafana
dashboard *Campus Portal — Health*), GitLab project open. Every command runs on the control node
from the repository root.

The slot is 15 minutes for the slides and the live part together: about 7 minutes of slides,
then 8 minutes live. The live part shows what the slides cannot: the real cluster and the real
pipeline history.

| Minute | Show | Command / page |
|---|---|---|
| 0–7 | **Slides**: architecture, pipeline, release night, incident, requirements checklist | presentation |
| 7–9 | **Cluster built by Ansible, and isolation**: three nodes, labels, taint, pods per node; trying to expose the API is refused by the quota | `kubectl get nodes -L app` · `make status` · `kubectl -n portal-backend create service nodeport api-test --tcp=8000:8000 --dry-run=server` → *exceeded quota: services.nodeports=0* |
| 9–11 | **Pipeline history**: red Trivy run and the fix; red v1.2.0 deploy with `diagnostics.txt`; releases v1.0.0 → v1.2.1 | GitLab → Pipelines (3230322057, 3230549919) → job artifacts · Deploy → Releases |
| 11–13 | **Resilience and data**: delete a pod while probing; the data fingerprint does not change | `make probe` · `kubectl -n portal-backend delete pod <one>` · `make fingerprint` |
| 13–15 | **Monitoring and autoscaling**: dashboard, alert rules, load test | Grafana; `make load` and watch *Back-end autoscaler: pods* |

Keep in reserve (if asked):

- A live zero-downtime release: `make probe` in one terminal, merge a small change, watch the
  versions switch with no failed request.
- Worker 2 maintenance: `make maintenance-start`, `make maintenance-end` (about 7 minutes; the
  release-night report has the recorded run with screenshots).
- The master memory incident and what was changed — [release night §7](release-night.md#7-incident-master-out-of-memory-after-a-monitoring-change).
- How the pipeline reaches the cluster without storing a credential in GitLab —
  [architecture → Delivery](architecture.md#delivery).
