# Architecture

## Overview

```mermaid
flowchart LR
  user([Student browser]) -->|":30080"| fe

  subgraph W1["k8s-worker1 · 192.168.111.11 · taint app=frontend:NoSchedule"]
    fe["frontend × 2<br/>nginx (unprivileged)"]
  end

  subgraph W2["k8s-worker2 · 192.168.111.12 · label app=backend"]
    be["backend × 2–4 (HPA)<br/>Flask + gunicorn"]
    db[("postgres<br/>StatefulSet")]
  end

  subgraph M["k8s-master · 192.168.111.10"]
    cp["k3s control plane<br/>CoreDNS"]
    nfs[("NFS<br/>/srv/nfs/campus")]
    mon["Prometheus · Grafana<br/>blackbox · alert-receiver"]
  end

  fe -->|"/api → :8000"| be --> |":5432"| db
  db -. "PV (NFS)" .-> nfs
  mon -. "scrape / probe" .-> fe & be

  subgraph CN["control node (WSL, Ubuntu 24.04)"]
    ans["Ansible"]
    run["GitLab Runner × 2"]
  end
  gl["gitlab.com<br/>repo · CI · registry"] <--> run
  ans -->|ssh| W1 & W2 & M
  run -->|"kubectl as gitlab-deployer"| cp
```

| Machine | Role | Runs |
|---|---|---|
| k8s-master (VM, 4 GB) | k3s server, NFS server | control plane, CoreDNS, monitoring stack, NFS exports for the database and its backups |
| k8s-worker1 (VM, 1.5 GB) | front-end node | 2 × frontend. Tainted `app=frontend:NoSchedule`, so nothing else lands there |
| k8s-worker2 (VM, 2 GB) | back-end node | 2–4 × backend, postgres, backup jobs. Labelled `app=backend`; both workloads use `nodeSelector: {app: backend}` |
| control node (WSL) | operations | Ansible, `kubectl`, two GitLab Runners, `make` shortcuts |

The VMs are VMware Workstation guests on one laptop (NAT network 192.168.111.0/24),
created by [`infra/vmware/create-vms.ps1`](../infra/vmware/create-vms.ps1) with cloud-init.

## Provisioning (no manual steps)

`ansible-playbook site.yml` takes three blank Ubuntu 24.04 VMs to a running platform:

| Play | Role | What it does |
|---|---|---|
| Preflight | – | OS version, memory, package mirror reachable |
| Base OS | `common` | mirror, packages, time zone, swap off, kernel modules and sysctls for Kubernetes, `/etc/hosts`, key-only SSH, security-only unattended upgrades |
| NFS | `nfs_server` | `/srv/nfs/campus/{postgres,backups}` exported to the cluster subnet |
| Control plane | `k3s_server` | pinned k3s `v1.37.4+k3s1`, kubeconfig for the control node |
| Workers | `k3s_agent` | joins the workers with their labels and taints from the inventory |
| Platform | `cluster_config` | namespaces, quotas, limit ranges, network policies, RBAC, PVs/PVCs, secrets from Ansible Vault |
| Monitoring | `monitoring` | kube-prometheus-stack, blackbox exporter, dashboard, alert rules |

`ansible-playbook control-node.yml` installs Docker and the GitLab Runner on the control node
and writes the deploy kubeconfig (see *Delivery*). Every playbook is idempotent: a second run
reports `changed=0`.

## Namespaces and quotas

| Namespace | Pods | CPU req / lim | Memory req / lim | NodePorts |
|---|---|---|---|---|
| `portal-frontend` | 6 | 1 / 2 | 512Mi / 1Gi | 1 |
| `portal-backend` | 8 | 1.5 / 4 | 1Gi / 2Gi | **0** |
| `portal-db` | 4 | 1 / 2 | 1Gi / 2Gi | **0** |

The quotas leave room for one surge pod during a rolling update and for the autoscaler maximum.
`services.nodeports: "0"` makes it impossible to expose the API or the database outside the
cluster, even by mistake. A `LimitRange` in each namespace gives defaults to any container
without its own requests and limits.

## Network

- Only the front-end Service is a NodePort (`30080`, `externalTrafficPolicy: Local`).
  The API and the database are `ClusterIP`.
- Every portal namespace starts from **default deny**; then only these paths are allowed:
  `browser → frontend:8080 → backend:8000 → postgres:5432`, plus `monitoring → backend:8000`.
  The database namespace denies egress as well; only the backup job may open connections (to PostgreSQL and DNS).

## Data

- PostgreSQL 17 runs as a StatefulSet with its data on an NFS PersistentVolume exported by the
  master. Deleting the pod, or the whole Worker 2 VM, does not touch the data.
- `deploy.sh` takes a `pg_dump` (Job from the `postgres-backup` CronJob) **before every deploy**;
  the CronJob also runs nightly at 02:00. Dumps go to the second NFS export. A dump is kept only
  if it finished (`pipefail` plus the end marker check), and the 10 newest are kept.
- `make restore-test` restores a fresh dump into a throwaway PostgreSQL and compares it with the
  live data ([restore test](release-night.md#backup-restore-test-22-dec-1603)). Dumps sit on the
  master's disk, the same as the data: they protect against mistakes, not against losing the master.
- [`scripts/data-fingerprint.sh`](../scripts/data-fingerprint.sh) prints row counts and an MD5 of
  the data. Same output before and after an event = nothing lost.

## Availability

| Mechanism | Setting |
|---|---|
| Replicas | front-end 2; back-end 2–4 (HorizontalPodAutoscaler, 60% CPU target) |
| Rolling update | `maxSurge: 1`, `maxUnavailable: 0` — a ready pod is removed only after its replacement is ready |
| Probes | readiness (`/api/health/ready`: the worker has booted; the database is left out on purpose, so a database outage does not empty the Service) and liveness on every container |
| Graceful stop | `preStop` sleep on nginx so the Service drops the pod before it stops |
| Failed release | `progressDeadlineSeconds: 90` makes a crash-looping rollout fail the pipeline instead of hanging |

## Delivery

```mermaid
flowchart LR
  mr["merge request"] --> lint --> test --> build --> scan
  scan -->|main only| deploy --> verify
  deploy -. failure .-> rollback
  verify -. failure .-> rollback
  tag["tag vX.Y.Z"] --> promote --> release
```

- **lint**: hadolint for the Dockerfiles; `kubeconform` and a `kubectl kustomize` render for the manifests.
- **test**: ruff and pytest with coverage (JUnit report in the merge request).
- **build**: images tagged with the commit SHA, pushed to the GitLab registry.
- **scan**: Trivy; the job **fails on any fixable CRITICAL** vulnerability.
- **deploy / verify / rollback**: only on `main`. Deploy runs `scripts/deploy.sh` (pre-deploy
  backup → apply → wait for every rollout); verify runs smoke tests through the public URL;
  if anything earlier failed, rollback runs `scripts/rollback.sh`, which only undoes a release
  if that pipeline's images are the ones running.
- **release**: on a `vX.Y.Z` tag the tested SHA images are re-tagged with the version
  (no rebuild) and a GitLab release is created.

**Runners and credentials.** Two project runners on the control node:
`campus` (build jobs, Docker socket) and `campus-deploy` (protected: `main` and `v*` tags only).
The cluster credential is not stored in GitLab at all. Ansible writes a kubeconfig for the
`gitlab-deployer` ServiceAccount to the control node and only the protected runner mounts it
into jobs. That account can manage the app namespaces and read their pods and events, and is
denied everything else (for example `kube-system` and Secrets).

## Monitoring

- **kube-prometheus-stack** trimmed for a small master: Prometheus (3 days / 2 GB retention),
  Grafana, kube-state-metrics, node-exporter. The chart's stock rules and dashboards are off.
- **Blackbox exporter** checks the portal every 15 s through the front-end Service, both the
  page and the full chain (front-end → API → database).
- **Dashboard** *Campus Portal — Health*: status tiles, availability timeline, requests and
  latency, running versions, restarts, node CPU/memory, autoscaler and quota usage.
- **Alerts** (Grafana-managed): portal down (1 min), pod crash-looping (30 s), back-end CPU
  above 80% of request (1 min), node not ready (1 min). What to do for each one is in the
  [runbook](runbook.md). Every notification goes to Slack `#portal-alerts` and to the in-cluster
  `alert-receiver` webhook, which keeps working when there is no internet.

## Security notes

- Containers run as non-root with a read-only root filesystem, no privilege escalation,
  all capabilities dropped and the `RuntimeDefault` seccomp profile.
- Images are scanned on every change, and the Trivy gate stops fixable CRITICAL findings.
  Base images are pinned to a minor version (`python:3.12-slim`,
  `nginx-unprivileged:1.31-alpine`, `postgres:17-alpine`), not to a digest, so a rebuild picks
  up patch releases; the front-end image also runs `apk upgrade` at build time.
- Secrets (database and Grafana passwords, the Slack webhook URL) live in Ansible Vault and are
  created in the cluster by Ansible; nothing secret is committed in plain text.
  `scripts/set-slack-webhook.sh` adds the webhook URL to the vault without it ever being shown
  or written to disk unencrypted.
