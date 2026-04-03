# ── Proxmox connection ───────────────────────────────────────────────────────
variable "proxmox_api_url" {
  type = string
}

variable "proxmox_api_token_id" {
  type = string
}

variable "proxmox_api_token_secret" {
  type      = string
  sensitive = true
}

variable "proxmox_node" {
  type    = string
  default = "pve01"
}

# ── Network ──────────────────────────────────────────────────────────────────
variable "bridge" {
  type    = string
  default = "vmbr0"
}

variable "vlan_tag" {
  type        = number
  description = "VLAN tag for all VMs in this environment"
}

variable "gateway" {
  type = string
}

variable "nameserver" {
  type    = string
  default = "10.90.192.16"
}

# ── Storage ──────────────────────────────────────────────────────────────────
variable "storage_pool" {
  type    = string
  default = "DS1-3PAR"
}

# ── Cloud-init ───────────────────────────────────────────────────────────────
variable "ci_user" {
  type    = string
  default = "ubuntu"
}

variable "ssh_public_key" {
  type = string
}

variable "local_private_key_path" {
  type        = string
  default     = "~/.ssh/id_ed25519"
  description = "Path to SSH private key on local machine — copied to ansible-master during provisioning"
}
