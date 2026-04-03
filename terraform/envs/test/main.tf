terraform {
  required_version = ">= 1.5.0"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.98.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.2"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.17"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.36"
    }
  }
}

provider "proxmox" {
  endpoint  = var.proxmox_api_url
  api_token = "${var.proxmox_api_token_id}=${var.proxmox_api_token_secret}"
  insecure  = true
}

# ── Load all VM definitions from vms/*.yaml ──────────────────────────────────
locals {
  vms = {
    for f in fileset("${path.module}/vms", "*.yaml") :
    trimsuffix(f, ".yaml") => yamldecode(file("${path.module}/vms/${f}"))
  }

  # Build Ansible inventory groups from VM tags
  all_tags = distinct(flatten([
    for vm in values(local.vms) : lookup(vm, "tags", [])
  ]))

  inventory_groups = {
    for tag in local.all_tags : tag => [
      for vm in values(local.vms) : vm.name
      if contains(lookup(vm, "tags", []), tag)
    ]
  }

  # Static JSON inventory — hostvars inline under all.hosts (no _meta needed)
  dynamic_inventory = jsonencode(merge(
    {
      all = {
        hosts = {
          for vm in values(local.vms) : vm.name => {
            ansible_host = vm.ip
            ansible_user = var.ci_user
            ip           = vm.ip
          }
        }
        children = { for tag in local.all_tags : tag => {} }
      }
    },
    {
      for tag, hosts in local.inventory_groups : tag => {
        hosts = { for h in hosts : h => {} }
      }
    }
  ))

  # Kubespray-compatible INI inventory
  # Tags → kubespray groups: control-plane → kube_control_plane+etcd, worker → kube_node
  kubespray_masters = [
    for vm in values(local.vms) : vm
    if contains(lookup(vm, "tags", []), "control-plane")
  ]
  kubespray_workers = [
    for vm in values(local.vms) : vm
    if contains(lookup(vm, "tags", []), "worker")
  ]

  kubespray_inventory = join("\n", concat(
    ["[all]"],
    [for vm in concat(local.kubespray_masters, local.kubespray_workers) :
      "${vm.name} ansible_host=${vm.ip} ip=${vm.ip} ansible_user=${var.ci_user}"
    ],
    ["", "[kube_control_plane]"],
    [for vm in local.kubespray_masters : vm.name],
    ["", "[etcd]"],
    [for vm in local.kubespray_masters : vm.name],
    ["", "[kube_node]"],
    [for vm in local.kubespray_workers : vm.name],
    ["", "[calico_rr]", "", "[k8s_cluster:children]", "kube_control_plane", "kube_node", "calico_rr", ""]
  ))
}

# ── Create VMs ────────────────────────────────────────────────────────────────
resource "proxmox_virtual_environment_vm" "vm" {
  for_each = local.vms

  name        = each.value.name
  node_name   = lookup(each.value, "node", var.proxmox_node)
  description = lookup(each.value, "description", "")
  tags        = lookup(each.value, "tags", [])
  on_boot     = true
  boot_order  = ["scsi0"]

  clone {
    vm_id        = each.value.template_vm_id
    node_name    = var.proxmox_node  # templates live on pve01
    full         = true
    datastore_id = var.storage_pool
  }

  agent { enabled = false }

  cpu {
    cores = each.value.cores
    type  = "host"
  }

  memory {
    dedicated = each.value.memory
  }

  # OS disk (scsi0)
  disk {
    interface    = "scsi0"
    size         = each.value.disk_size
    datastore_id = var.storage_pool
    file_format  = lookup(each.value, "file_format", "raw")
  }

  # Optional extra data disk (scsi1) — defined per VM in YAML
  dynamic "disk" {
    for_each = lookup(each.value, "extra_disk_size", 0) > 0 ? [1] : []
    content {
      interface    = "scsi1"
      size         = each.value.extra_disk_size
      datastore_id = var.storage_pool
      file_format  = lookup(each.value, "file_format", "raw")
    }
  }

  network_device {
    bridge  = var.bridge
    model   = "virtio"
    vlan_id = var.vlan_tag
  }

  serial_device {}

  initialization {
    ip_config {
      ipv4 {
        address = "${each.value.ip}/24"
        gateway = var.gateway
      }
    }
    dns {
      servers = split(" ", var.nameserver)
    }
    user_account {
      username = var.ci_user
      keys     = [var.ssh_public_key]
    }
  }

  lifecycle {
    # clone     → one-time operation; imported VMs have no clone metadata in state
    # initialization → cloud-init applied at creation, not idempotent on re-apply
    # network_device → provider sometimes reports drift on mac address
    ignore_changes = [
      clone,
      initialization,
      network_device,
      disk,
    ]
  }
}

# ── Write dynamic inventory (Ansible JSON) ───────────────────────────────────
resource "local_file" "dynamic_inventory" {
  content  = local.dynamic_inventory
  filename = "${path.module}/../../../ansible/dynamic_inventory.json"
}

# ── Write kubespray inventory (INI) ──────────────────────────────────────────
resource "local_file" "kubespray_inventory" {
  content  = local.kubespray_inventory
  filename = "${path.module}/../../../kubespray/inventory.ini"
}
