output "vm_names" {
  value = proxmox_vm_qemu.vm[*].name
}

output "vm_ips" {
  value = [
    for i in range(var.vm_count) :
    "${var.ip_base}${i + var.ip_offset}"
  ]
}

output "vm_ids" {
  value = proxmox_vm_qemu.vm[*].id
}
