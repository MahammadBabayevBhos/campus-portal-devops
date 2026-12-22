#!/usr/bin/env bash
# Backup restore test: a backup only counts once it has been restored.
#   1. take a fresh pg_dump (a Job from the postgres-backup CronJob),
#   2. restore it into a throwaway PostgreSQL inside a Job on Worker 2
#      (its own empty data directory and no network, so the live database is never touched),
#   3. compare the restored data with the live fingerprint.
# Prints the restore time; exits non-zero if the restore fails or the data differs.
set -euo pipefail

NS=portal-db
DIR=$(dirname "$0")
STAMP=$(date +%Y%m%d-%H%M%S)
DUMP_JOB=restore-test-dump-$STAMP
RESTORE_JOB=restore-test-$STAMP
SQL=$(grep -v '^--' "$DIR/fingerprint.sql" | tr '\n' ' ')
IMAGE=$(kubectl -n $NS get statefulset postgres \
  -o jsonpath='{.spec.template.spec.containers[?(@.name=="postgres")].image}')

cleanup() {
  [ -z "${KEEP_JOBS:-}" ] || return 0     # KEEP_JOBS=1 leaves the Jobs for debugging
  kubectl -n $NS delete job "$DUMP_JOB" "$RESTORE_JOB" --ignore-not-found --wait=false >/dev/null 2>&1 || true
}
trap cleanup EXIT

# wait_job <name> <seconds>: 0 when the Job succeeded, 1 when it failed or timed out
wait_job() {
  local s
  for _ in $(seq "$2"); do
    s=$(kubectl -n $NS get job "$1" -o jsonpath='{.status.succeeded}/{.status.failed}')
    case "$s" in
      1/*) return 0 ;;
      */[1-9]*) kubectl -n $NS logs "job/$1" --tail=20 || true; return 1 ;;
    esac
    sleep 1
  done
  echo "timed out waiting for job $1"
  return 1
}

before=$(bash "$DIR/data-fingerprint.sh")
echo "== live data"
echo "$before"

echo "== 1. fresh dump"
kubectl -n $NS create job "$DUMP_JOB" --from=cronjob/postgres-backup >/dev/null
wait_job "$DUMP_JOB" 180
line=$(kubectl -n $NS logs "job/$DUMP_JOB" | grep '^backup written:' || true)
dump=$(sed -n 's|^backup written: /backups/\([^ ]*\) .*|\1|p' <<<"$line")
size=$(sed -n 's|.*(\(.*\))$|\1|p' <<<"$line")
[ -n "$dump" ] || { echo "no dump file in the job log"; exit 1; }
echo "$dump ($size)"
after=$(bash "$DIR/data-fingerprint.sh")

echo "== 2. restore into a throwaway PostgreSQL ($IMAGE)"
kubectl apply -f - >/dev/null <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: $RESTORE_JOB
  namespace: $NS
  labels: {app: restore-test}
spec:
  backoffLimit: 0
  activeDeadlineSeconds: 300
  ttlSecondsAfterFinished: 600
  template:
    metadata:
      labels: {app: restore-test}
    spec:
      restartPolicy: Never
      nodeSelector: {app: backend}
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 70
        runAsGroup: 70
        seccompProfile: {type: RuntimeDefault}
      containers:
        - name: restore
          image: $IMAGE
          imagePullPolicy: IfNotPresent
          command: ["/bin/sh", "-c"]
          args:
            - |
              set -eu
              export PGDATA=/work/data
              initdb -U portal --auth=trust --no-locale >/tmp/initdb.log 2>&1 || { cat /tmp/initdb.log; exit 1; }
              pg_ctl -w -l /tmp/pg.log -o "-c listen_addresses='' -c shared_buffers=32MB -k /work" start >/dev/null
              createdb -h /work -U portal portal
              t0=\$(date +%s)
              gunzip -c "/backups/\$DUMP_FILE" | psql -h /work -U portal -d portal -q -v ON_ERROR_STOP=1 >/dev/null
              echo "restore_seconds \$((\$(date +%s) - t0))"
              echo "backups_kept \$(ls /backups/portal-*.sql.gz | wc -l)"
              for b in /backups/portal-*.sql.gz; do
                zcat "\$b" 2>/dev/null | tail -n 5 | grep -q 'PostgreSQL database dump complete' || echo "incomplete \${b#/backups/}"
              done
              psql -h /work -U portal -d portal -At -F ' | ' -c "\$FP_SQL" | sed 's/^/data /'
              pg_ctl -w stop >/dev/null
          env:
            - {name: DUMP_FILE, value: "$dump"}
            - {name: FP_SQL, value: "$SQL"}
          resources:
            requests: {cpu: 100m, memory: 128Mi}
            limits: {cpu: 500m, memory: 256Mi}
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: {drop: [ALL]}
          volumeMounts:
            - {name: backups, mountPath: /backups, readOnly: true}
            - {name: work, mountPath: /work}
            - {name: run, mountPath: /var/run/postgresql}
            - {name: tmp, mountPath: /tmp}
      volumes:
        - name: backups
          persistentVolumeClaim: {claimName: postgres-backups, readOnly: true}
        - {name: work, emptyDir: {sizeLimit: 512Mi}}
        - {name: run, emptyDir: {}}
        - {name: tmp, emptyDir: {}}
EOF
wait_job "$RESTORE_JOB" 240
out=$(kubectl -n $NS logs "job/$RESTORE_JOB")
secs=$(sed -n 's/^restore_seconds //p' <<<"$out")
kept=$(sed -n 's/^backups_kept //p' <<<"$out")
broken=$(sed -n 's/^incomplete //p' <<<"$out")
restored=$(sed -n 's/^data //p' <<<"$out")
echo "$restored"

echo "== 3. compare"
# The visit counter can move while the dump runs (someone opens the portal);
# the restored copy must then match the live data from before or after the dump.
if [ "$restored" != "$before" ] && [ "$restored" != "$after" ]; then
  echo "== restore test FAILED: restored data differs from live"
  diff <(echo "$after") <(echo "$restored") || true
  exit 1
fi
if [ -n "$broken" ]; then
  echo "== restore test FAILED: the fresh dump restores, but older dumps are incomplete:"
  echo "$broken"
  exit 1
fi
echo "== restore test PASSED: $dump ($size) restored in ${secs}s, data identical to live; all $kept kept dumps complete"
