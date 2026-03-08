#!/usr/bin/env bash
set -euo pipefail

# ──────────────────────────────────────────────
# Step 1: Build Proxmox VM template with Packer
# ──────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
PACKER_DIR="$PROJECT_ROOT/packer"

echo "═══════════════════════════════════════════"
echo "  Building Ubuntu 22.04 Proxmox Template"
echo "═══════════════════════════════════════════"

# Check for packer
if ! command -v packer &>/dev/null; then
    echo "ERROR: packer is not installed"
    exit 1
fi

cd "$PACKER_DIR"

# Initialize packer plugins
echo "[1/3] Initializing Packer plugins..."
packer init ubuntu-2204.pkr.hcl

# Validate configuration
echo "[2/3] Validating Packer configuration..."
packer validate -var-file=variables.pkrvars.hcl ubuntu-2204.pkr.hcl

# Build the template
echo "[3/3] Building template (this may take 10-15 minutes)..."
packer build -var-file=variables.pkrvars.hcl ubuntu-2204.pkr.hcl

echo ""
echo "Template build complete!"
echo "You can now proceed with: ./scripts/02-provision-vms.sh"
