# Proxmox Infrastructure

Automated Kubernetes infrastructure on Proxmox VE.

**Flow:** Golden image templates → Terraform VM provisioning → Kubespray cluster deployment

---

## Architecture

```
Local Machine
  ├── scripts/build_golden_image.py   →  Proxmox API  →  VM Templates (9000, 9001)
  ├── terraform/envs/test/            →  Proxmox API  →  VMs (cloned from templates)
  │   └── provisioners.tf             →  ansible-master auto-setup (SSH, Kubespray, inventory)
  └── Makefile                        →  shortcuts

Proxmox VE — 10.90.208.101  —  VLAN 801  —  10.90.208.0/24
  ├── VM 9000  ubuntu-2404-k8s        (template — Kubernetes nodes)
  ├── VM 9001  ubuntu-2404-generic    (template — General purpose)
  ├── ansible-master-1  10.90.208.30  (Kubespray control node)
  ├── k8s-master-1      10.90.208.40  (K8s control-plane)
  └── k8s-worker-1      10.90.208.70  (K8s worker)

ansible-master  →  SSH  →  k8s nodes
  └── Kubespray v2.30.0  →  Kubernetes 1.34.3 + Cilium CNI
```

---

## Prerequisites

| Tool | Version | Install |
|------|---------|---------|
| Python 3 | 3.8+ | system |
| PyYAML | any | `pip3 install pyyaml` |
| Terraform | 1.5+ | [terraform.io](https://terraform.io) |
| jq | any | `brew install jq` |
| kubectl | 1.29+ | [kubernetes.io](https://kubernetes.io/docs/tasks/tools/) |

**Proxmox API token permissions required:**
`VM.Allocate`, `VM.Clone`, `VM.Config.*`, `Datastore.AllocateSpace`, `Sys.Modify`

---

## Repository Layout

```
terraform/
└── envs/
    └── test/                      ← active environment
        ├── main.tf                ← VM creation + inventory generation
        ├── variables.tf           ← variable declarations
        ├── outputs.tf             ← vm_ips, dynamic_inventory
        ├── provisioners.tf        ← ansible-master auto-setup
        ├── terraform.tfvars       ← your values (gitignored)
        ├── terraform.tfvars.example
        └── vms/                   ← one YAML per VM
            ├── ansible-master-1.yaml
            ├── k8s-master-1.yaml
            ├── k8s-worker-1.yaml
            └── ...

scripts/
├── build_golden_image.py
├── template.env                   ← your values (gitignored)
├── template.env.example
└── profiles/
    ├── common.yaml                ← applied to ALL templates
    ├── kubernetes.yaml            ← VM 9000 — k8s nodes
    └── generic.yaml               ← VM 9001 — general purpose

kubespray/
└── group_vars/
    ├── all.yml                    ← k8s version, runtime, network plugin
    └── k8s_cluster.yml            ← Cilium config, resource reservations
```

---

## Step 1 — Configure Credentials

### Golden image builder

```bash
cp scripts/template.env.example scripts/template.env
```

Edit `scripts/template.env` — fill in required values:

```bash
PROXMOX_HOST="10.90.208.101"
PROXMOX_TOKEN_ID="mirac.yilmaz@pam!packer-token"
PROXMOX_TOKEN_SECRET="xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
NAMESERVER="1.1.1.1"   # must reach internet for apt install during build
```

### Terraform

```bash
cp terraform/envs/test/terraform.tfvars.example terraform/envs/test/terraform.tfvars
```

Edit `terraform/envs/test/terraform.tfvars` — fill in required values:

```hcl
proxmox_api_token_secret = "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
ssh_public_key           = "ssh-ed25519 AAAA... you@host"
```

---

## Step 2 — Build Golden Images

Golden images are baked Ubuntu 24.04 cloud images with pre-installed packages.
All VMs are cloned from these templates. Rebuild monthly to keep packages current.

```bash
# Preview (no changes made)
make template-dry-run

# Build Kubernetes template (VM 9000 — ubuntu-2404-k8s)
make template-k8s

# Build Generic server template (VM 9001 — ubuntu-2404-generic)
make template-generic

# Build both at once
make template-all
```

**What gets baked in:**

| Layer | Applied to | Contents |
|-------|-----------|----------|
| `common.yaml` | all templates | linux-image-generic, IPVS modules, qemu-guest-agent, chrony, Zabbix agent, MOTD |
| `kubernetes.yaml` | VM 9000 | kernel modules (overlay, br_netfilter, ip_vs, nf_conntrack), k8s sysctl, swap disabled |
| `generic.yaml` | VM 9001 | server sysctl tuning, unattended-upgrades, file descriptor limits |

> Kernel upgrades only happen on template rebuild. Running VMs do not auto-upgrade kernels.

---

## Step 3 — Define VMs

Each VM is a YAML file under `terraform/envs/test/vms/`.
Add, edit, or delete files to control what gets provisioned.

**Required fields:**

```yaml
name: k8s-worker-1
ip: 10.90.208.70
template_vm_id: 9000   # 9000 = kubernetes template, 9001 = generic template

cores: 4
memory: 8192           # MB
disk_size: 50          # GB

tags: [worker]
description: "Kubernetes worker node"
```

**Optional fields:**

```yaml
extra_disk_size: 100   # GB — adds a second disk (scsi1)
file_format: qcow2     # default: raw — only change for imported VMs with qcow2 disks
```

**Tag → Kubespray group mapping:**

| Tag | Kubespray groups |
|-----|-----------------|
| `control-plane` | `kube_control_plane`, `etcd` |
| `worker` | `kube_node` |

> Tags not in this list (e.g. `ansible`, `management`) are included in the Ansible dynamic inventory but ignored by the Kubespray INI inventory.

**Current VMs (`vms/`):**

| File | Name | IP | Template | Tags |
|------|------|----|----------|------|
| ansible-master-1.yaml | ansible-master-1 | 10.90.208.30 | 9000 | ansible, management |
| k8s-master-1.yaml | k8s-master-1 | 10.90.208.40 | 9000 | kubernetes, control-plane |
| k8s-worker-1.yaml | k8s-worker-1 | 10.90.208.70 | 9000 | kubernetes, worker |

---

## Step 4 — Provision VMs

```bash
# First time only — download providers
make tf-test-init

# Preview what will be created
make tf-test-plan

# Create VMs
make tf-test-apply
```

**What `terraform apply` does automatically:**

1. Clones VM templates on Proxmox for each `vms/*.yaml` file
2. Applies cloud-init (static IP, SSH key, DNS)
3. Writes `ansible/dynamic_inventory.json` locally (all VMs, Ansible JSON format)
4. Writes `kubespray/inventory.ini` locally (k8s nodes only, INI format)
5. Runs `provisioners.tf` on ansible-master:
   - Waits for cloud-init to finish
   - Installs git, python3-venv, ansible via apt
   - Copies your SSH private key to `~/.ssh/id_ed25519`
   - Clones Kubespray v2.30.0 from GitHub
   - Sets up Python venv with Kubespray dependencies
   - Creates `~/kubespray/inventory/mycluster/artifacts/` (avoids permission denied)
   - Copies `inventory.ini` → `~/kubespray/inventory/mycluster/inventory.ini`
   - Copies `kubespray/group_vars/all.yml` → group_vars path on ansible-master
   - Copies `kubespray/group_vars/k8s_cluster.yml` → group_vars path on ansible-master

> **Re-trigger provisioner:** `provisioners.tf` auto-reruns when `group_vars` files change or when ansible-master IP changes. To force re-run: `terraform taint null_resource.ansible_master_setup && terraform apply`

---

## Step 5 — Deploy Kubernetes

SSH into ansible-master and run Kubespray. This takes ~20–30 minutes.

```bash
ssh ubuntu@10.90.208.30
source ~/kubespray/.venv/bin/activate
cd ~/kubespray

ansible-playbook -i inventory/mycluster/inventory.ini cluster.yml -b -v
```

**Expected result:** `failed=0` in PLAY RECAP.

**Known harmless warnings during run:**

- `modprobe_conntrack_module rc attribute` — kubespray v2.30.0 + Ansible 2.16 quirk, safe to ignore
- `Cilium | Wait for pods to run` retries — normal, Cilium image pull takes a few minutes

---

## Step 6 — Get Kubeconfig

```bash
# Fetches kubeconfig from k8s-master-1 and saves to ~/.kube/config
make kubeconfig
```

What this does internally:
```bash
# admin.conf is root-owned on master — copy to ubuntu home first
ssh ubuntu@10.90.208.40 "sudo cp /etc/kubernetes/admin.conf ~/admin.conf && sudo chown ubuntu:ubuntu ~/admin.conf"
scp ubuntu@10.90.208.40:~/admin.conf ~/.kube/config
```

---

## Step 7 — Verify Cluster

```bash
kubectl get nodes                              # all nodes Ready
kubectl get pods -n kube-system               # all pods Running
kubectl get pods -n kube-system | grep cilium  # cilium + cilium-operator + hubble
```

Expected output:
```
NAME           STATUS   ROLES           AGE
k8s-master-1   Ready    control-plane   5m
k8s-worker-1   Ready    <none>          5m
```

---

## Cluster Operations

### Add a Worker Node

1. Create `terraform/envs/test/vms/k8s-worker-2.yaml`:
   ```yaml
   name: k8s-worker-2
   ip: 10.90.208.71
   template_vm_id: 9000
   cores: 4
   memory: 8192
   disk_size: 50
   tags: [kubernetes, worker]
   description: "Kubernetes worker node 2"
   ```

2. Apply Terraform (creates VM, updates inventory on ansible-master):
   ```bash
   make tf-test-apply
   ```

3. On ansible-master — scale cluster:
   ```bash
   ssh ubuntu@10.90.208.30
   source ~/kubespray/.venv/bin/activate
   cd ~/kubespray
   ansible-playbook -i inventory/mycluster/inventory.ini scale.yml -b -v --limit=k8s-worker-2
   ```

4. Verify:
   ```bash
   kubectl get nodes
   ```

---

### Add a Master Node

1. Create `terraform/envs/test/vms/k8s-master-2.yaml`:
   ```yaml
   name: k8s-master-2
   ip: 10.90.208.41
   template_vm_id: 9000
   cores: 2
   memory: 4096
   disk_size: 30
   tags: [kubernetes, control-plane]
   description: "Kubernetes control-plane node 2"
   ```

2. Apply Terraform:
   ```bash
   make tf-test-apply
   ```

3. On ansible-master — scale cluster:
   ```bash
   ssh ubuntu@10.90.208.30
   source ~/kubespray/.venv/bin/activate
   cd ~/kubespray
   ansible-playbook -i inventory/mycluster/inventory.ini cluster.yml -b -v --limit=k8s-master-2
   ```
   > etcd is scaled automatically when `control-plane` tag is present.

4. Verify:
   ```bash
   kubectl get nodes
   ```

---

### Remove a Worker Node

1. Drain and delete from Kubernetes:
   ```bash
   kubectl drain k8s-worker-2 --ignore-daemonsets --delete-emptydir-data
   kubectl delete node k8s-worker-2
   ```

2. On ansible-master — remove from Kubespray:
   ```bash
   ssh ubuntu@10.90.208.30
   source ~/kubespray/.venv/bin/activate
   cd ~/kubespray
   ansible-playbook -i inventory/mycluster/inventory.ini remove-node.yml -b -v \
     -e node=k8s-worker-2
   ```

3. Delete the VM YAML, then destroy:
   ```bash
   rm terraform/envs/test/vms/k8s-worker-2.yaml
   make tf-test-apply
   ```

---

### Reset and Redeploy Cluster (VMs remain)

Wipes all Kubernetes components and reinstalls from scratch. VMs are NOT destroyed.

```bash
ssh ubuntu@10.90.208.30
source ~/kubespray/.venv/bin/activate
cd ~/kubespray

# Wipe all Kubernetes components
ansible-playbook -i inventory/mycluster/inventory.ini reset.yml -b -v

# Reinstall
ansible-playbook -i inventory/mycluster/inventory.ini cluster.yml -b -v
```

---

### Upgrade Kubernetes Version

> For upgrades spanning more than 1 minor version (e.g. v1.33 → v1.35), use reset + reinstall instead of upgrade-cluster.yml.

**Single minor version upgrade (e.g. 1.34.3 → v1.36.x):**

1. Update `kubespray/group_vars/all.yml`:
   ```yaml
   kube_version: v1.36.x
   ```

2. Push group_vars to ansible-master (or run `make tf-test-apply` to re-trigger provisioner):
   ```bash
   make tf-test-apply
   ```

3. On ansible-master:
   ```bash
   ssh ubuntu@10.90.208.30
   source ~/kubespray/.venv/bin/activate
   cd ~/kubespray
   ansible-playbook -i inventory/mycluster/inventory.ini upgrade-cluster.yml -b -v
   ```

**Multi-version jump — reset + reinstall:**

```bash
ssh ubuntu@10.90.208.30
source ~/kubespray/.venv/bin/activate
cd ~/kubespray
ansible-playbook -i inventory/mycluster/inventory.ini reset.yml -b -v
ansible-playbook -i inventory/mycluster/inventory.ini cluster.yml -b -v
```

---

## Destroy Infrastructure

```bash
# Destroy all test VMs (templates and tfstate remain)
make tf-test-destroy

# Destroy a single VM: delete its YAML, then apply
rm terraform/envs/test/vms/k8s-worker-1.yaml
make tf-test-apply
```

---

## SSH Access

All VMs use `ubuntu` user with the SSH key in `terraform.tfvars`.

```bash
ssh ubuntu@10.90.208.30   # ansible-master
ssh ubuntu@10.90.208.40   # k8s-master-1
ssh ubuntu@10.90.208.70   # k8s-worker-1

# Test all VMs at once
make ssh-test
```

---

## Makefile Reference

```
make help                Show all targets

# Golden images
make template-k8s        Build Kubernetes template (VM 9000)
make template-generic    Build Generic template (VM 9001)
make template-docker     Build Docker CE template (VM 9002)
make template-all        Build all templates
make template-dry-run    Preview template build (no changes)

# Terraform — test environment
make tf-test-init        Initialize providers (first time or after provider changes)
make tf-test-plan        Preview changes
make tf-test-apply       Create/update VMs + setup ansible-master
make tf-test-destroy     Destroy all test VMs

# Terraform — prod environment
make tf-prod-init / tf-prod-plan / tf-prod-apply / tf-prod-destroy

# Kubernetes / Connectivity
make kubeconfig          Fetch kubeconfig from k8s-master-1 → ~/.kube/config
make ssh-test            Ping all VMs (ansible ping)
make ssh-keyscan         Scan VM host keys → local ~/.ssh/known_hosts

# Utilities
make validate            Validate Terraform config (test + prod)
make clean               Remove generated temp files
```

---

## Kubespray Configuration

Kubespray config lives in `kubespray/group_vars/` and is pushed to ansible-master automatically by `terraform apply`.

| File | Key settings |
|------|-------------|
| `all.yml` | `kube_version`, `container_manager`, `kube_network_plugin`, Pod/Service CIDR |
| `k8s_cluster.yml` | Cilium Hubble, kube-proxy replacement, BPF masquerade, resource reservations |

**Current cluster config:**
- Kubernetes: 1.34.3
- Runtime: containerd
- CNI: Cilium (strict kube-proxy replacement, Hubble enabled, BPF masquerade)
- DNS: CoreDNS + nodelocaldns
- Etcd: host-based
- Metrics Server: enabled

---

## Inventory Files

| File | Generated by | Format | Purpose |
|------|-------------|--------|---------|
| `ansible/dynamic_inventory.json` | `terraform apply` | JSON | Ansible ad-hoc commands against all VMs |
| `kubespray/inventory.ini` | `terraform apply` | INI | Kubespray cluster installation |
| `ansible/inventory/hosts.yml` | manual | YAML | Static Ansible inventory (alternative path only) |

> `dynamic_inventory.json` and `kubespray/inventory.ini` are always in sync with `vms/*.yaml`.
> `hosts.yml` is only used for the Ansible-based provisioning path — update manually when VMs change.

---

## Troubleshooting

### Node NotReady after cluster deploy
CNI not installed. Run full cluster.yml (idempotent):
```bash
ansible-playbook -i inventory/mycluster/inventory.ini cluster.yml -b -v
```

### kubectl copy permission denied (artifacts/)
Pre-create the directory before running playbook:
```bash
mkdir -p ~/kubespray/inventory/mycluster/artifacts
```
This is now handled automatically by `provisioners.tf`.

### kube_reserved_cgroups_for_service_slice undefined
Already set in `kubespray/group_vars/k8s_cluster.yml`. If missing on ansible-master, re-run:
```bash
make tf-test-apply
```

### SSH host key changed error
VM was recreated with a new host key. Remove the old entry:
```bash
ssh-keygen -R 10.90.208.XX
```

### Importing existing Proxmox VMs into Terraform state
```bash
cd terraform/envs/test
terraform import 'proxmox_virtual_environment_vm.vm["vm-name"]' "pve01/VMID"
```
Find VM IDs in the Proxmox UI. Always add `disk` to `lifecycle.ignore_changes` for imported VMs.

### Provisioner re-run after VM recreation
Terraform provisioners run once and are not re-triggered unless triggers change.
To force re-run after a VM is destroyed and recreated:
```bash
cd terraform/envs/test
terraform taint null_resource.ansible_master_setup
terraform apply
```
