# ── Third-party Tools — Helm Releases ────────────────────────────────────────
# Installed after Kubespray completes cluster setup.
# Prerequisite: make kubeconfig must have run successfully.
#
# To apply only helm changes (skip VM provisioning):
#   terraform apply -target=helm_release.cert_manager
# ─────────────────────────────────────────────────────────────────────────────

provider "helm" {
  kubernetes {
    config_path = pathexpand("~/.kube/config")
  }
}

provider "kubernetes" {
  config_path = pathexpand("~/.kube/config")
}

# ── cert-manager ─────────────────────────────────────────────────────────────
# Manages TLS certificates. Used by Cilium Gateway API for HTTPS termination.
# CRDs are installed as part of the chart (crds.enabled=true).

resource "helm_release" "cert_manager" {
  name             = "cert-manager"
  repository       = "https://charts.jetstack.io"
  chart            = "cert-manager"
  version          = "v1.17.0"
  namespace        = "cert-manager"
  create_namespace = true

  values = [
    yamlencode({
      crds = { enabled = true }
    })
  ]

  wait    = true
  timeout = 300
}

# ── ClusterIssuer + Certificate ──────────────────────────────────────────────
# These are managed as YAML manifests (not Terraform resources) because
# kubernetes_manifest validates CRDs at plan time — cert-manager CRDs don't
# exist until after helm_release.cert_manager is applied.
#
# Apply after: terraform apply && kubectl apply -f manifests/cert-manager/
# ─────────────────────────────────────────────────────────────────────────────
