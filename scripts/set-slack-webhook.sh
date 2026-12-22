#!/usr/bin/env bash
# Stores the Slack incoming-webhook URL for Grafana alerts in the Ansible Vault
# (encrypted in Git, like the other passwords). The URL is read without echo and is
# never written to disk in clear text. Afterwards: make monitoring
set -euo pipefail

cd "$(dirname "$0")/../ansible"          # ansible.cfg there points at the vault password file
VAULT=inventory/group_vars/all/vault.yml

read -rsp "Slack webhook URL: " url
echo
if [[ ! "$url" =~ ^https://hooks\.slack\.com/services/[A-Za-z0-9/_-]+$ ]]; then
  echo "That is not a Slack incoming-webhook URL (https://hooks.slack.com/services/...)." >&2
  exit 1
fi

new=$({ ansible-vault view "$VAULT" | grep -v '^vault_slack_webhook_url:'
        printf 'vault_slack_webhook_url: "%s"\n' "$url"; } | ansible-vault encrypt --output - -)
printf '%s\n' "$new" > "$VAULT"
echo "Saved to $VAULT (encrypted). Next: make monitoring"
