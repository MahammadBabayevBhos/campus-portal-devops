# Release night — 21/22 December 2026

All times are local (UTC+4). Pipeline numbers link to GitLab.

**How availability was measured.** During every change a probe on the control node
([`scripts/availability-probe.sh`](../scripts/availability-probe.sh)) asked the portal
`GET /api/info` through the public NodePort every 200 ms and logged the HTTP status and the
version and pod that answered. A request counts as failed if it does not return `200` within 2 s.
Grafana's blackbox checks ran in parallel every 15 s.

| # | Event | Outcome |
|---|---|---|
| 1 | Security gate (Trivy) | Pipeline blocked a CRITICAL CVE in the front-end base image; fixed and re-run |
| 2 | **v1.0.0** first release | Deployed by CI, tagged, released |
| 3 | **v1.1.0** exam schedule | Rolling update, **0 failed requests** |
| 4 | Monitoring change | **Incident**: master ran out of memory, portal errors for ~16 min (see §7) |
| 5 | **v1.2.0** broken release | Crash-looping pods, old version kept serving (**0 failed requests**), diagnosed and rolled back |
| 6 | **v1.2.1** fix | Rolling update, **0 failed requests**; pipeline rollback bug fixed too |
| 7 | Worker 2 maintenance | Drain → power off → start → uncordon; **data fingerprint identical** |

## 1. Pipeline history

![Pipelines](images/gitlab-pipelines.png)

| Pipeline | Ref | Result | What it shows |
|---|---|---|---|
| [3230322057](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230322057) | MR !5 | ❌ failed | Trivy: `brotli-libs` CVE-2026-111497 (CRITICAL, fix available) in the front-end image |
| [3230336003](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230336003) | MR !5 | ✅ | Base image moved to nginx 1.31 + `apk upgrade` |
| [3230351305](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230351305) | main | ✅ | First deploy by CI |
| [3230370872](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230370872) | v1.0.0 | ✅ | Promote + release |
| [3230403558](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230403558) | main | ✅ | v1.1.0 deployed |
| [3230417955](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230417955) | v1.1.0 | ✅ | Release |
| [3230528985](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230528985) | main | ✅ | Monitoring memory fix merged (MR !7) |
| [3230549919](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230549919) | main | ❌ failed | v1.2.0: deploy failed (progress deadline), diagnostics saved |
| [3230584319](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230584319) | main | ✅ | v1.2.1 deployed |
| [3230596758](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230596758) | v1.2.1 | ✅ | Release |

## 2. Security gate

The first CI run on the pipeline merge request failed in `scan:frontend`:

![Trivy job](images/gitlab-job-trivy.png)

The fix was a newer base image plus `apk upgrade` at build time (Alpine had already shipped
`brotli-libs 1.2.1-r0`). The next run was green and the merge request was merged.
Unfixed CRITICAL findings (no patched package exists) are ignored on purpose: the gate is for
problems we can act on.

## 3. v1.1.0 with zero downtime

Merge of MR !6 → main pipeline [3230403558](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230403558) →
rolling update of both tiers (`maxSurge: 1`, `maxUnavailable: 0`).

- During the rollout: **592 requests, 0 failed**. The first answer from v1.1.0 came at 01:52:52;
  for a short time v1.0.0 and v1.1.0 pods answered side by side, then only v1.1.0.
- Tagged `v1.1.0`; the tag pipeline re-tagged the tested images and created the release.

![v1.1.0](images/portal-v1.1.0.png)

## 4. v1.2.0 — a broken release

**Change.** The API was changed to read its database host from `DATABASE_HOST`
(the name used by the backup tooling). The Deployment still sets `DB_HOST`.
Unit tests passed, because they build the settings object directly; the merge request pipeline was green.

**Timeline**

| Time | What happened |
|---|---|
| 02:35 | MR !8 merged; main pipeline [3230549919](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230549919) builds and scans |
| 02:38:43 | `deploy.sh`: pre-deploy database backup, then `kubectl apply` |
| 02:39 | One new API pod starts and crashes; the two v1.1.0 pods stay in service (`maxUnavailable: 0`) |
| 02:40:21 | Rollout exceeds `progressDeadlineSeconds: 90`; **deploy job fails** and saves `diagnostics.txt` |
| 02:41:00 | Grafana alert **"A portal pod keeps crashing"** fires (notification received 02:41:15) |
| 02:41 | `rollback:production` shows **skipped** (see below) |
| 02:42:07 | Rollback from the control node: `make rollback` → v1.1.0 again, both tiers |

**Impact on users: none.** 2,453 probe requests between 02:37:39 and 02:47, **0 failed**, all
answered by v1.1.0.

![Failed pipeline](images/gitlab-pipeline-v1.2.0.png)

**Diagnosis.** The deploy job keeps the evidence before anything is rolled back
([`collect-diagnostics.sh`](../scripts/collect-diagnostics.sh): pods, rollout history, events and
the logs of the crashed container; a copy is kept in
[`evidence/v1.2.0-diagnostics.txt`](evidence/v1.2.0-diagnostics.txt), since GitLab deletes job
artifacts after 30 days). The artifact shows the cause in one line:

```
  File "/app/portal/config.py", line 22, in load_settings
    db_host=env["DATABASE_HOST"],
KeyError: 'DATABASE_HOST'
[ERROR] Reason: Worker failed to boot.
```

and the rollout history shows which revision to return to:

```
6   v1.1.0 (c48327e6) pipeline 3230403558
7   v1.1.0 (8c0e6c62) pipeline 3230528985
8   v1.2.0 (7b22ce9c) pipeline 3230549919
```

**Why the rollback job did not run.** `rollback:production` had
`needs: [deploy:production, smoke:production]`. When deploy failed, smoke was skipped, and
GitLab skips a job whose `needs` were skipped, even with `when: on_failure`. The rollback was
done by hand with the same script the job uses.

![Grafana during v1.2.0 and v1.2.1](images/grafana-release-v1.2.png)

*Container restarts of the crashing pod, the version switch v1.1.0 → v1.2.1, rollout markers,
availability green throughout.*

## 5. v1.2.1 — the fix

MR !9, main pipeline [3230584319](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230584319):

- The API prefers `DATABASE_HOST` and falls back to `DB_HOST`.
- A new test starts the settings with **exactly the variables in `k8s/app/backend.yaml`**.
  Run against the v1.2.0 code it fails with the same `KeyError`, so this class of bug now stops
  in the merge request.
- `rollback:production` has no `needs`: it runs whenever an earlier job failed.
  `rollback.sh` still does nothing unless this pipeline's images are the ones running,
  so a failed test or scan can never roll back a healthy production.

Rollout under the probe: **1,519 requests, 0 failed**; v1.1.0 and v1.2.1 answered side by side
for about 15 s (02:50:18–02:50:32). Tagged `v1.2.1`. The tag message says 1,163 requests: it
was written at 02:51:29, while the probe (02:46:57–02:52:42) was still running.

## 6. Worker 2 maintenance

Worker 2 runs the API and the database (both pinned to `app=backend`), so while it is down the
API is offline by design. The goal is that the front-end stays up and **no data is lost**.

| Time | Step |
|---|---|
| 02:52:43 | Marker row written through the portal: announcement *"Back-end server maintenance tonight"* |
| 02:56:15 | `maintenance-worker2.sh start` (`make maintenance-start`): fingerprint, `kubectl drain k8s-worker2`, `systemctl poweroff` |
| 02:57:32 | Node `NotReady`; API and database pods `Pending` (no other node may run them) |
| 02:57:40 | Grafana alert **"Portal is down"** fires (chain check); 02:59:00 **"Node not ready"** |
| 03:00:04 | VM started (`vmrun start`) |
| 03:03 | `maintenance-worker2.sh end`: node `Ready`, uncordoned, database and API ready; fingerprint compared |

```
before  announcements | 3 | 7984d7ede91cdcdbbef2832a99b141c5
        visits        | 4 | a87ff679a2f3e71d9181a67b7542122c
after   announcements | 3 | 7984d7ede91cdcdbbef2832a99b141c5
        visits        | 4 | a87ff679a2f3e71d9181a67b7542122c
==> Identical: no data was lost
```

- The front-end stayed up and showed a maintenance notice instead of an error (one 15-second
  home check failed during the master stall described below):

  ![During maintenance](images/portal-maintenance.png)

- API unavailable for **6 min 40 s** (02:56:23–03:03:03; 193 of 1,261 probe requests).
- After the maintenance the marker announcement is still there:

  ![After maintenance](images/portal-after-maintenance.png)

![Grafana during maintenance](images/grafana-maintenance.png)

Two dashboard tiles in this screenshot were wrong, and both are fixed (MR !11):
*Cluster nodes* showed **1 / 3** because the query subtracted Worker 2 twice (not Ready *and*
cordoned); the real value was 2 / 3. *Failed requests* showed a green **0%** although the API
was down, because no traffic at all was shown as 0%; it now shows **No traffic**.

**Two things that did not go to plan**

1. `vmrun.exe` could not be started from the WSL control node (Windows interop returned 126),
   so the VM was started on the Windows host and the script only waited for the node.
   The script now prints that instruction instead of failing.
2. While Worker 2 was booting, the laptop ran short of RAM and the master VM stalled for about
   two minutes (03:00:37–03:02:40: slow datastore, a missed node lease, Prometheus restarted).
   Grafana logged a `DatasourceError` and the "Portal is down" alert closed at 03:02:20, about
   40 s before the API was really back. Same root cause as §7.

## Pod failure test (03:12)

One pod of each tier deleted while the probe was running
(`kubectl delete pod ...`, then `make fingerprint`):

| Deleted | Probe result |
|---|---|
| one front-end pod (03:12:01) | 0 failed — the other replica served, a new pod was ready in seconds |
| one back-end pod (03:12:32) | 0 failed |
| `postgres-0` (03:13:07) | 2 requests timed out (03:13:09, 03:13:12) while the single database instance restarted; ready at 03:13:11 |

654 requests in total, 2 failed. Data fingerprint before and after: identical
(the database files are on the NFS volume, not in the pod).

## Autoscaling test (03:15)

`scripts/load-test.sh` with 6 clients for 150 s on `/api/work`, a CPU-bound endpoint.

| Time | Back-end CPU (of request) | Pods |
|---|---|---|
| 03:15:47 | 2% | 2 |
| 03:16:15 | 434% | **4** (the maximum) |
| 03:18:17 | load stopped | 4 |
| 03:19:45 | 2% | 3 |
| 03:20:15 | 2% | 2 |

The autoscaler added two pods within 30 s and removed them one at a time after the
60-second scale-down window, as configured in [`backend.yaml`](../k8s/app/backend.yaml).
The Grafana alert **"High CPU on the back-end"** fired at 03:17:20 and resolved at 03:19:20,
so all four alert rules have now fired on a real event.

## Rollback drill (04:06)

On v1.2.0 the `rollback:production` job was skipped, and the fix in MR !9 had never run for
real. So it was tested on purpose: MR !12 changed the API readiness probe to a path that never
answers, and was merged to main. Pipeline
[3230806496](https://gitlab.com/mbabayev-devops/campus-portal/-/pipelines/3230806496):

| Time | What happened |
|---|---|
| 04:09:47 | `deploy:production` applies the drill release; one new API pod starts and never becomes ready |
| 04:11:33 | `deployment "backend" exceeded its progress deadline`; the job saves `diagnostics.txt` and fails |
| 04:11:43 | **`rollback:production` starts on its own** |
| 04:12:11 | Both tiers back on the previous images (`cec3e977`); `Rollback finished` |

The probe ran through the whole drill: **730 requests between 04:09:47 and 04:12:30, 0 failed**.
The job's `diagnostics.txt` is kept in
[`evidence/rollback-drill-diagnostics.txt`](evidence/rollback-drill-diagnostics.txt).
The two old API pods were never removed (`maxUnavailable: 0`). The drill change was then
reverted in MR !13.

## Backup restore test (22 Dec, 16:03)

A backup only counts once it has been restored, and until now none had been. `make restore-test`
([`scripts/restore-test.sh`](../scripts/restore-test.sh)) takes a fresh dump, restores it into a
throwaway PostgreSQL in a Job on Worker 2 (own empty data directory, no network, so the live
database is never touched) and compares the result with the live fingerprint.

The first run passed. The next two runs failed, and they found a real bug:

| Time | What happened |
|---|---|
| 16:03:51 | Dump 1212 bytes, restored, data identical to live |
| 16:04:38 | `pg_dump: connection to server at "postgres" … failed: Connection refused`, yet the Job **succeeded** and logged `backup written` |
| 16:05:16 | Same again; both files were 20-byte empty gzip archives |

- **Why the Job succeeded:** `pg_dump | gzip > file` returns gzip's exit code, so a failed dump
  still produced a "valid" empty archive.
- **Why it mattered:** rotation keeps the 10 newest files, so a run of empty dumps would have
  pushed every good backup out.
- **Why the connection was refused:** most likely the new pod started before the network policy
  controller allowed its IP through to PostgreSQL. The first dump of the night did not hit it,
  later ones did.

Fix in [`database.yaml`](../k8s/app/database.yaml):

- `set -o pipefail`;
- wait until `pg_isready` answers, up to 60 s;
- write to `.part`, and only keep the file if it ends with `PostgreSQL database dump complete`;
- rotate only after a good dump.

The restore test now also fails if any kept dump lacks that end marker.

Checked before merging with one-off Jobs built from the new template; the live CronJob was not
touched. Three runs wrote 1211–1212 bytes each. A Job the network policy blocks now **fails**
and leaves no file. The two empty dumps were deleted.

## Slack alert test (23 Dec, 00:36)

After alerts were connected to Slack (MR !15), a real alert was raised instead of relying on
Grafana's test button: `scripts/load-test.sh` with 6 clients for 4 minutes.

| Time | What happened |
|---|---|
| 00:36:09 | Load starts; within a minute the autoscaler goes from 2 to 4 API pods |
| 00:36:50 | *High CPU on the back-end* is Pending (API CPU at ~340% of its request) |
| 00:37:50 | Firing after the rule's 1 minute |
| 00:38:00 | Grafana delivers it to Slack (no error) and to the in-cluster alert-receiver |
| 00:40:09 | Load ends |
| 00:41 | The *Resolved* message arrives in Slack |

All requests during the test returned 200 (about 24 per second at the peak).

![Slack channel portal-alerts](images/slack-alert.png)

*Both messages in Slack `#portal-alerts`: firing at 00:38, resolved at 00:41.*

![Grafana during the load test](images/grafana-load-slack-test.png)

*API requests, the autoscaler going 2 → 4 → 2 and back-end CPU against the 60% target.*

![Contact point campus-ops](images/grafana-contact-points.png)

*The provisioned contact point `campus-ops`: Slack and the in-cluster webhook, each with its last
delivery. The webhook URL itself is not shown anywhere: it lives in Ansible Vault.*

## 7. Incident: master out of memory after a monitoring change

**Impact.** Portal requests failed from 01:56:36 until about 02:12 (64 of 161 probe requests
failed in the first three minutes, then that probe run ended). Grafana and the
Kubernetes API were unreachable for the same period. No data was lost.

**Timeline**

| Time | What happened |
|---|---|
| 01:50 | Commit raises the Grafana memory limit (Grafana sat at its 320Mi limit and was slow) |
| 01:54 | `ansible-playbook monitoring.yml` → Helm upgrade; the default *RollingUpdate* starts a second Grafana pod (+3 sidecars) next to the old one |
| 01:56:36 | First failed portal request. Master (3 GB) has ~30 MB available, load average 42–50, API server TLS timeouts |
| 02:03:55 | Kernel OOM killer stops Prometheus |
| 02:05–02:10 | Ansible run stopped; Grafana containers stopped on the node; `kubectl scale deploy kps-grafana --replicas=0`; WSL page cache dropped on the host (free RAM 1.6 → 3.4 GB) |
| ~02:12 | CoreDNS answers again, portal back (verified 02:13) |
| 02:15 | Helm release stuck in `pending-upgrade` → `helm rollback kps 1` |

**Root cause.** CoreDNS runs on the master. When the master ran out of memory, the front-end
could no longer resolve the API's Service name, so a monitoring change took the portal down.
Contributing: the laptop itself was short of RAM (WSL had grown to 3–4 GB) and part of the
master VM was paged out by VMware.

**Fixes (MR !7)**

- Grafana uses the **Recreate** strategy: there is never a second Grafana pod on the master.
  Ansible switches an existing installation once before the upgrade (the API server rejects
  a leftover `rollingUpdate` block).
- Grafana request 256Mi / limit 512Mi; datasources sidecar removed; the chart's stock rules and
  ~25 dashboards turned off (our alerts and dashboard do not use them).
- Result: master steady at ~270 MB available instead of ~30 MB. The fix was applied three times
  under the probe: **3,797 requests, 0 failed**; the second Ansible run reported `changed=0`.

**Process.** The change was applied from its branch with `ansible-playbook monitoring.yml`
before MR !7 was reviewed and merged (02:28), and with no check of the master's free memory.
The application has a pipeline; the platform layer did not have the same discipline. From then
on monitoring changes were applied only from `main`, after the merge request.

**Alerting.** No alert fired during this outage: Prometheus, Grafana and the alert receiver run
on the master, so they went down with it.

**Done since**

- 23 Dec: the master has 4 GB instead of 3 GB ([`create-vms.ps1`](../infra/vmware/create-vms.ps1)). The VM was
  shut down cleanly and restarted; afterwards every pod was Running and the data fingerprint was
  unchanged. Available memory on the master went from about 200 MB to about 1.7 GB.

**Still open**

- An uptime check from outside the cluster (for example from the control node), so an outage
  of the master is noticed even when monitoring is down with it.
- Cap the WSL VM's memory on the host (`.wslconfig`) so the control node cannot squeeze the VMs.
- Move CoreDNS and monitoring apart, so the control plane does not share the master with
  Prometheus and Grafana.
- Add a check to the monitoring role that refuses to upgrade when the master has less than
  ~400 MB available.
