terraform {
  required_providers {
    proxmox = {
      source  = "Telmate/proxmox"
      version = ">= 3.0.1rc1"
    }
  }
}

resource "proxmox_vm_qemu" "vm" {
  count       = var.vm_count
  name        = "${var.name_prefix}-${count.index + 1}"
  desc        = var.description
  target_node = var.proxmox_node
  clone       = var.template_name
  full_clone  = true
  agent       = 1

  cores   = var.cores
  sockets = 1
  cpu     = "host"
  memory  = var.memory

  onboot  = true
  startup = ""

  scsihw = "virtio-scsi-single"

  disks {
    scsi {
      scsi0 {
        disk {
          size    = var.disk_size
          storage = var.storage_pool
          format  = "raw"
        }
      }
    }
  }

  network {
    model  = "virtio"
    bridge = var.bridge
    tag    = var.vlan_tag
  }

  # Cloud-init configuration
  os_type    = "cloud-init"
  ipconfig0  = "ip=${var.ip_base}${count.index + var.ip_offset}/24,gw=${var.gateway}"
  nameserver = var.nameserver
  ciuser     = var.ci_user
  sshkeys    = var.ssh_public_key

  lifecycle {
    ignore_changes = [
      network,
    ]
  }

  tags = join(";", var.tags)
}
