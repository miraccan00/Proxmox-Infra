.PHONY: help template vms deploy all destroy clean validate

SHELL := /bin/bash

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "\033[36m%-20s\033[0m %s\n", $$1, $$2}'

# ──────────────────────────────────────────────
# Full pipeline
# ──────────────────────────────────────────────
all: template vms deploy ## Run full pipeline: template → VMs → Kubernetes

# ──────────────────────────────────────────────
# Individual stages
# ──────────────────────────────────────────────
template: ## Build Proxmox VM template with Packer
	@bash scripts/01-build-template.sh

vms: ## Provision VMs with Terraform
	@bash scripts/02-provision-vms.sh

deploy: ## Deploy Kubernetes with Kubespray
	@bash scripts/03-deploy-kubernetes.sh

# ──────────────────────────────────────────────
# Utilities
# ──────────────────────────────────────────────
validate: ## Validate all configurations
	@echo "Validating Packer..."
	@cd packer && packer validate -var-file=variables.pkrvars.hcl ubuntu-2204.pkr.hcl
	@echo "Validating Terraform..."
	@cd terraform && terraform validate
	@echo "All validations passed!"

inventory: ## Generate Kubespray inventory from Terraform
	@cd terraform && terraform output -raw kubespray_inventory > ../kubespray/inventory.ini
	@echo "Inventory written to kubespray/inventory.ini"

ssh-test: ## Test SSH connectivity to all nodes
	@ansible all -i kubespray/inventory.ini -m ping --one-line

kubeconfig: ## Fetch kubeconfig from first master
	@scp ubuntu@$$(cd terraform && terraform output -json master_ips | jq -r '.[0]'):/etc/kubernetes/admin.conf ~/.kube/config
	@echo "Kubeconfig saved to ~/.kube/config"

destroy: ## Destroy all VMs
	@bash scripts/destroy.sh

clean: ## Clean generated files
	@rm -f kubespray/inventory.ini
	@rm -f terraform/tfplan
	@rm -f terraform/terraform-plugin-proxmox.log
	@rm -rf .kubespray
	@echo "Cleaned generated files."
