#!/usr/bin/env bash
# ──────────────────────────────────────────────────────────────────────────────
# Import existing Proxmox VMs into Terraform state.
# Run this ONCE after `make tf-test-init` to bring existing VMs under management.
#
# VM IDs (from Proxmox UI):
#   108 = k8s-master-1
#   109 = apt-cacher-1
#   110 = k8s-worker-1
#   111 = ansible-master-1
#
# Usage: cd terraform/envs/test && bash import.sh
# ──────────────────────────────────────────────────────────────────────────────
set -e

NODE="pve01"

echo "Importing existing VMs into Terraform state..."

terraform import 'proxmox_virtual_environment_vm.vm["k8s-master-1"]'    "${NODE}/108"
terraform import 'proxmox_virtual_environment_vm.vm["apt-cacher-1"]'    "${NODE}/109"
terraform import 'proxmox_virtual_environment_vm.vm["k8s-worker-1"]'    "${NODE}/110"
terraform import 'proxmox_virtual_environment_vm.vm["ansible-master-1"]' "${NODE}/111"

echo ""
echo "Import complete. Run 'terraform plan' to verify — expect only minor diffs."
