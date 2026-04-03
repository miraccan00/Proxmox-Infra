# ── Ansible Master Setup ──────────────────────────────────────────────────────
# Runs once after VMs are created. Sets up ansible-master with:
#   - SSH private key (for node access)
#   - Kubespray clone + Python venv
#   - Group vars and inventory from this repo
#
# Re-triggers when: ansible-master IP changes or group_vars files change.
# ─────────────────────────────────────────────────────────────────────────────

locals {
  ansible_master_ip = local.vms["ansible-master-1"].ip

  # Track group_vars content so provisioner re-runs when they change
  groupvars_hash = sha256(join("", [
    file("${path.root}/../../../kubespray/group_vars/all.yml"),
    file("${path.root}/../../../kubespray/group_vars/k8s_cluster.yml"),
  ]))
}

resource "null_resource" "ansible_master_setup" {
  depends_on = [proxmox_virtual_environment_vm.vm]

  triggers = {
    ansible_master_ip = local.ansible_master_ip
    groupvars_hash    = local.groupvars_hash
    inventory_hash    = sha256(local.kubespray_inventory)
  }

  connection {
    type        = "ssh"
    host        = local.ansible_master_ip
    user        = var.ci_user
    private_key = file(pathexpand(var.local_private_key_path))
    timeout     = "10m"
  }

  # ── Step 1: Wait for cloud-init, install base packages ─────────────────────
  provisioner "remote-exec" {
    inline = [
      "echo '[provisioner] Waiting for cloud-init...'",
      "sudo cloud-init status --wait || true",
      "sudo apt-get update -qq",
      "sudo apt-get install -y -qq git python3-pip python3-venv ansible",
    ]
  }

  # ── Step 2: Copy SSH private key ───────────────────────────────────────────
  provisioner "file" {
    source      = pathexpand(var.local_private_key_path)
    destination = "/home/${var.ci_user}/.ssh/id_ed25519"
  }

  provisioner "remote-exec" {
    inline = ["chmod 600 ~/.ssh/id_ed25519"]
  }

  # ── Step 3: Clone Kubespray + setup venv ───────────────────────────────────
  provisioner "remote-exec" {
    inline = [
      "echo '[provisioner] Setting up Kubespray...'",
      "[ -d ~/kubespray/.git ] || git clone --depth 1 --branch v2.30.0 https://github.com/kubernetes-sigs/kubespray.git ~/kubespray",
      "cd ~/kubespray && python3 -m venv .venv && .venv/bin/pip install -q -r requirements.txt",
    ]
  }

  # ── Step 4: Create inventory directory structure ───────────────────────────
  provisioner "remote-exec" {
    inline = [
      "mkdir -p ~/kubespray/inventory/mycluster/group_vars/all",
      "mkdir -p ~/kubespray/inventory/mycluster/group_vars/k8s_cluster",
      # Pre-create artifacts dir with ubuntu ownership to avoid permission denied
      "mkdir -p ~/kubespray/inventory/mycluster/artifacts",
    ]
  }

  # ── Step 5: Copy kubespray inventory ──────────────────────────────────────
  provisioner "file" {
    content     = local.kubespray_inventory
    destination = "/home/${var.ci_user}/kubespray/inventory/mycluster/inventory.ini"
  }

  # ── Step 5b: Scan SSH host keys for all k8s nodes on ansible-master ───────
  # Prevents "Are you sure you want to continue connecting?" prompts during Kubespray
  provisioner "remote-exec" {
    inline = [
      "echo '[provisioner] Scanning SSH host keys for k8s nodes...'",
      "grep 'ansible_host=' ~/kubespray/inventory/mycluster/inventory.ini | awk -F'ansible_host=' '{print $2}' | awk '{print $1}' | while read ip; do ssh-keyscan -T 5 \"$ip\" >> ~/.ssh/known_hosts 2>/dev/null; done",
      "sort -u -o ~/.ssh/known_hosts ~/.ssh/known_hosts",
    ]
  }

  # ── Step 6: Copy group_vars from repo ─────────────────────────────────────
  provisioner "file" {
    source      = "${path.root}/../../../kubespray/group_vars/all.yml"
    destination = "/home/${var.ci_user}/kubespray/inventory/mycluster/group_vars/all/all.yml"
  }

  provisioner "file" {
    source      = "${path.root}/../../../kubespray/group_vars/k8s_cluster.yml"
    destination = "/home/${var.ci_user}/kubespray/inventory/mycluster/group_vars/k8s_cluster/k8s-cluster.yml"
  }

  provisioner "remote-exec" {
    inline = [
      "echo '[provisioner] ansible-master setup complete.'",
      "echo 'Run Kubespray with:'",
      "echo '  ssh ubuntu@${local.ansible_master_ip}'",
      "echo '  cd ~/kubespray && source .venv/bin/activate'",
      "echo '  ansible-playbook -i inventory/mycluster/inventory.ini cluster.yml -b -v'",
    ]
  }
}
