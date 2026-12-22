# Shortcuts for the control node. The same scripts run in the GitLab pipeline,
# so every step can also be done by hand if gitlab.com is unreachable.

REGISTRY  ?= registry.gitlab.com/mbabayev-devops/campus-portal
SHA       ?= $(shell git rev-parse --short=8 HEAD)
VERSION   ?= $(shell cat VERSION)
PORTAL    ?= http://192.168.111.11:30080
LOAD_SECONDS ?= 240

export BACKEND_IMAGE  ?= $(REGISTRY)/backend:$(SHA)
export FRONTEND_IMAGE ?= $(REGISTRY)/frontend:$(SHA)
export APP_VERSION    ?= $(VERSION)
export PORTAL_URL     ?= $(PORTAL)

.PHONY: help cluster control-node monitoring slack-webhook deploy rollback verify smoke status probe fingerprint restore-test load maintenance-start maintenance-end

help:          ## List the targets
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-18s %s\n", $$1, $$2}'

cluster:       ## Prepare the three nodes and the platform layer (Ansible)
	cd ansible && ansible-playbook site.yml

control-node:  ## Docker + GitLab Runner on this machine (Ansible)
	cd ansible && ansible-playbook control-node.yml

monitoring:    ## Prometheus, Grafana, dashboard and alerts only (Ansible)
	cd ansible && ansible-playbook monitoring.yml

slack-webhook: ## Store the Slack webhook URL for alerts in the vault
	scripts/set-slack-webhook.sh

deploy:        ## Deploy the current commit's images (same script as CI)
	scripts/deploy.sh

rollback:      ## Roll the app back one revision
	CI_COMMIT_SHORT_SHA= scripts/rollback.sh

smoke:         ## Smoke test through the public NodePort
	scripts/smoke.sh

verify:        ## Check every Kubernetes requirement of the assignment
	scripts/verify.sh

status:        ## Pods per node
	kubectl get pods -A -o wide --field-selector metadata.namespace!=kube-system

probe:         ## Live availability check (Ctrl+C prints the summary)
	scripts/availability-probe.sh $(PORTAL)

fingerprint:   ## Row count + checksum of the portal data
	scripts/data-fingerprint.sh

restore-test:  ## Restore a fresh backup into a throwaway DB and compare with live
	scripts/restore-test.sh

load:          ## CPU load on the back-end for the autoscaling demo
	scripts/load-test.sh $(PORTAL) $(LOAD_SECONDS)

maintenance-start: ## Drain Worker 2 and shut it down
	scripts/maintenance-worker2.sh start

maintenance-end:   ## Start Worker 2 again and uncordon it
	scripts/maintenance-worker2.sh end
