terraform {
  required_version = ">= 1.5.0"

  required_providers {
    proxmox = {
      source  = "Telmate/proxmox"
      version = ">= 3.0.1rc1"
    }
  }

  # Uncomment to use remote state
  # backend "s3" {
  #   bucket   = "terraform-state"
  #   key      = "proxmox-k8s/terraform.tfstate"
  #   region   = "us-east-1"
  #   endpoint = "https://minio.example.com"
  # }
}

# ──────────────────────────────────────────────
# Provider
# ──────────────────────────────────────────────
provider "proxmox" {
  pm_api_url          = var.proxmox_api_url
  pm_api_token_id     = var.proxmox_api_token_id
  pm_api_token_secret = var.proxmox_api_token_secret
  pm_tls_insecure     = var.proxmox_insecure
  pm_parallel         = 4
  pm_timeout          = 600
  pm_log_enable       = true
  pm_log_file         = "terraform-plugin-proxmox.log"
  pm_debug            = false
  pm_log_levels = {
    _default    = "debug"
    _capturelog = ""
  }
}

# ──────────────────────────────────────────────
# Control Plane Nodes (3x)
# ──────────────────────────────────────────────
module "masters" {
  source = "./modules/proxmox-vm"

  vm_count      = var.master_count
  name_prefix   = "k8s-master"
  description   = "Kubernetes control plane node"
  proxmox_node  = var.proxmox_node
  template_name = var.template_name

  cores        = var.master_cores
  memory       = var.master_memory
  disk_size    = var.master_disk_size
  storage_pool = var.storage_pool
  bridge       = var.bridge
  vlan_tag     = var.vlan_tag

  ip_base    = var.ip_base
  ip_offset  = var.master_ip_offset
  gateway    = var.gateway
  nameserver = var.nameserver

  ci_user        = var.ci_user
  ssh_public_key = var.ssh_public_key

  tags = ["kubernetes", "control-plane"]
}

# ──────────────────────────────────────────────
# Worker Nodes (5x)
# ──────────────────────────────────────────────
module "workers" {
  source = "./modules/proxmox-vm"

  vm_count      = var.worker_count
  name_prefix   = "k8s-worker"
  description   = "Kubernetes worker node"
  proxmox_node  = var.proxmox_node
  template_name = var.template_name

  cores        = var.worker_cores
  memory       = var.worker_memory
  disk_size    = var.worker_disk_size
  storage_pool = var.storage_pool
  bridge       = var.bridge
  vlan_tag     = var.vlan_tag

  ip_base    = var.ip_base
  ip_offset  = var.worker_ip_offset
  gateway    = var.gateway
  nameserver = var.nameserver

  ci_user        = var.ci_user
  ssh_public_key = var.ssh_public_key

  tags = ["kubernetes", "worker"]
}
