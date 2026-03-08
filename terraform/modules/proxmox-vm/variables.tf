variable "vm_count" {
  type        = number
  description = "Number of VMs to create"
}

variable "name_prefix" {
  type        = string
  description = "Prefix for VM names (e.g. k8s-master, k8s-worker)"
}

variable "description" {
  type    = string
  default = "Kubernetes node"
}

variable "proxmox_node" {
  type        = string
  description = "Proxmox node to deploy on"
}

variable "template_name" {
  type        = string
  description = "Name of the Proxmox VM template to clone"
}

variable "cores" {
  type    = number
  default = 2
}

variable "memory" {
  type    = number
  default = 4096
}

variable "disk_size" {
  type    = number
  default = 30
  description = "Disk size in GB"
}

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
  description = "VLAN tag (-1 = no tag)"
}

variable "ip_base" {
  type        = string
  description = "IP address base (e.g. '10.0.50.' — last octet appended per VM)"
}

variable "ip_offset" {
  type        = number
  default     = 1
  description = "Starting offset for the last IP octet"
}

variable "gateway" {
  type = string
}

variable "nameserver" {
  type    = string
  default = "1.1.1.1 8.8.8.8"
}

variable "ci_user" {
  type    = string
  default = "ubuntu"
}

variable "ssh_public_key" {
  type        = string
  description = "SSH public key for cloud-init"
}

variable "tags" {
  type    = list(string)
  default = ["kubernetes"]
}
