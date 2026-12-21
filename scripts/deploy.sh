#!/usr/bin/env bash
# Deploys the application layer (k8s/app) with the images of this pipeline.
# Required: BACKEND_IMAGE, FRONTEND_IMAGE, APP_VERSION. Optional: CI_* variables.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${BACKEND_IMAGE:?}" "${FRONTEND_IMAGE:?}" "${APP_VERSION:?}"
SHA="${CI_COMMIT_SHORT_SHA:-local}"
export BACKEND_IMAGE FRONTEND_IMAGE APP_VERSION
export CHANGE_CAUSE="v${APP_VERSION} (${SHA}) pipeline ${CI_PIPELINE_ID:-manual}"
TIMEOUT="${ROLLOUT_TIMEOUT:-120s}"

echo "==> Deploying v${APP_VERSION} (${SHA})"
echo "    backend:  ${BACKEND_IMAGE}"
echo "    frontend: ${FRONTEND_IMAGE}"

# 1. Safety net: dump the database before changing anything
if kubectl -n portal-db get statefulset postgres >/dev/null 2>&1 \
   && [ "$(kubectl -n portal-db get statefulset postgres -o jsonpath='{.status.readyReplicas}')" = "1" ]; then
  job="pre-deploy-${CI_PIPELINE_ID:-$(date +%s)}"
  echo "==> Pre-deploy backup (job ${job})"
  kubectl -n portal-db create job "$job" --from=cronjob/postgres-backup
  kubectl -n portal-db wait --for=condition=complete "job/$job" --timeout=90s
  kubectl -n portal-db logs "job/$job" | tail -1
else
  echo "==> Database not running yet, skipping pre-deploy backup"
fi

# 2. Render and apply (only these variables are substituted; CHANGE_CAUSE is
#    what "kubectl rollout history" shows for the new revision)
kubectl kustomize k8s/app \
  | envsubst '${BACKEND_IMAGE} ${FRONTEND_IMAGE} ${APP_VERSION} ${CHANGE_CAUSE}' \
  | kubectl apply -f -

# 3. Wait for every tier. A crash-looping release fails here (progressDeadlineSeconds).
echo "==> Waiting for rollouts (timeout ${TIMEOUT})"
kubectl -n portal-db rollout status statefulset/postgres --timeout="$TIMEOUT"
kubectl -n portal-backend rollout status deployment/backend --timeout="$TIMEOUT"
kubectl -n portal-frontend rollout status deployment/frontend --timeout="$TIMEOUT"
echo "==> v${APP_VERSION} is live"
