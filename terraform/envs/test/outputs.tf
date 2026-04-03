output "vm_ips" {
  description = "All VM names and IPs"
  value = {
    for key, vm in local.vms : vm.name => vm.ip
  }
}

output "dynamic_inventory" {
  description = "Ansible-compatible JSON inventory grouped by VM tags"
  value       = local.dynamic_inventory
}

output "inventory_groups" {
  description = "Which VMs belong to which tag group"
  value       = local.inventory_groups
}
