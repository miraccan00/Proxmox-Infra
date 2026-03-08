#!/usr/bin/env bash
set -euo pipefail

# ──────────────────────────────────────────────
# Step 2: Provision VMs from template with Terraform
# ──────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
TERRAFORM_DIR="$PROJECT_ROOT/terraform"

echo "═══════════════════════════════════════════"
echo "  Provisioning Kubernetes VMs with Terraform"
echo "═══════════════════════════════════════════"

if ! command -v terraform &>/dev/null; then
    echo "ERROR: terraform is not installed"
    exit 1
fi

cd "$TERRAFORM_DIR"

# Initialize Terraform
echo "[1/4] Initializing Terraform..."
terraform init

# Plan
echo "[2/4] Planning infrastructure..."
terraform plan -out=tfplan

# Apply
echo "[3/4] Applying infrastructure..."
terraform apply tfplan
rm -f tfplan

# Generate Kubespray inventory
echo "[4/4] Generating Kubespray inventory..."
terraform output -raw kubespray_inventory > "$PROJECT_ROOT/kubespray/inventory.ini"

echo ""
echo "VMs provisioned successfully!"
echo ""
echo "Master IPs:"
terraform output -json master_ips | jq -r '.[]'
echo ""
echo "Worker IPs:"
terraform output -json worker_ips | jq -r '.[]'
echo ""
echo "Inventory written to: kubespray/inventory.ini"
echo "Proceed with: ./scripts/03-deploy-kubernetes.sh"
