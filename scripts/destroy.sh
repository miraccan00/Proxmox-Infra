#!/usr/bin/env bash
set -euo pipefail

# ──────────────────────────────────────────────
# Tear down all infrastructure
# ──────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

echo "═══════════════════════════════════════════"
echo "  WARNING: Destroying all Kubernetes VMs"
echo "═══════════════════════════════════════════"
echo ""

read -rp "Are you sure you want to destroy all VMs? (yes/no): " confirm
if [ "$confirm" != "yes" ]; then
    echo "Aborted."
    exit 0
fi

cd "$PROJECT_ROOT/terraform"
terraform destroy -auto-approve

echo ""
echo "All VMs destroyed."
