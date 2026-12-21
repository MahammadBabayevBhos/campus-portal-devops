#!/usr/bin/env bash
# Validates every Kubernetes manifest against the API schema of the cluster version.
set -euo pipefail
cd "$(dirname "$0")/../.."
K8S_VERSION="${K8S_VERSION:-1.37.0}"

export BACKEND_IMAGE=registry.example/backend:lint FRONTEND_IMAGE=registry.example/frontend:lint \
       APP_VERSION=0.0.0 CHANGE_CAUSE=lint

for layer in platform app; do
  echo "==> k8s/${layer}"
  kubectl kustomize "k8s/${layer}" \
    | envsubst '${BACKEND_IMAGE} ${FRONTEND_IMAGE} ${APP_VERSION} ${CHANGE_CAUSE}' \
    | kubeconform -strict -summary -kubernetes-version "$K8S_VERSION" -
done
