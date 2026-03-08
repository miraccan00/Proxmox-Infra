# ──────────────────────────────────────────────
# Proxmox Connection
# ──────────────────────────────────────────────
variable "proxmox_api_url" {
  type        = string
  description = "Proxmox API URL"
}

variable "proxmox_api_token_id" {
  type        = string
  description = "Proxmox API token ID"
}

variable "proxmox_api_token_secret" {
  type      = string
  sensitive = true
}

variable "proxmox_insecure" {
  type    = bool
  default = true
}

variable "proxmox_node" {
  type    = string
  default = "pve"
}

# ──────────────────────────────────────────────
# Template
# ──────────────────────────────────────────────
variable "template_name" {
  type    = string
  default = "ubuntu-2204-template"
}

# ──────────────────────────────────────────────
# Storage / Network
# ──────────────────────────────────────────────
variable "storage_pool" {
  type    = string
  default = "local-lvm"
}

variable "bridge" {
  type    = string
  default = "vmbr0"
}

variable "vlan_tag" {
  type    = number
  default = -1
}

# ──────────────────────────────────────────────
# Network / IP addressing
# ──────────────────────────────────────────────
variable "ip_base" {
  type        = string
  default     = "10.0.50."
  description = "First 3 octets of the IP range (with trailing dot)"
}

variable "gateway" {
  type    = string
  default = "10.0.50.1"
}

variable "nameserver" {
  type    = string
  default = "1.1.1.1 8.8.8.8"
}

# ──────────────────────────────────────────────
# Master Nodes
# ──────────────────────────────────────────────
variable "master_count" {
  type    = number
  default = 3
}

variable "master_cores" {
  type    = number
  default = 2
}

variable "master_memory" {
  type    = number
  default = 4096
}

variable "master_disk_size" {
  type    = number
  default = 30
}

variable "master_ip_offset" {
  type    = number
  default = 10
  description = "Masters get IPs: ip_base + (10, 11, 12)"
}

# ──────────────────────────────────────────────
# Worker Nodes
# ──────────────────────────────────────────────
variable "worker_count" {
  type    = number
  default = 5
}

variable "worker_cores" {
  type    = number
  default = 4
}

variable "worker_memory" {
  type    = number
  default = 8192
}

variable "worker_disk_size" {
  type    = number
  default = 50
}

variable "worker_ip_offset" {
  type    = number
  default = 20
  description = "Workers get IPs: ip_base + (20, 21, 22, 23, 24)"
}

# ──────────────────────────────────────────────
# Cloud-Init
# ──────────────────────────────────────────────
variable "ci_user" {
  type    = string
  default = "ubuntu"
}

variable "ssh_public_key" {
  type        = string
  description = "SSH public key content for cloud-init"
}
