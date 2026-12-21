#!/usr/bin/env bash
# Registers the two project runners of this control node with GitLab.
#
# Create them first in GitLab (Settings -> CI/CD -> Runners -> New project runner):
#   1. build runner : tag "campus",        not protected   -> lint, test, build, scan, release
#   2. deploy runner: tag "campus-deploy", "Protected" on  -> deploy, smoke, rollback
#      (protected = only pipelines of main and v* tags can use it)
# The deploy runner mounts /etc/gitlab-runner/deploy.kubeconfig (written by
# ansible/control-node.yml), so the cluster credential never leaves this machine.
#
# Tokens are read from the keyboard (or stdin, one per line) and go only into
# /etc/gitlab-runner/config.toml.
set -euo pipefail

CONFIG=/etc/gitlab-runner/config.toml
TOOLS_IMAGE="registry.gitlab.com/mbabayev-devops/campus-portal/ci-tools:*"

read -rsp "Build runner token (glrt-...): " BUILD_TOKEN; echo
read -rsp "Deploy runner token (glrt-...): " DEPLOY_TOKEN; echo
# Tokens pasted on Windows may carry a CR
BUILD_TOKEN=${BUILD_TOKEN%$'\r'}; DEPLOY_TOKEN=${DEPLOY_TOKEN%$'\r'}
for t in "$BUILD_TOKEN" "$DEPLOY_TOKEN"; do
  [[ "$t" == glrt-* ]] || { echo "That does not look like a runner token." >&2; exit 1; }
done
sudo test -f /etc/gitlab-runner/deploy.kubeconfig \
  || { echo "Run ansible-playbook control-node.yml first (deploy kubeconfig missing)." >&2; exit 1; }

register() {
  local name=$1 token=$2; shift 2
  sudo gitlab-runner register --non-interactive --config "$CONFIG" \
    --url https://gitlab.com --token "$token" --name "$name" \
    --executor docker --docker-image alpine:3.22 --docker-pull-policy if-not-present \
    "$@" >/dev/null
  echo "registered: $name"
}

register campus-build "$BUILD_TOKEN" \
  --docker-volumes /var/run/docker.sock:/var/run/docker.sock \
  --docker-volumes /cache \
  --docker-allowed-images "docker:*" \
  --docker-allowed-images "python:3.12-slim" \
  --docker-allowed-images "hadolint/hadolint:*" \
  --docker-allowed-images "aquasec/trivy:*" \
  --docker-allowed-images "alpine:*" \
  --docker-allowed-images "registry.gitlab.com/gitlab-org/release-cli:*" \
  --docker-allowed-images "$TOOLS_IMAGE"

register campus-deploy "$DEPLOY_TOKEN" \
  --docker-volumes /etc/gitlab-runner/deploy.kubeconfig:/deploy/kubeconfig:ro \
  --docker-allowed-images "$TOOLS_IMAGE"
unset BUILD_TOKEN DEPLOY_TOKEN

# Two jobs at a time (both image builds in parallel)
sudo sed -i 's/^concurrent = .*/concurrent = 2/' "$CONFIG"
sudo systemctl restart gitlab-runner
sudo gitlab-runner verify --config "$CONFIG"
