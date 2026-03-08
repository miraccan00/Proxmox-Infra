#!/usr/bin/env bash
set -euo pipefail

# ──────────────────────────────────────────────
# Step 3: Deploy Kubernetes using Kubespray
# ──────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
KUBESPRAY_DIR="$PROJECT_ROOT/kubespray"
KUBESPRAY_REPO="$PROJECT_ROOT/.kubespray"

KUBESPRAY_VERSION="${KUBESPRAY_VERSION:-v2.25.0}"

echo "═══════════════════════════════════════════"
echo "  Deploying Kubernetes with Kubespray"
echo "═══════════════════════════════════════════"

# Check prerequisites
for cmd in ansible-playbook python3 pip3; do
    if ! command -v "$cmd" &>/dev/null; then
        echo "ERROR: $cmd is not installed"
        exit 1
    fi
done

# Clone or update Kubespray
if [ ! -d "$KUBESPRAY_REPO" ]; then
    echo "[1/5] Cloning Kubespray ${KUBESPRAY_VERSION}..."
    git clone --branch "$KUBESPRAY_VERSION" --depth 1 \
        https://github.com/kubernetes-sigs/kubespray.git "$KUBESPRAY_REPO"
else
    echo "[1/5] Kubespray already cloned at $KUBESPRAY_REPO"
fi

# Create virtual environment and install dependencies
echo "[2/5] Setting up Python virtual environment..."
if [ ! -d "$KUBESPRAY_DIR/venv" ]; then
    python3 -m venv "$KUBESPRAY_DIR/venv"
fi
source "$KUBESPRAY_DIR/venv/bin/activate"
pip install -q -r "$KUBESPRAY_REPO/requirements.txt"

# Verify inventory exists
if [ ! -f "$KUBESPRAY_DIR/inventory.ini" ]; then
    echo "ERROR: inventory.ini not found. Run 02-provision-vms.sh first."
    exit 1
fi

# Test SSH connectivity
echo "[3/5] Testing SSH connectivity to all nodes..."
ansible all -i "$KUBESPRAY_DIR/inventory.ini" -m ping --one-line || {
    echo "ERROR: Cannot reach all nodes via SSH."
    echo "Ensure cloud-init has finished and SSH keys are deployed."
    exit 1
}

# Copy group_vars into kubespray
echo "[4/5] Preparing Kubespray configuration..."
mkdir -p "$KUBESPRAY_REPO/inventory/k8s-lab/group_vars"
cp "$KUBESPRAY_DIR/inventory.ini" "$KUBESPRAY_REPO/inventory/k8s-lab/inventory.ini"
cp "$KUBESPRAY_DIR/group_vars/all.yml" "$KUBESPRAY_REPO/inventory/k8s-lab/group_vars/all.yml"
cp "$KUBESPRAY_DIR/group_vars/k8s_cluster.yml" "$KUBESPRAY_REPO/inventory/k8s-lab/group_vars/k8s_cluster.yml"

# Run Kubespray
echo "[5/5] Running Kubespray cluster deployment..."
echo "      This will take 15-30 minutes..."
echo ""

ansible-playbook -i "$KUBESPRAY_REPO/inventory/k8s-lab/inventory.ini" \
    "$KUBESPRAY_REPO/cluster.yml" \
    --become \
    --become-user=root \
    -e "@$KUBESPRAY_DIR/group_vars/all.yml" \
    -e "@$KUBESPRAY_DIR/group_vars/k8s_cluster.yml" \
    | tee "$PROJECT_ROOT/kubespray-deploy.log"

deactivate

echo ""
echo "═══════════════════════════════════════════"
echo "  Kubernetes cluster deployed!"
echo "═══════════════════════════════════════════"
echo ""
echo "Fetch kubeconfig from the first master:"
echo "  scp ubuntu@10.0.50.10:/etc/kubernetes/admin.conf ~/.kube/config"
echo ""
echo "Then verify:"
echo "  kubectl get nodes"
echo "  kubectl get pods -A"
