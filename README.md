# Campus Portal

[![pipeline](https://gitlab.com/mbabayev-devops/campus-portal/badges/main/pipeline.svg)](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines)
[![release](https://gitlab.com/mbabayev-devops/campus-portal/-/badges/release.svg)](https://gitlab.com/mbabayev-devops/campus-portal/-/releases)

Student portal (web front-end, API and PostgreSQL) delivered end to end on a three-node
Kubernetes cluster: VMs prepared by Ansible, every change built, tested, scanned and deployed by
GitLab CI/CD, and watched by Prometheus and Grafana.

Final project of the DevOps course (CE22, BHOS) — *Campus Portal Go-Live*.

The project was developed on GitLab: the merge requests (`!1`–`!19`), pipelines, releases and image
registry are in the [GitLab project](https://gitlab.com/mbabayev-devops/campus-portal). This
repository holds the same code with its full commit history and tags.

![Portal](docs/images/portal-after-maintenance.png)

| Document | |
|---|---|
| [Architecture](docs/architecture.md) | nodes, namespaces, network, data, pipeline, monitoring |
| [Release night report](docs/release-night.md) | v1.1 with zero downtime, broken v1.2.0 and rollback, Worker 2 maintenance, incident report |
| [Runbook](docs/runbook.md) | what to do when an alert fires |
| [Demo script](docs/demo.md) | the 15-minute live demo, step by step |
| [Evidence](docs/evidence) | saved `diagnostics.txt` of the failed releases |
| [Presentation](docs/presentation/campus-portal-go-live.pdf) | 18 slides, PDF ([PowerPoint](docs/presentation/campus-portal-go-live.pptx) with speaker notes) |

## What was built, step by step

The project in the order it was built: infrastructure, application, delivery, monitoring,
then the release night that tested all of it. Items from the assignment's bonus list are
marked **(bonus)**. All times are local (UTC+4).

## Infrastructure

### 1. Git repository and merge requests

Everything is in one Git repository: application, Dockerfiles, Ansible, Kubernetes manifests,
pipeline and docs. Every change went from a feature branch through a merge request into `main`:
MRs !1–!4 added the app, node provisioning, the manifests and monitoring; !5 added the pipeline;
!6–!13 are the release-night changes, fixes and docs; !14–!17 came after it (restore test,
Slack alerts, demo plan, release-notes fix). [`VERSION`](VERSION) holds the version
the images are built with.

Proof: [merged MRs](docs/images/gitlab-mrs.png), tags `v1.0.0`, `v1.1.0`, `v1.2.1`.

### 2. WSL control node

Ubuntu 24.04 in WSL 2 (distro `control-node`, user `devops`) is the only machine an operator
works on: Ansible, `kubectl`, Helm, Docker, the two GitLab Runners and the `make` shortcuts.
Set up by hand once: the distro, Ansible, `genisoimage` and the SSH key `~/.ssh/id_ed25519`.
The rest comes from [`ansible/control-node.yml`](ansible/control-node.yml) (role
[`ci_runner`](ansible/roles/ci_runner/tasks/main.yml)): systemd in WSL, Docker with a Docker Hub
mirror and log rotation, GitLab Runner `v19.7.0` (checksum verified).
It comes before the VMs because the VM script reads this machine's public key.

### 3. Host and virtual machines

One Windows laptop with VMware Workstation, NAT network `192.168.111.0/24`.
[`infra/vmware/create-vms.ps1`](infra/vmware/create-vms.ps1) builds three VMs from the Ubuntu 24.04
cloud image (25 GB disk, 2 vCPU each) and gives each a cloud-init seed ISO
([templates](infra/vmware/cloud-init)): static IP, fixed MAC, hostname, user `devops` with the
control node's SSH key, password login and root login off. Packages are left to Ansible.

| VM | IP | RAM | Role |
|---|---|---|---|
| `k8s-master` | 192.168.111.10 | 4 GB | k3s server, NFS server, monitoring (3 GB until 23 Dec) |
| `k8s-worker1` | 192.168.111.11 | 1.5 GB | front-end only |
| `k8s-worker2` | 192.168.111.12 | 2 GB | back-end and database |

### 4. Ansible project

[`ansible/`](ansible) runs from the control node. The [inventory](ansible/inventory/hosts.yml) lists
the nodes with their labels and taints, [`main.yml`](ansible/inventory/group_vars/all/main.yml) the
shared settings, [`vault.yml`](ansible/inventory/group_vars/all/vault.yml) the encrypted secrets.
Collections in [`requirements.yml`](ansible/requirements.yml): `ansible.posix`, `community.general`
and `kubernetes.core` (`>=2.4.0,<3.0.0`, for the Helm module).

[`site.yml`](ansible/site.yml) runs: preflight (Ubuntu 24.04, at least 900 MB RAM, mirror
reachable) → `common` → `nfs_server` → `k3s_server` → `k3s_agent` → `cluster_config` →
[`monitoring.yml`](ansible/monitoring.yml). Proof: a second run reports `changed=0`
([architecture](docs/architecture.md#provisioning-no-manual-steps)).

### 5. Ansible role `common`: base OS on every node

[`roles/common`](ansible/roles/common/tasks/main.yml):
- apt mirror `az.archive.ubuntu.com` (the default one timed out on the campus network);
  `nfs-common`, `open-vm-tools`, `unattended-upgrades`
- time zone Asia/Baku, swap off (now and in `/etc/fstab`), `overlay` and `br_netfilter`
  modules, IP forwarding and bridge sysctls for Kubernetes
- `/etc/hosts` entries for all nodes; SSH key-only, no root login, config checked with `sshd -t`
- unattended upgrades for security updates only, never an automatic reboot

### 6. Ansible role `nfs_server`: storage on the master

[`roles/nfs_server`](ansible/roles/nfs_server/tasks/main.yml) creates `/srv/nfs/campus/postgres` and
`/srv/nfs/campus/backups`, owned by UID 70 (the postgres user in the image), and exports them
only to the three node IPs with `root_squash`. So the database files and the backups live on
the master, not on Worker 2.

### 7. Ansible roles `k3s_*`: the Kubernetes cluster

- [`k3s_common`](ansible/roles/k3s_common/tasks/main.yml): downloads k3s `v1.37.4+k3s1` and its
  air-gap images once on the control node, checks them against the release SHA-256 list and
  copies them to the nodes. Docker Hub pulls go through `mirror.gcr.io`.
- [`k3s_server`](ansible/roles/k3s_server/templates/config.yaml.j2): Secrets encryption on,
  Traefik and ServiceLB off (NodePort is enough). Writes the admin kubeconfig to the control node
  (never to the repo) and the public cluster CA to [`ci/cluster-ca.crt`](ci/cluster-ca.crt).
- [`k3s_agent`](ansible/roles/k3s_agent/tasks/main.yml): joins both workers with the server's token.
- Every node reserves `cpu=200m,memory=256Mi` for the system, so small nodes stay responsive under load.

The version is pinned on purpose: an upgrade is a change of its own, not a side effect.

### 8. Node labels and taints

Labels and taints are data in the [inventory](ansible/inventory/hosts.yml); role
[`cluster_config`](ansible/roles/cluster_config/tasks/main.yml) applies them and reports a change
only when something was missing.
- `k8s-worker1`: label `app=frontend`, taint `app=frontend:NoSchedule`
- `k8s-worker2`: label `app=backend`

The front-end has `nodeSelector: {app: frontend}` and a toleration; the API and PostgreSQL have
`nodeSelector: {app: backend}`; monitoring is pinned to the master. Proof: `make verify`
([`scripts/verify.sh`](scripts/verify.sh)), which the pipeline also runs after every deploy.

### 9. Namespaces, quotas and Pod Security

[`k8s/platform`](k8s/platform/kustomization.yaml) is applied by Ansible, not by the pipeline.
One [namespace](k8s/platform/namespaces.yaml) per tier, each with Pod Security `restricted`
enforced; `monitoring` is `privileged` because node-exporter needs host access.

| Namespace | Pods | CPU req / lim | Memory req / lim | NodePorts |
|---|---|---|---|---|
| `portal-frontend` | 6 | 1 / 2 | 512Mi / 1Gi | 1 |
| `portal-backend` | 8 | 1.5 / 4 | 1Gi / 2Gi | 0 |
| `portal-db` | 4 | 1 / 2 | 1Gi / 2Gi | 0 |

[`quotas.yaml`](k8s/platform/quotas.yaml) leaves room for one surge pod and the autoscaler
maximum; a `LimitRange` gives defaults to any container without its own. Proof: creating a
NodePort for the API is refused with *exceeded quota: services.nodeports=0* ([demo](docs/demo.md)).

### 10. Network isolation: Services and NetworkPolicies

- Only the front-end Service is a NodePort (`30080`, `externalTrafficPolicy: Local`). The API and
  PostgreSQL are `ClusterIP`, and the quota forbids NodePorts and LoadBalancers in their namespaces.
- [`network-policies.yaml`](k8s/platform/network-policies.yaml): every portal namespace starts
  from default deny, then allows only `browser → frontend:8080 → backend:8000 → postgres:5432`
  and `monitoring → backend:8000`. The database namespace denies egress too; only the backup
  job may reach PostgreSQL and DNS.

Proof: `make verify` checks the Service types, quotas and policies in every namespace.

### 11. Secrets handling

- The PostgreSQL and Grafana passwords and the Slack webhook URL exist only in
  [`vault.yml`](ansible/inventory/group_vars/all/vault.yml), encrypted with Ansible Vault (AES-256).
  The vault password file `~/.ansible/campus-vault-pass` stays on the control node.
- Ansible creates the Kubernetes Secrets from it with `no_log`; k3s stores Secrets encrypted.
- [`set-slack-webhook.sh`](scripts/set-slack-webhook.sh) (`make slack-webhook`) reads the URL
  without echo and writes it straight into the vault, never to disk in clear text.
- No cluster credential is stored in GitLab (items 17–18). [`.gitignore`](.gitignore) blocks
  keys, kubeconfigs, `.env` and vault password files.

## Application

### 12. The application: front-end, API, database

- Front-end ([`app/frontend`](app/frontend)): static page on nginx. `/api/` is proxied to the API
  Service, resolved per request. If the API is unreachable, nginx answers a `503 maintenance`
  JSON and the page shows a maintenance notice instead of an error.
- API ([`app.py`](app/backend/portal/app.py)): Flask on gunicorn. Announcements, visit counter,
  exam schedule (`/api/exams`, v1.1.0), `/api/info` (version and pod that answered), `/api/work`
  (CPU load for the autoscaling test), health checks and Prometheus `/metrics`.
- Database: PostgreSQL 17. The API starts even when it is down; the schema is created in the
  background with retries ([`db.py`](app/backend/portal/db.py)).

Tests: ruff and pytest in [`app/backend/tests`](app/backend/tests). Proof:
[v1.0.0](docs/images/portal-v1.0.0.png), [v1.1.0](docs/images/portal-v1.1.0.png).

### 13. Containers and Dockerfiles

- [`app/backend/Dockerfile`](app/backend/Dockerfile): `python:3.12-slim`, dependencies in their own
  layer, runs as UID 10001, version and commit stored as OCI labels.
- [`app/frontend/Dockerfile`](app/frontend/Dockerfile): `nginx-unprivileged:1.31-alpine` plus
  `apk upgrade` at build time, UID 101, port 8080; the [nginx config](app/frontend/nginx/default.conf.template)
  is filled from environment variables at start.
- PostgreSQL uses the official `postgres:17-alpine`. [`ci/tools.Dockerfile`](ci/tools.Dockerfile) is
  the image for the cluster jobs (kubectl, kubeconform, jq, envsubst; checksums verified).
- Base images are pinned to a minor-version tag, not a digest, so a rebuild picks up patch
  releases. [`compose.yml`](compose.yml) runs all three tiers locally.

### 14. Application manifests

[`k8s/app`](k8s/app/kustomization.yaml) is applied by the pipeline; image names and the version
are filled in at deploy time.
- [`frontend.yaml`](k8s/app/frontend.yaml): 2 replicas on Worker 1, NodePort 30080
- [`backend.yaml`](k8s/app/backend.yaml): Deployment (2–4 pods, count owned by the HPA), ClusterIP, HPA
- [`database.yaml`](k8s/app/database.yaml): StatefulSet with 1 replica on Worker 2, ClusterIP, backup CronJob
- every container: non-root, read-only root filesystem, all capabilities dropped, `RuntimeDefault`
  seccomp, requests and limits, readiness and liveness probes
- API readiness leaves the database out on purpose, so a database outage does not empty the Service
- each rollout is recorded as `v<version> (<sha>) pipeline <id>` in `kubectl rollout history`

### 15. Persistent storage on NFS

[`storage.yaml`](k8s/platform/storage.yaml): two static NFS PersistentVolumes on the master (data
and backups, 2 Gi each), reclaim policy `Retain`, bound to fixed claims. The claims belong to the
platform layer and the pipeline's account can only read them, so a deploy can never delete the data.

Proof: `postgres-0` deleted under load, fingerprint identical
([pod failure test](docs/release-night.md#pod-failure-test-0312)); Worker 2 powered off, fingerprint
identical ([maintenance](docs/release-night.md#6-worker-2-maintenance)).

### 16. Backups and the restore test

- The `postgres-backup` CronJob dumps the database every night at 02:00, and
  [`deploy.sh`](scripts/deploy.sh) runs it as a Job before every deploy. The 10 newest dumps are kept.
- [`restore-test.sh`](scripts/restore-test.sh) (`make restore-test`) restores a fresh dump into a
  throwaway PostgreSQL (own empty data directory, no network) and compares it with the live
  data ([`fingerprint.sql`](scripts/fingerprint.sql)).
- 22 Dec, 16:03: the first run passed; the next two found that a failed `pg_dump` still left a
  20-byte "valid" `.gz` and the Job succeeded. Fixed with `pipefail`, a `pg_isready` wait, a
  `.part` file kept only if it has the dump's end marker, and rotation only after a good dump.

Proof: [restore test](docs/release-night.md#backup-restore-test-22-dec-1603) (MR !14); three runs
after the fix wrote 1211–1212 bytes each.

## Delivery

### 17. Pipeline identity with least privilege

[`rbac-deployer.yaml`](k8s/platform/rbac-deployer.yaml): ServiceAccount `gitlab-deployer` in
namespace `ci`. In the three app namespaces it may roll Deployments, the StatefulSet, Services,
the HPA and backup Jobs, and read pods, logs and events; quotas, NetworkPolicies and nodes are
read-only for the post-deploy checks. It cannot read Secrets or touch namespaces, volumes or
`kube-system`.

Proof: every cluster job prints `Cluster identity - system:serviceaccount:ci:gitlab-deployer`
([job log](docs/images/gitlab-job-deploy-fail.png)).

### 18. GitLab Runners on the control node

Two project runners with the Docker executor, registered by
[`register-runner.sh`](scripts/register-runner.sh) (tokens read without echo):
- `campus`: lint, test, build, scan, release. Uses the Docker socket; only listed images are allowed.
- `campus-deploy`: protected, so only `main` and `v*` tags can use it. Runs deploy, smoke and
  rollback, and mounts `/etc/gitlab-runner/deploy.kubeconfig` read-only, which Ansible writes
  from the `gitlab-deployer` token.

The cluster credential never leaves the control node. Two jobs run at a time.

### 19. CI/CD pipeline, stage by stage

[`.gitlab-ci.yml`](.gitlab-ci.yml). A merge request runs prepare → scan; `main` also deploys;
a `vX.Y.Z` tag only promotes and releases.

| Stage | Job | What it does |
|---|---|---|
| prepare | `tools:image` | builds the CI tools image once |
| lint | `lint:dockerfiles`, `lint:manifests` | hadolint; `kubeconform -strict` on the rendered manifests |
| test | `test:backend` | `ruff check`, `ruff format --check`, pytest with coverage, JUnit report in the MR |
| build | `build:backend`, `build:frontend` | `docker build --pull`, image tagged with the commit SHA, pushed to the GitLab registry |
| scan | `scan:backend`, `scan:frontend` | Trivy report and gate (item 20) |
| deploy | `deploy:production` | [`deploy.sh`](scripts/deploy.sh): backup → apply → wait for every rollout; on failure saves `diagnostics.txt` |
| verify | `smoke:production` | [`smoke.sh`](scripts/smoke.sh) through the public URL (both versions, DB up, announcements 200) and [`verify.sh`](scripts/verify.sh) |
| rollback | `rollback:production` | runs when anything earlier failed (item 21) |
| release | `promote`, `release` | tag pipelines only (item 22) |

Deploy and rollback share `resource_group: production`, so they never overlap. Proof:
[pipelines](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines),
[v1.2.1 pipeline](docs/images/gitlab-pipeline-v1.2.1.png).

### 20. Trivy security gate **(bonus)**

Each image is scanned twice by Trivy `0.77.0`: a HIGH and CRITICAL report for the Tests tab, then
a gate that fails the job on any CRITICAL finding that has a fix (`--ignore-unfixed`). Deploy
needs both scans.

Proof: MR !5 pipeline [3230322057](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230322057)
failed on `brotli-libs` CVE-2026-111497 in the front-end image ([job](docs/images/gitlab-job-trivy.png),
[pipeline](docs/images/gitlab-pipeline-trivy.png)). Fixed with nginx 1.31 and `apk upgrade`; the
re-run [3230336003](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230336003) was green.

### 21. Automatic rollback

`rollback:production` runs on `main` whenever an earlier job failed. [`rollback.sh`](scripts/rollback.sh)
undoes a Deployment only if its image carries this pipeline's SHA, so a failed test or scan never
rolls back a healthy production. `make rollback` runs the same script by hand.

At first the job had `needs: [deploy, smoke]`; when deploy failed, smoke was skipped and so was
the rollback (v1.2.0, item 31). Since v1.2.1 it has no `needs`. Proof: the
[rollback drill](docs/release-night.md#rollback-drill-0406) (item 35).

### 22. Release process: promote and release

- A release bumps [`VERSION`](VERSION) in its merge request. After the green `main` deploy, the
  deployed commit is tagged `vX.Y.Z` with the release notes as the tag message.
- `promote` re-tags the images that `main` tested, scanned and deployed (`:<sha>` → `:<version>`);
  nothing is rebuilt.
- `release` creates the GitLab release from the tag message, written to a file first. Passed
  inline, it went through the shell and text in backticks ran as a command: the v1.1.0 notes lost
  `GET /api/exams` (job log: `GET: not found`). Fixed in MR !17; the v1.1.0 release text was
  restored from its tag and the v1.2.1 text corrected to 1,519 requests.
- Tags: `v1.0.0`, `v1.1.0`, `v1.2.1`. v1.2.0 failed in deploy and was never tagged.

Proof: [releases](https://gitlab.com/mbabayev-devops/campus-portal/-/releases)
([screenshot](docs/images/gitlab-releases.png)).

## Monitoring

### 23. Prometheus and Grafana

Role [`monitoring`](ansible/roles/monitoring/tasks/main.yml) installs Helm `v4.3.3` and the
`kube-prometheus-stack` chart `96.9.1` with [values](k8s/monitoring/kube-prometheus-stack.values.yaml)
trimmed for a small master: Prometheus (15 s scrape, 3 days / 2 GB retention on the master's local
disk), Grafana on NodePort 30300, kube-state-metrics, node-exporter on every node. Alertmanager
and the chart's stock rules and dashboards are off.

Everything except node-exporter runs on the master, so monitoring keeps working while Worker 2 is
down. Probes, dashboard and alerts are applied from [`k8s/monitoring`](k8s/monitoring/kustomization.yaml)
only when `kubectl diff` shows a change.

### 24. Synthetic checks and application metrics

- Blackbox exporter checks the portal every 15 s through the front-end Service
  ([`probes.yaml`](k8s/monitoring/probes.yaml)): `home` (nginx only) and `chain` (front-end → API →
  PostgreSQL). Home up and chain down means limited service, for example during Worker 2 maintenance.
- A ServiceMonitor scrapes the API's `/metrics`: requests by route and status, latency, database
  up, running version.

### 25. Grafana dashboard "Campus Portal — Health"

[`campus-portal-health.json`](k8s/monitoring/dashboards/campus-portal-health.json), loaded from a
ConfigMap and set as Grafana's home page. Top row answers "is the portal healthy?": portal,
front-end, API, database, nodes, failed requests, live version. Below: availability timeline,
requests and latency, running versions, restarts, node CPU and memory, pod placement, autoscaler,
quota use, active alerts and rollout markers.

Proof: [v1.2.0 → v1.2.1](docs/images/grafana-release-v1.2.png),
[maintenance window](docs/images/grafana-maintenance-window.png). Two wrong tiles found during the
maintenance (*Cluster nodes*, *Failed requests*) were fixed in MR !11.

### 26. Alerts and Slack notifications **(bonus)**

Four Grafana-managed rules in [`campus-portal-alerts.yaml`](k8s/monitoring/alerts/campus-portal-alerts.yaml),
evaluated every 20 s. Each one names its [runbook](docs/runbook.md) section.

| Rule | Fires when |
|---|---|
| Portal is down | the chain check fails for 1 min |
| A portal pod keeps crashing | a portal container is in CrashLoopBackOff for 30 s |
| High CPU on the back-end | API CPU above 80% of its request for 1 min |
| Node not ready | a node is not Ready for 1 min |

Every notification goes to Slack `#portal-alerts` (webhook URL from the vault) and to the in-cluster
[`alert-receiver`](k8s/monitoring/alert-receiver.yaml), which logs it and works without internet.

Proof: all four rules fired on real events (items 31, 33, 27). Slack delivery was tested on 23 Dec:
a 4-minute load test (00:36–00:40) moved *High CPU on the back-end* to Pending at 00:36:50 and Firing
at 00:37:50; Grafana delivered it to Slack at 00:38:00 with no error, the alert-receiver got it too,
and the *Resolved* message followed at 00:41 ([Slack alert test](docs/release-night.md#slack-alert-test-23-dec-0036),
[screenshot](docs/images/slack-alert.png)).

### 27. Back-end autoscaling **(bonus)**

HorizontalPodAutoscaler in [`backend.yaml`](k8s/app/backend.yaml): 2–4 pods, target 60% of the
CPU request. Scale-up adds up to 2 pods per 15 s with no wait; scale-down removes 1 pod per 30 s
after a 60 s window. The back-end quota has room for 4 pods plus a surge pod.

Proof: a load test (6 clients for 150 s on `/api/work`) at 03:15: 2 → 4 pods within 30 s at 434%
CPU, back to 2 at 03:20:15; *High CPU on the back-end* fired at 03:17:20
([autoscaling test](docs/release-night.md#autoscaling-test-0315)).

## Release night, 21/22 December

During every change [`availability-probe.sh`](scripts/availability-probe.sh) (`make probe`) called
`GET /api/info` through the public NodePort every 200 ms. A request counts as failed if it does not
return `200` within 2 s. Full report: [release-night.md](docs/release-night.md).

### 28. v1.0.0: first release

Before the pipeline existed, the app was deployed from the control node with `make deploy`
(revisions marked `pipeline manual` in the rollout history). Main pipeline
[3230351305](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230351305) was the first
deploy by CI; tag `v1.0.0`, pipeline [3230370872](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230370872),
created the release. [Screenshot](docs/images/portal-v1.0.0.png).

### 29. v1.1.0 and zero-downtime rollouts

How: `maxSurge: 1` and `maxUnavailable: 0` (a ready pod is removed only after its replacement has
been ready for 5 s), readiness probes every 3 s, a 5 s `preStop` sleep so the Service drops a pod
before it stops, 2 or more pods per tier. The exam schedule needs no database change, and the page
shows it only when the API lists the feature, so old and new pods can serve side by side.

Proof: MR !6, pipeline [3230403558](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230403558):
**592 requests, 0 failed**, first v1.1.0 answer at 01:52:52
([§3](docs/release-night.md#3-v110-with-zero-downtime)).

### 30. Master memory incident and what changed

At 01:54 a Grafana memory change was applied from its branch with `ansible-playbook monitoring.yml`.
The Helm upgrade ran a second Grafana pod next to the old one; the master fell to ~30 MB free and
CoreDNS, which runs there, stopped answering. Portal errors from 01:56:36 to about 02:12; Prometheus
was OOM-killed at 02:03:55. No alert fired: monitoring was down with the master.

Changed in MR !7: Grafana uses the Recreate strategy (never two at once), 256Mi/512Mi memory, one
sidecar and the stock rules and dashboards removed. The master then stayed at ~270 MB free; the fix was
applied three times under the probe with 3,797 requests, 0 failed. Monitoring changes are now applied
only from `main`. Open items: [§7](docs/release-night.md#7-incident-master-out-of-memory-after-a-monitoring-change).

### 31. v1.2.0: the broken release and its rollback

MR !8 made the API read `DATABASE_HOST`; the Deployment still set `DB_HOST`. Unit tests passed.
- 02:38:43 deploy (backup, apply); the new API pod crash-loops with `KeyError: 'DATABASE_HOST'`,
  the two v1.1.0 pods stay in service.
- 02:40:21 the 90 s progress deadline fails the deploy job; `diagnostics.txt` is saved
  ([copy](docs/evidence/v1.2.0-diagnostics.txt)). 02:41:00 alert *A portal pod keeps crashing*.
- `rollback:production` was skipped (item 21), so at 02:42:07 `make rollback` restored v1.1.0.

Users saw nothing: 2,453 probe requests from 02:37:39 to 02:47, 0 failed. Proof: pipeline
[3230549919](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230549919)
([screenshot](docs/images/gitlab-pipeline-v1.2.0.png), [job log](docs/images/gitlab-job-deploy-fail.png)),
[§4](docs/release-night.md#4-v120--a-broken-release).

### 32. v1.2.1: the fix

MR !9, pipeline [3230584319](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230584319):
the API prefers `DATABASE_HOST` and falls back to `DB_HOST`; a new test in
[`test_config.py`](app/backend/tests/test_config.py) starts the settings with exactly the variables in
`k8s/app/backend.yaml` and fails on the v1.2.0 code; the rollback job lost its `needs`.

Rollout under the probe: **1,519 requests, 0 failed**; v1.1.0 and v1.2.1 answered side by side from
02:50:18 to 02:50:32. The tag message says 1,163 because it was written at 02:51:29, while the probe
was still running ([§5](docs/release-night.md#5-v121--the-fix)).

### 33. Worker 2 maintenance

Worker 2 runs the API and the database and no other node may run them, so the API is offline while it
is down. The goal: the front-end stays up and no data is lost. [`maintenance-worker2.sh`](scripts/maintenance-worker2.sh):
- 02:56:15 `make maintenance-start`: data fingerprint, `kubectl drain`, power off. API and DB pods `Pending`.
- The front-end shows a [maintenance notice](docs/images/portal-maintenance.png). Alerts *Portal is
  down* at 02:57:40 and *Node not ready* at 02:59:00.
- 03:03 `make maintenance-end`: node Ready, uncordoned, DB and API back, fingerprint **identical**.

API offline for 6 min 40 s. `vmrun` failed from WSL, so the VM was started on the host; the script now
prints that command. Proof: [§6](docs/release-night.md#6-worker-2-maintenance),
[after](docs/images/portal-after-maintenance.png), [dashboard](docs/images/grafana-maintenance.png).

### 34. Pod failure test

At 03:12, under the probe, one front-end pod, one API pod and `postgres-0` were deleted. Front-end
and API: 0 failed requests, the other replica answered. PostgreSQL: 2 requests timed out while the
single instance restarted. 654 requests in total; data fingerprint identical
([pod failure test](docs/release-night.md#pod-failure-test-0312)).

### 35. Rollback drill

The fixed rollback job had never run for real, so it was tested on purpose: MR !12 pointed the API
readiness probe at a path that never answers. Pipeline
[3230806496](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230806496): deploy at
04:09:47 → progress deadline at 04:11:33, diagnostics saved → `rollback:production` starts on its
own at 04:11:43 → both tiers back on `cec3e977` at 04:12:11.

**730 requests, 0 failed**. Reverted in MR !13. Proof: [drill](docs/release-night.md#rollback-drill-0406),
[diagnostics](docs/evidence/rollback-drill-diagnostics.txt).

## Operations

### 36. Operations shortcuts

[`Makefile`](Makefile) on the control node runs the same scripts as the pipeline, so every step can be
done by hand if gitlab.com is unreachable. `make help` lists them:
- setup: `cluster`, `control-node`, `monitoring`, `slack-webhook`
- release: `deploy`, `rollback`, `smoke`, `verify`, `status`
- evidence: `probe`, `fingerprint`, `restore-test`, `load`
- maintenance: `maintenance-start`, `maintenance-end`

### 37. Runbook

[`docs/runbook.md`](docs/runbook.md) has one section per alert (portal down, pod crashing, high CPU,
node not ready) and for a failed release, Worker 2 maintenance, a master short on memory and a
database restore, each with the exact commands. The restore into the live database is written down
but not drilled; `make restore-test` covers the restore step itself.

### 38. Evidence kept in `docs/evidence/`

GitLab deletes job artifacts after 30 days, so the v1.2.0 `diagnostics.txt` would be gone on
20 January 2027. Copies are kept in the repo:
- [`v1.2.0-diagnostics.txt`](docs/evidence/v1.2.0-diagnostics.txt): pods, rollout history, events,
  the `KeyError` traceback
- [`rollback-drill-diagnostics.txt`](docs/evidence/rollback-drill-diagnostics.txt): the drill release
  that never became ready

Screenshots of pipelines, jobs, releases, the portal and Grafana are in [`docs/images`](docs/images).

### 39. Live demo

[`docs/demo.md`](docs/demo.md): 15 minutes, about 9 of slides (18) and 6 live. Live: `make load`
first (240 s), then the cluster built by Ansible and the quota refusing a NodePort for the API; the
autoscaler going 2 → 4 and *High CPU* arriving in Slack; a pod deleted under `make probe` with the
fingerprint unchanged. In reserve: `make restore-test`, the pipeline history in GitLab, a live
zero-downtime release, Worker 2 maintenance.

## Requirements and where they are met

| Requirement | How | Evidence |
|---|---|---|
| GitLab repository, first release `v1.0.0` | Feature branches → merge requests → `main`; tags `v1.0.0`, `v1.1.0`, `v1.2.1` | [Releases](https://gitlab.com/mbabayev-devops/campus-portal/-/releases) |
| Containerised front-end and back-end | [`app/frontend`](app/frontend/Dockerfile) (nginx, non-root), [`app/backend`](app/backend/Dockerfile) (Flask + gunicorn) | GitLab container registry |
| Ansible prepares every node, no manual setup | [`ansible/site.yml`](ansible/site.yml): OS, NFS, k3s, platform layer, monitoring | a second run reports `changed=0` |
| Worker 1 tainted `app=frontend:NoSchedule` | [inventory](ansible/inventory/hosts.yml) + toleration in [`frontend.yaml`](k8s/app/frontend.yaml) | `make verify` |
| Back-end and DB on the node labelled `app=backend` | `nodeSelector: {app: backend}` in [`backend.yaml`](k8s/app/backend.yaml) and [`database.yaml`](k8s/app/database.yaml) | `make verify` |
| One namespace and ResourceQuota per tier | `portal-frontend`, `portal-backend`, `portal-db` — [`quotas.yaml`](k8s/platform/quotas.yaml) | `make verify` |
| Front-end reachable, back-end and DB not | NodePort 30080 for the front-end only; ClusterIP, `services.nodeports: "0"` and default-deny [NetworkPolicies](k8s/platform/network-policies.yaml) for the rest | `make verify` |
| DB data survives pod deletion | StatefulSet on an NFS PersistentVolume; backup before every deploy, restore tested | [pod failure test](docs/release-night.md#pod-failure-test-0312), [maintenance](docs/release-night.md#6-worker-2-maintenance), [restore test](docs/release-night.md#backup-restore-test-22-dec-1603) |
| App stays up if one front-end or back-end pod fails | 2+ replicas, readiness probes, `maxUnavailable: 0` | [pod failure test](docs/release-night.md#pod-failure-test-0312): 0 failed requests |
| CI builds, tests and deploys every change | [`.gitlab-ci.yml`](.gitlab-ci.yml): lint → test → build → scan → deploy → verify → rollback | [Pipelines](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines) |
| Prometheus + Grafana health dashboard | [`k8s/monitoring`](k8s/monitoring) | [screenshot](docs/images/grafana-release-v1.2.png) |
| Release v1.1 with zero downtime | rolling update under a 5 req/s probe | [592 requests, 0 failed](docs/release-night.md#3-v110-with-zero-downtime) |
| Diagnose and roll back a broken release | deploy fails on the progress deadline, `diagnostics.txt`, `rollback.sh` | [v1.2.0](docs/release-night.md#4-v120--a-broken-release), [rollback drill](docs/release-night.md#rollback-drill-0406) |
| Worker 2 maintenance without data loss | `make maintenance-start` / `maintenance-end` with a data fingerprint | [identical fingerprint](docs/release-night.md#6-worker-2-maintenance) |
| **Bonus**: Trivy gate on CRITICAL | `scan:*` jobs fail on fixable CRITICAL vulnerabilities | [red pipeline](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230322057) |
| **Bonus**: Grafana alert (CPU / crashing pod) | 4 Grafana-managed rules, including high CPU and CrashLoopBackOff; sent to Slack `#portal-alerts` and an in-cluster receiver | all 4 fired on real events; Slack delivery tested 23 Dec, 00:38 (item 26) |
| **Bonus**: back-end autoscaling | HorizontalPodAutoscaler, 2–4 pods at 60% CPU | [2 → 4 pods in 30 s under load](docs/release-night.md#autoscaling-test-0315) |

Deliverables: [repository](https://gitlab.com/mbabayev-devops/campus-portal); pipeline history with a
successful release (v1.2.1: deploy [3230584319](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230584319),
release [3230596758](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230596758)),
a failed release ([3230549919](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230549919))
and the recovery ([3230806496](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230806496));
the Grafana dashboard (item 25); this README and [`docs/`](docs); the [demo script](docs/demo.md).

## Getting started

Requirements: Windows with VMware Workstation, WSL 2 (Ubuntu 24.04) as the control node,
a GitLab project with two project runners, the Ansible Vault password in
`~/.ansible/campus-vault-pass`.

```bash
# 1. Three Ubuntu 24.04 VMs with cloud-init (PowerShell on the host)
infra/vmware/create-vms.ps1 -Start

# 2. Everything else from the control node
cd ansible
ansible-galaxy collection install -r requirements.yml
ansible-playbook site.yml           # cluster, platform layer, monitoring
ansible-playbook control-node.yml   # Docker, GitLab Runner, deploy kubeconfig
../scripts/register-runner.sh       # asks for the two runner tokens

# 3. From now on every merge to main is deployed by the pipeline
make verify        # checklist of the Kubernetes requirements
make smoke         # end-to-end test through the public URL
```

- Portal: <http://192.168.111.11:30080>
- Grafana: <http://192.168.111.10:30300> (user `admin`, password from Ansible Vault)
- Local run without Kubernetes: `docker compose up --build`, then <http://localhost:8080>

`make help` lists the operations shortcuts (`deploy`, `rollback`, `probe`, `fingerprint`,
`load`, `maintenance-start`, `maintenance-end`, …). They run the same scripts as the pipeline.

## Repository layout

```
app/          front-end (nginx + static site) and back-end (Flask API) with tests
ansible/      roles for the nodes, the cluster platform layer, monitoring and the CI runner
k8s/          platform (namespaces, quotas, policies, RBAC, storage), app, monitoring
scripts/      deploy, rollback, smoke/verify, probe, fingerprint, maintenance, diagnostics, restore test
ci/           CI tools image and the cluster CA used by the deploy kubeconfig
infra/        VMware VM creation with cloud-init
docs/         architecture, release-night report, runbook, demo script, evidence, screenshots, presentation
compose.yml   local run of the three tiers
Makefile      operations shortcuts for the control node
VERSION       version the images are built and released with
```
