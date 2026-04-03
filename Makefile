##
## Proxmox Infrastructure — Makefile
## Run `make help` to see all available targets.
##
## Workflow (fresh cluster):
##   1. make template-all        → Build golden images on Proxmox
##   2. make tf-test-init        → Initialize Terraform providers (first time)
##   3. make tf-test-apply       → Provision VMs + auto-setup ansible-master
##   4. SSH into ansible-master → run kubespray cluster.yml
##   5. make kubeconfig          → Pull kubeconfig from k8s-master-1
##   6. make tf-test-apply       → Install cert-manager via Helm (needs kubeconfig)
##   7. make post-install        → Apply Cilium RBAC + cert-manager manifests
##

.PHONY: help \
        template-k8s template-k8s-fresh template-generic template-docker template-all template-dry-run template-list \
        tf-test-init tf-test-plan tf-test-apply tf-test-destroy \
        tf-prod-init tf-prod-plan tf-prod-apply tf-prod-destroy \
        validate kubeconfig ssh-test ssh-keyscan sync-inventory \
        post-install cilium-post-install cert-manager-manifests \
        nginx-demo argocd bind-dns \
        k3s-runner-install k3s-runner-status k3s-kubeconfig \
        clean

SHELL := /bin/bash

# ── Paths ──────────────────────────────────────────────────────────────────────
SCRIPTS_DIR    := scripts
ANSIBLE_DIR    := ansible
K3S_RUNNER_IP  := 10.90.208.130

# ── Colors ─────────────────────────────────────────────────────────────────────
CYAN  := \033[36m
RESET := \033[0m
BOLD  := \033[1m

# ══════════════════════════════════════════════════════════════════════════════
# HELP
# ══════════════════════════════════════════════════════════════════════════════

help: ## Show this help message
	@printf "\n$(BOLD)Proxmox Infrastructure — Available Targets$(RESET)\n\n"
	@printf "$(BOLD)── Golden Image Builder ──────────────────────────────────────────$(RESET)\n"
	@grep -E '^template[a-zA-Z0-9_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  $(CYAN)%-28s$(RESET) %s\n", $$1, $$2}'
	@printf "\n$(BOLD)── Terraform ─────────────────────────────────────────────────────$(RESET)\n"
	@grep -E '^tf-[a-zA-Z0-9_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  $(CYAN)%-28s$(RESET) %s\n", $$1, $$2}'
	@printf "\n$(BOLD)── Kubernetes / Connectivity ─────────────────────────────────────$(RESET)\n"
	@grep -E '^(kubeconfig|ssh-test|ssh-keyscan|sync-inventory|validate)[a-zA-Z_-]*:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  $(CYAN)%-28s$(RESET) %s\n", $$1, $$2}'
	@printf "\n$(BOLD)── Infrastructure Services ───────────────────────────────────────$(RESET)\n"
	@grep -E '^(bind-dns|gitlab|nexus)[a-zA-Z_-]*:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  $(CYAN)%-28s$(RESET) %s\n", $$1, $$2}'
	@printf "\n$(BOLD)── Post-Install (run after kubespray + kubeconfig) ────────────────$(RESET)\n"
	@grep -E '^(post-install|cilium-post-install|cert-manager-manifests)[a-zA-Z_-]*:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  $(CYAN)%-28s$(RESET) %s\n", $$1, $$2}'
	@printf "\n$(BOLD)── Utilities ─────────────────────────────────────────────────────$(RESET)\n"
	@grep -E '^clean[a-zA-Z_-]*:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  $(CYAN)%-28s$(RESET) %s\n", $$1, $$2}'
	@printf "\n"

# ══════════════════════════════════════════════════════════════════════════════
# GOLDEN IMAGE BUILDER
# Bakes Ubuntu 24.04 templates on Proxmox with pre-installed packages,
# kernel modules, Zabbix agent, and MOTD. Templates are stored as VMs on
# Proxmox and cloned by Terraform when provisioning new VMs.
#
# Requires: pip3 install pyyaml   |   scripts/template.env configured
# ══════════════════════════════════════════════════════════════════════════════

template-k8s: ## Build Kubernetes golden image → VM 9000 (ubuntu-2404-k8s)
	@cd $(SCRIPTS_DIR) && python3 build_golden_image.py --profile kubernetes

template-k8s-fresh: ## Rebuild K8s image with forced cloud image re-download
	@cd $(SCRIPTS_DIR) && python3 build_golden_image.py --profile kubernetes --force-download

template-generic: ## Build Generic server golden image → VM 9001 (ubuntu-2404-generic)
	@cd $(SCRIPTS_DIR) && python3 build_golden_image.py --profile generic

template-docker: ## Build Docker CE golden image → VM 9002 (ubuntu-2404-docker)
	@cd $(SCRIPTS_DIR) && python3 build_golden_image.py --profile docker

template-all: ## Build all golden images (kubernetes + generic + docker)
	@cd $(SCRIPTS_DIR) && python3 build_golden_image.py --profile kubernetes
	@cd $(SCRIPTS_DIR) && python3 build_golden_image.py --profile generic
	@cd $(SCRIPTS_DIR) && python3 build_golden_image.py --profile docker

template-dry-run: ## Preview template build steps without making any changes
	@cd $(SCRIPTS_DIR) && python3 build_golden_image.py --profile kubernetes --dry-run
	@cd $(SCRIPTS_DIR) && python3 build_golden_image.py --profile generic --dry-run
	@cd $(SCRIPTS_DIR) && python3 build_golden_image.py --profile docker --dry-run

template-list: ## List available build profiles
	@cd $(SCRIPTS_DIR) && python3 build_golden_image.py --list-profiles

# ══════════════════════════════════════════════════════════════════════════════
# TERRAFORM — VM PROVISIONING
# Creates VMs by cloning golden image templates. Also auto-setups
# ansible-master via provisioners.tf (SSH key, Kubespray, inventory).
#
# Requires: terraform/envs/test/terraform.tfvars configured
# ══════════════════════════════════════════════════════════════════════════════

tf-test-init: ## Init Terraform for test environment (run once or after provider changes)
	@cd terraform/envs/test && terraform init -upgrade

tf-test-plan: ## Plan test environment — preview what will change
	@cd terraform/envs/test && terraform plan

tf-test-apply: ## Apply test environment — create/update VMs + setup ansible-master
	@cd terraform/envs/test && terraform apply

tf-test-destroy: ## Destroy all test environment VMs
	@cd terraform/envs/test && terraform destroy

tf-prod-init: ## Init Terraform for prod environment
	@cd terraform/envs/prod && terraform init -upgrade

tf-prod-plan: ## Plan prod environment
	@cd terraform/envs/prod && terraform plan

tf-prod-apply: ## Apply prod environment
	@cd terraform/envs/prod && terraform apply

tf-prod-destroy: ## Destroy all prod environment VMs
	@cd terraform/envs/prod && terraform destroy

validate: ## Validate Terraform configuration for test and prod environments
	@echo "Validating test..."
	@cd terraform/envs/test && terraform validate
	@echo "Validating prod..."
	@cd terraform/envs/prod && terraform validate
	@echo "Validation passed."

# ══════════════════════════════════════════════════════════════════════════════
# KUBERNETES / CONNECTIVITY
# ══════════════════════════════════════════════════════════════════════════════

kubeconfig: ## Fetch kubeconfig from k8s-master-1 and save to ~/.kube/config
	@# admin.conf is root-owned on master — copy to ubuntu home first, then scp
	@MASTER_IP=$$(cd terraform/envs/test && terraform output -json vm_ips 2>/dev/null | jq -r '."k8s-master-1"' 2>/dev/null || echo "10.90.208.40") && \
		echo "Fetching kubeconfig from $$MASTER_IP..." && \
		ssh -o StrictHostKeyChecking=no ubuntu@$$MASTER_IP \
			"sudo cp /etc/kubernetes/admin.conf ~/admin.conf && sudo chown ubuntu:ubuntu ~/admin.conf" && \
		mkdir -p ~/.kube && \
		scp -o StrictHostKeyChecking=no ubuntu@$$MASTER_IP:~/admin.conf ~/.kube/config && \
		sed -i '' "s|https://127.0.0.1:6443|https://$$MASTER_IP:6443|g" ~/.kube/config && \
		echo "Kubeconfig saved to ~/.kube/config" && \
		kubectl get nodes

ssh-test: ## Test SSH connectivity to all VMs (ansible ping)
	@ansible all -i $(ANSIBLE_DIR)/dynamic_inventory.json \
		-m ansible.builtin.ping --one-line

ssh-keyscan: ## Scan SSH host keys for all VMs → add to local ~/.ssh/known_hosts
	@ansible-playbook -i $(ANSIBLE_DIR)/dynamic_inventory.json \
		$(ANSIBLE_DIR)/playbooks/ssh-keyscan.yml

sync-inventory: ## Sync kubespray/inventory.ini → ansible-master (run after adding nodes)
	@ANSIBLE_MASTER_IP=$$(cd terraform/envs/test && terraform output -json vm_ips 2>/dev/null | jq -r '."ansible-master-1"' 2>/dev/null || echo "10.90.208.30") && \
		echo "Syncing inventory to ansible-master ($$ANSIBLE_MASTER_IP)..." && \
		scp -o StrictHostKeyChecking=no kubespray/inventory.ini \
			ubuntu@$$ANSIBLE_MASTER_IP:~/kubespray/inventory/mycluster/inventory.ini && \
		echo "Done. Run scale.yml on ansible-master to apply changes."

argocd: ## Install ArgoCD + expose at argocd.dev.example_company_name.com via Cilium Gateway
	@echo "Creating argocd namespace..."
	@kubectl apply -f manifests/apps/argocd.yaml
	@echo "Installing ArgoCD v2.13.6..."
	@kubectl apply -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/v2.13.6/manifests/install.yaml
	@echo "Waiting for argocd-server..."
	@kubectl rollout status deployment/argocd-server -n argocd --timeout=3m
	@echo "Restarting argocd-server to pick up insecure mode..."
	@kubectl rollout restart deployment/argocd-server -n argocd
	@kubectl rollout status deployment/argocd-server -n argocd --timeout=2m
	@echo ""
	@echo "✓ ArgoCD ready: https://argocd.dev.example_company_name.com"
	@echo "  Username: admin"
	@printf "  Password: "; kubectl -n argocd get secret argocd-initial-admin-secret \
		-o jsonpath='{.data.password}' 2>/dev/null | base64 -d && echo "" || echo "(secret not found yet)"

nginx-demo: ## Deploy nginx demo app + Gateway + HTTPRoute for demo-app.dev.example_company_name.com
	@kubectl apply -f manifests/apps/nginx-demo.yaml
	@echo "Waiting for nginx-demo pods..."
	@kubectl rollout status deployment/nginx-demo --timeout=60s
	@echo ""
	@echo "Gateway IP (add to /etc/hosts):"
	@kubectl get gateway cilium-gateway -o jsonpath='{.status.addresses[0].value}' 2>/dev/null && echo "" || echo "  (pending — check: kubectl get gateway cilium-gateway)"
	@echo "  → sudo sh -c 'echo \"<IP>  demo-app.dev.example_company_name.com\" >> /etc/hosts'"

bind-dns: ## Install and configure BIND DNS servers (primary + secondary) with dev.example_company_name.com zone
	@ansible-playbook -i $(ANSIBLE_DIR)/dynamic_inventory.json \
		$(ANSIBLE_DIR)/playbooks/bind-dns.yml

gitlab: ## Install GitLab CE with SSL (*.dev.example_company_name.com cert from k8s secret)
	@ansible-playbook -i $(ANSIBLE_DIR)/inventory/hosts.yml \
		$(ANSIBLE_DIR)/playbooks/gitlab.yml

nexus: ## Install Nexus Repository Manager with nginx SSL reverse proxy
	@ansible-playbook -i $(ANSIBLE_DIR)/inventory/hosts.yml \
		$(ANSIBLE_DIR)/playbooks/nexus.yml

post-install: cilium-post-install cert-manager-manifests ## Run all post-install steps (cilium RBAC + cert-manager)

cilium-post-install: ## Apply Cilium Gateway API RBAC + LB-IPAM + restart operator (required after every fresh cluster.yml)
	@echo "Applying CiliumEnvoyConfig CRD (missing from Kubespray install)..."
	@kubectl apply -f "https://raw.githubusercontent.com/cilium/cilium/v1.18.6/pkg/k8s/apis/cilium.io/client/crds/v2/ciliumenvoyconfigs.yaml"
	@echo "Applying Cilium Gateway API RBAC..."
	@kubectl apply -f manifests/cilium/gateway-api-rbac.yaml
	@echo "Applying Cilium LB-IPAM pool + L2 announcement policy..."
	@kubectl apply -f manifests/cilium/lb-ipam.yaml
	@echo "Restarting cilium-operator to pick up changes..."
	@kubectl -n kube-system rollout restart deployment/cilium-operator
	@kubectl -n kube-system rollout status deployment/cilium-operator --timeout=3m
	@echo "Waiting for GatewayClass to be Accepted..."
	@kubectl wait gatewayclass/cilium --for=condition=Accepted --timeout=60s
	@echo "GatewayClass cilium is Accepted."

cert-manager-manifests: ## Apply CA issuer + dev.example_company_name.com cert (run after terraform apply installs cert-manager)
	@kubectl apply -f manifests/cert-manager/cluster-issuer.yaml
	@echo "Waiting for internal CA certificate to be ready..."
	@kubectl wait certificate/internal-ca -n cert-manager --for=condition=Ready --timeout=60s
	@kubectl apply -f manifests/cert-manager/dev-example_company_name-cert.yaml
	@echo "Waiting for leaf certificate to be ready..."
	@kubectl wait certificate/dev-example_company_name-com -n default --for=condition=Ready --timeout=60s
	@echo ""
	@echo "To trust the CA on your Mac (removes browser warning):"
	@echo "  ./scripts/trust-dev-cert-macos.sh"

# ══════════════════════════════════════════════════════════════════════════════
# K3S — GITLAB RUNNER
# Single-node K3s on bly-gitlab-runner-1 (10.90.208.130).
# Infra (K3s + Traefik + cert-manager) is provisioned by terraform apply.
# Use targets below for GitLab runner install and day-2 operations.
#
# Workflow:
#   1. make tf-test-apply              → provisions K3s cluster automatically
#   2. (optional) scripts/copy-dev-ca-to-k3s.sh  → sync dev CA (no new Mac trust needed)
#   3. make k3s-runner-install         → install GitLab runner (fill values file first)
# ══════════════════════════════════════════════════════════════════════════════

k3s-runner-install: ## Install GitLab runner on K3s (copy manifests/k3s/gitlab-runner-values.yaml.example → .yaml first)
	@[ -f manifests/k3s/gitlab-runner-values.yaml ] || \
		(echo "ERROR: Create manifests/k3s/gitlab-runner-values.yaml from .example and set gitlabUrl + runnerToken" && exit 1)
	@echo "Uploading runner values to $(K3S_RUNNER_IP)..."
	@scp -o StrictHostKeyChecking=no manifests/k3s/gitlab-runner-values.yaml \
		ubuntu@$(K3S_RUNNER_IP):/tmp/gitlab-runner-values.yaml
	@ssh -o StrictHostKeyChecking=no ubuntu@$(K3S_RUNNER_IP) \
		"helm repo add gitlab https://charts.gitlab.io 2>/dev/null || true"
	@ssh -o StrictHostKeyChecking=no ubuntu@$(K3S_RUNNER_IP) "helm repo update"
	@ssh -o StrictHostKeyChecking=no ubuntu@$(K3S_RUNNER_IP) \
		"kubectl create namespace gitlab-runner --dry-run=client -o yaml | kubectl apply -f -"
	@ssh -o StrictHostKeyChecking=no ubuntu@$(K3S_RUNNER_IP) \
		"helm upgrade --install gitlab-runner gitlab/gitlab-runner \
		  --namespace gitlab-runner --values /tmp/gitlab-runner-values.yaml \
		  --wait --timeout=120s"
	@ssh -o StrictHostKeyChecking=no ubuntu@$(K3S_RUNNER_IP) "kubectl get pods -n gitlab-runner"

k3s-runner-status: ## Show K3s node + runner pods + Traefik TLS cert status
	@ssh -o StrictHostKeyChecking=no ubuntu@$(K3S_RUNNER_IP) \
		"echo '=== K3s node ===' && kubectl get nodes -o wide"
	@ssh -o StrictHostKeyChecking=no ubuntu@$(K3S_RUNNER_IP) \
		"echo '=== GitLab runner pods ===' && kubectl get pods -n gitlab-runner 2>/dev/null || echo '(not installed yet)'"
	@ssh -o StrictHostKeyChecking=no ubuntu@$(K3S_RUNNER_IP) \
		"echo '=== Traefik certificate ===' && kubectl get certificate -n kube-system 2>/dev/null | grep -E 'NAME|traefik' || echo '(pending)'"
	@ssh -o StrictHostKeyChecking=no ubuntu@$(K3S_RUNNER_IP) \
		"echo '=== Traefik LoadBalancer IP ===' && kubectl get svc traefik -n kube-system -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null && echo ''"

k3s-kubeconfig: ## Fetch K3s kubeconfig → ~/.kube/k3s-runner.yaml
	@echo "Fetching K3s kubeconfig from $(K3S_RUNNER_IP)..."
	@mkdir -p ~/.kube
	@ssh -o StrictHostKeyChecking=no ubuntu@$(K3S_RUNNER_IP) \
		"sudo cat /etc/rancher/k3s/k3s.yaml" \
		| sed 's|https://127.0.0.1:6443|https://$(K3S_RUNNER_IP):6443|g' \
		> ~/.kube/k3s-runner.yaml
	@chmod 600 ~/.kube/k3s-runner.yaml
	@echo "Saved to ~/.kube/k3s-runner.yaml"
	@echo "Use: KUBECONFIG=~/.kube/k3s-runner.yaml kubectl get nodes"

# ══════════════════════════════════════════════════════════════════════════════
# UTILITIES
# ══════════════════════════════════════════════════════════════════════════════

clean: ## Remove generated temp files (plans, logs, cached inventory)
	@rm -f kubespray/inventory.ini
	@find . -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null || true
	@find . -name '*.pyc' -delete 2>/dev/null || true
	@echo "Cleaned."
