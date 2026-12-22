# 15-minute demo

Before the demo: VMs running, control node open, browser tabs for the portal, the Grafana
dashboard *Campus Portal — Health* and Slack `#portal-alerts`, GitLab project open. Every command runs on the control node
from the repository root.

The slot is 15 minutes for the slides and the live part together: about 9 minutes of slides
(18 slides), then 6 minutes live. The slides already show every pipeline, so the live part shows
what they cannot: the real cluster refusing mistakes, an alert arriving in Slack, a pod killed
under load with no failed request.

| Minute | Show | Command / page |
|---|---|---|
| 0–8:45 | **Slides**: result, build, release night, incident, autoscaling and alerts, restore test, checklist | presentation |
| 8:45 | **Start the load first**: the *High CPU* alert needs about 1 min 50 s to reach Slack (1 min to fire, then the next evaluation) | `make load` (6 clients, 240 s) in a second terminal |
| 8:50–10:20 | **Cluster built by Ansible, and isolation**: three nodes, labels, taint, pods per node; exposing the API is refused by the quota; the API port is closed from outside | `kubectl get nodes -L app` · `make status` · `kubectl -n portal-backend create service nodeport api-test --tcp=8000:8000 --dry-run=server` → *exceeded quota: services.nodeports=0* · `curl -m 5 http://192.168.111.12:8000/api/info` |
| 10:20–11:50 | **Autoscaling and the alert**: *Back-end autoscaler: pods* goes 2 → 4; *High CPU on the back-end* arrives in Slack `#portal-alerts` | Grafana dashboard · Slack |
| 11:50–13:50 | **Resilience and data**: delete a front-end pod, then a back-end pod, while probing; 0 failed; the data fingerprint does not change | `make probe` · `kubectl -n portal-frontend delete pod <one>` · `kubectl -n portal-backend delete pod <one>` · Ctrl+C · `make fingerprint` |
| 13:50–15 | Questions, or `make restore-test` (under a minute) | |

During the load test the master's CPU runs near 100% for a few minutes; start nothing else heavy
until it ends. If Grafana is slow, the autoscaling and Slack slide shows the recorded run.

Keep in reserve (if asked):

- A live zero-downtime release: `make probe` in one terminal, merge a small change, watch the
  versions switch with no failed request.
- Backups that really restore: `make restore-test` (under a minute): a fresh dump restored into a
  throwaway PostgreSQL and compared with the live data; the first run found empty dumps
  ([restore test](release-night.md#backup-restore-test-22-dec-1603)).
- Pipeline history in GitLab: the red Trivy run (3230322057), the red v1.2.0 deploy with its
  `diagnostics.txt` (3230549919, also kept in [`evidence/`](evidence)), releases v1.0.0 → v1.2.1.
- Worker 2 maintenance: `make maintenance-start`, `make maintenance-end` (about 7 minutes; the
  release-night report has the recorded run with screenshots).
- The master memory incident and what was changed — [release night §7](release-night.md#7-incident-master-out-of-memory-after-a-monitoring-change).
- How the pipeline reaches the cluster without storing a credential in GitLab —
  [architecture → Delivery](architecture.md#delivery).
