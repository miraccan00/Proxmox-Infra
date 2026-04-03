# ── GitLab Runner — K3s Single-Node Cluster ───────────────────────────────────
# Provisions K3s on bly-gitlab-runner-1 with:
#   - Traefik dashboard: https://10.90.208.130/dashboard/
#   - cert-manager with internal-ca (same bootstrap pattern as main cluster)
#   - Helm installed (ready for GitLab runner)
#
# After apply:
#   1. (Optional) scripts/copy-dev-ca-to-k3s.sh  — sync dev CA so macOS already trusts it
#      Skip this to get a fresh CA (run trust-dev-cert-macos.sh against K3s instead)
#   2. make k3s-runner-install                    — install GitLab runner Helm chart
# ─────────────────────────────────────────────────────────────────────────────

locals {
  runner_vm = lookup(local.vms, "gitlab-runner-1", null)
}

resource "null_resource" "gitlab_runner_k3s" {
  count = local.runner_vm != null ? 1 : 0

  depends_on = [proxmox_virtual_environment_vm.vm]

  triggers = {
    runner_ip          = local.runner_vm.ip
    traefik_cfg_hash   = sha256(file("${path.root}/../../../manifests/k3s/traefik-helmchartconfig.yaml"))
    cert_issuers_hash  = sha256(file("${path.root}/../../../manifests/k3s/cert-manager-issuers.yaml"))
    traefik_cert_hash  = sha256(file("${path.root}/../../../manifests/k3s/traefik-dashboard-certificate.yaml"))
    traefik_route_hash = sha256(file("${path.root}/../../../manifests/k3s/traefik-dashboard-ingressroute.yaml"))
  }

  connection {
    type        = "ssh"
    host        = self.triggers.runner_ip
    user        = var.ci_user
    private_key = file(pathexpand(var.local_private_key_path))
    timeout     = "25m"
  }

  # ── Step 1: Wait for cloud-init, install K3s ─────────────────────────────
  provisioner "remote-exec" {
    inline = [
      "echo '[k3s] Waiting for cloud-init...'",
      "sudo cloud-init status --wait || true",
      "echo '[k3s] Installing K3s...'",
      "curl -sfL https://get.k3s.io | sh -s - --write-kubeconfig-mode=644",
      "echo '[k3s] Waiting for node to be Ready...'",
      "until kubectl get nodes 2>/dev/null | grep -q ' Ready'; do sleep 5; done",
      "kubectl get nodes",
    ]
  }

  # ── Step 2: Install Helm ──────────────────────────────────────────────────
  provisioner "remote-exec" {
    inline = [
      "echo '[k3s] Installing Helm...'",
      "curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash",
    ]
  }

  # ── Step 3: Configure Traefik dashboard via HelmChartConfig ──────────────
  provisioner "file" {
    content     = file("${path.root}/../../../manifests/k3s/traefik-helmchartconfig.yaml")
    destination = "/tmp/traefik-helmchartconfig.yaml"
  }

  provisioner "remote-exec" {
    inline = [
      "echo '[k3s] Configuring Traefik dashboard...'",
      "sudo cp /tmp/traefik-helmchartconfig.yaml /var/lib/rancher/k3s/server/manifests/traefik-config.yaml",
      "echo '[k3s] Waiting for Traefik deployment...'",
      "until kubectl get deployment traefik -n kube-system 2>/dev/null | grep -q traefik; do sleep 5; done",
      "kubectl rollout status deployment/traefik -n kube-system --timeout=180s",
    ]
  }

  # ── Step 4: Install cert-manager ─────────────────────────────────────────
  provisioner "remote-exec" {
    inline = [
      "echo '[k3s] Installing cert-manager v1.16.3...'",
      "kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.16.3/cert-manager.crds.yaml",
      "kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.16.3/cert-manager.yaml",
      "kubectl rollout status deployment/cert-manager -n cert-manager --timeout=180s",
      "kubectl rollout status deployment/cert-manager-webhook -n cert-manager --timeout=180s",
      "echo '[k3s] Waiting 15s for webhook to become ready...'",
      "sleep 15",
    ]
  }

  # ── Step 5: Apply ClusterIssuers + bootstrap internal CA ─────────────────
  provisioner "file" {
    content     = file("${path.root}/../../../manifests/k3s/cert-manager-issuers.yaml")
    destination = "/tmp/cert-manager-issuers.yaml"
  }

  provisioner "remote-exec" {
    inline = [
      "echo '[k3s] Applying ClusterIssuers...'",
      "kubectl apply -f /tmp/cert-manager-issuers.yaml",
      "kubectl wait certificate/internal-ca -n cert-manager --for=condition=Ready --timeout=60s",
    ]
  }

  # ── Step 6: Issue Traefik TLS certificate ────────────────────────────────
  provisioner "file" {
    content     = file("${path.root}/../../../manifests/k3s/traefik-dashboard-certificate.yaml")
    destination = "/tmp/traefik-dashboard-certificate.yaml"
  }

  provisioner "remote-exec" {
    inline = [
      "echo '[k3s] Issuing Traefik dashboard TLS certificate...'",
      "kubectl apply -f /tmp/traefik-dashboard-certificate.yaml",
      "kubectl wait certificate/traefik-dashboard -n kube-system --for=condition=Ready --timeout=60s",
    ]
  }

  # ── Step 7: Apply Traefik dashboard IngressRoute ─────────────────────────
  provisioner "file" {
    content     = file("${path.root}/../../../manifests/k3s/traefik-dashboard-ingressroute.yaml")
    destination = "/tmp/traefik-dashboard-ingressroute.yaml"
  }

  provisioner "remote-exec" {
    inline = [
      "echo '[k3s] Creating Traefik dashboard IngressRoute...'",
      "kubectl apply -f /tmp/traefik-dashboard-ingressroute.yaml",
      "echo ''",
      "echo '[k3s] ✓ Setup complete!'",
      "echo '  Traefik dashboard : https://${self.triggers.runner_ip}/dashboard/'",
      "echo ''",
      "echo '  Next steps:'",
      "echo '  1. (Optional) scripts/copy-dev-ca-to-k3s.sh  — use same CA as main cluster'",
      "echo '     Otherwise: ./scripts/trust-dev-cert-macos.sh (point kubectl to K3s first)'",
      "echo '  2. make k3s-runner-install                    — install GitLab runner'",
    ]
  }
}
