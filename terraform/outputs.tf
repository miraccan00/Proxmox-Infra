# ──────────────────────────────────────────────
# Master Outputs
# ──────────────────────────────────────────────
output "master_names" {
  value = module.masters.vm_names
}

output "master_ips" {
  value = module.masters.vm_ips
}

# ──────────────────────────────────────────────
# Worker Outputs
# ──────────────────────────────────────────────
output "worker_names" {
  value = module.workers.vm_names
}

output "worker_ips" {
  value = module.workers.vm_ips
}

# ──────────────────────────────────────────────
# Combined for Kubespray
# ──────────────────────────────────────────────
output "all_node_ips" {
  value = concat(module.masters.vm_ips, module.workers.vm_ips)
}

output "kubespray_inventory" {
  value = templatefile("${path.module}/files/inventory.tftpl", {
    master_names = module.masters.vm_names
    master_ips   = module.masters.vm_ips
    worker_names = module.workers.vm_names
    worker_ips   = module.workers.vm_ips
    ci_user      = var.ci_user
  })
  description = "Generated Kubespray inventory (INI format)"
}
