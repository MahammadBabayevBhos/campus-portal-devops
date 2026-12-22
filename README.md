# Campus Portal

[![pipeline](https://gitlab.com/mbabayev-devops/campus-portal/badges/main/pipeline.svg)](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines)
[![release](https://gitlab.com/mbabayev-devops/campus-portal/-/badges/release.svg)](https://gitlab.com/mbabayev-devops/campus-portal/-/releases)

Student portal (web front-end, API and PostgreSQL) delivered end to end on a three-node
Kubernetes cluster: VMs prepared by Ansible, every change built, tested, scanned and deployed by
GitLab CI/CD, and watched by Prometheus and Grafana.

Final project of the DevOps course (CE22, BHOS) — *Campus Portal Go-Live*.

![Portal](docs/images/portal-after-maintenance.png)

| Document | |
|---|---|
| [Architecture](docs/architecture.md) | nodes, namespaces, network, data, pipeline, monitoring |
| [Release night report](docs/release-night.md) | v1.1 with zero downtime, broken v1.2.0 and rollback, Worker 2 maintenance, incident report |
| [Runbook](docs/runbook.md) | what to do when an alert fires |
| [Demo script](docs/demo.md) | the 15-minute live demo, step by step |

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
| Release v1.1 with zero downtime | rolling update under a 5 req/s probe | 592 requests, 0 failed |
| Diagnose and roll back a broken release | deploy fails on the progress deadline, `diagnostics.txt`, `rollback.sh` | [v1.2.0](docs/release-night.md#4-v120--a-broken-release) |
| Worker 2 maintenance without data loss | `make maintenance-start` / `maintenance-end` with a data fingerprint | identical fingerprint |
| **Bonus**: Trivy gate on CRITICAL | `scan:*` jobs fail on fixable CRITICAL vulnerabilities | [red pipeline](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230322057) |
| **Bonus**: Grafana alert (CPU / crashing pod) | 4 Grafana-managed rules, including high CPU and CrashLoopBackOff; sent to Slack `#portal-alerts` and an in-cluster receiver | fired during v1.2.0 and the maintenance |
| **Bonus**: back-end autoscaling | HorizontalPodAutoscaler, 2–4 pods at 60% CPU | [2 → 4 pods in 30 s under load](docs/release-night.md#autoscaling-test-0315) |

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

`make help` lists the operations shortcuts (`deploy`, `rollback`, `probe`, `fingerprint`,
`load`, `maintenance-start`, `maintenance-end`, …). They run the same scripts as the pipeline.

## Repository layout

```
app/          front-end (nginx + static site) and back-end (Flask API) with tests
ansible/      roles for the nodes, the cluster platform layer, monitoring and the CI runner
k8s/          platform (namespaces, quotas, policies, RBAC, storage), app, monitoring
scripts/      deploy, rollback, smoke/verify, probe, fingerprint, maintenance, diagnostics
ci/           CI tools image and the cluster CA used by the deploy kubeconfig
infra/        VMware VM creation with cloud-init
docs/         architecture, release-night report, runbook, demo script
```
