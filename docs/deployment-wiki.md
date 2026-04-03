# Proxmox-Infra Deployment Wiki

Tam sıfırdan Kubernetes cluster kurulum rehberi.
**Ortam:** Proxmox VE → 3 VM (ansible-master + k8s-master + k8s-worker) → Kubernetes 1.34.3 + Cilium CNI

---

## Gereksinimler

| Araç | Minimum Versiyon |
|------|-----------------|
| Terraform | >= 1.5.0 |
| Python 3 | >= 3.10 |
| Ansible | >= 2.15 (local, opsiyonel) |
| PyYAML | `pip3 install pyyaml` |

**Proxmox API Token gerekli izinler:**
- `VM.Allocate`, `VM.Clone`, `VM.Config.*`, `VM.PowerMgmt`
- `Datastore.AllocateSpace`, `SDN.Use`
- Scope: `/` veya ilgili node/pool

---

## Altyapı Topolojisi

| Rol | VM Adı | IP | CPU/RAM/Disk |
|-----|--------|----|--------------|
| Ansible Control Node | ansible-master-1 | 10.90.208.30 | 2c / 4GB / 30GB |
| K8s Control Plane | k8s-master-1 | 10.90.208.40 | 2c / 4GB / 30GB |
| K8s Worker | k8s-worker-1 | 10.90.208.70 | 4c / 8GB / 50GB |

**Network:** VLAN 801 · 10.90.208.0/24 · GW: 10.90.208.1 · Bridge: vmbr0
**Proxmox Host:** pve01 · 10.90.208.101:8006

---

## Step 1 — Golden Image Oluştur

VM'ler Proxmox template üzerinden clone edilir. Terraform'dan önce template'in hazır olması gerekir.

### 1.1 Credentials Dosyasını Hazırla

```bash
cp scripts/template.env.example scripts/template.env
```

`scripts/template.env` dosyasını doldur:

```bash
PROXMOX_HOST=10.90.208.101
PROXMOX_TOKEN_ID=mirac.yilmaz@pam!packer-token
PROXMOX_TOKEN_SECRET=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
NAMESERVER=1.1.1.1
ZABBIX_SERVER=                     # opsiyonel, boş bırakılabilir
```

> `scripts/template.env` gitignore'da — asla commit etme.

### 1.2 Python Bağımlılığını Kur

```bash
pip3 install pyyaml
```

### 1.3 Image'ları Build Et

```bash
# Kubernetes template (VM ID: 9000 → ubuntu-2404-k8s)
make template-k8s

# Generic template (VM ID: 9001 → ubuntu-2404-generic)  [opsiyonel]
make template-generic

# Tümünü birden
make template-all
```

> **Dry-run** (gerçekten çalıştırmadan kontrol): `make template-dry-run`

**Build süreci (otomatik):**
1. Proxmox API üzerinden eski template varsa sil
2. Ubuntu 24.04 cloud image indir
3. Build VM oluştur, cloud-init ile başlat
4. SSH ile bağlan → `common.yaml` + `kubernetes.yaml` profili uygula
5. cloud-init sıfırla, SSH host key temizle, machine-id sil
6. VM'i kapat → Proxmox template'e çevir

**Beklenen çıktı:**
```
[INFO] Template 9000 (ubuntu-2404-k8s) created successfully.
```

---

## Step 2 — Terraform Credentials Hazırla

```bash
cp terraform/envs/test/terraform.tfvars.example terraform/envs/test/terraform.tfvars
```

`terraform/envs/test/terraform.tfvars` dosyasını doldur:

```hcl
proxmox_api_url          = "https://10.90.208.101:8006/api2/json"
proxmox_api_token_id     = "mirac.yilmaz@pam!packer-token"
proxmox_api_token_secret = "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
proxmox_node             = "pve01"

bridge     = "vmbr0"
vlan_tag   = 801
gateway    = "10.90.208.1"
nameserver = "1.1.1.1 8.8.8.8"

storage_pool = "DS1-3PAR"

ci_user        = "ubuntu"
ssh_public_key = "ssh-ed25519 AAAA..."      # kendi public key'in

local_private_key_path = "~/.ssh/id_ed25519"  # ansible-master'a kopyalanacak
```

> `terraform.tfvars` gitignore'da — asla commit etme.

---

## Step 3 — (Varsa) Eski VM'leri Destroy Et

Temiz başlamak için önce mevcut VM'leri sil:

```bash
make tf-test-destroy
```

Onay isteyecek:
```
Do you really want to destroy all resources?
  Terraform will destroy all your managed infrastructure, as shown above.
  There is no undo. Only 'yes' will be accepted to confirm.

  Enter a value: yes
```

> Proxmox'ta VM'lerin gerçekten silindiğini kontrol et: pve01 UI → Datacenter → pve01

---

## Step 4 — Terraform Init

İlk kurulum veya provider değişikliği sonrası:

```bash
make tf-test-init
```

**Ne yapar:**
- BPG Proxmox provider'ı indirir (v0.98.1)
- `hashicorp/null`, `hashicorp/local` provider'larını indirir
- `.terraform/` dizini oluşturur (gitignore'da)

---

## Step 5 — VM'leri Provision Et (terraform apply)

```bash
make tf-test-plan    # önce planı kontrol et
make tf-test-apply   # uygula
```

`terraform apply` sırası ile şunları yapar:

**5.1 VM Oluşturma**

| VM | Template | Kaynak | Süre |
|----|----------|--------|------|
| ansible-master-1 | 9000 (k8s) | 2c/4GB/30GB | ~2 dk |
| k8s-master-1 | 9000 (k8s) | 2c/4GB/30GB | ~2 dk |
| k8s-worker-1 | 9000 (k8s) | 4c/8GB/50GB | ~2 dk |

VM isimleri ve IP'ler `terraform/envs/test/vms/*.yaml` dosyalarından gelir.

**5.2 Yerel Dosya Yazma (otomatik)**

| Dosya | İçerik |
|-------|--------|
| `ansible/dynamic_inventory.json` | Ansible JSON inventory (tüm VM'ler) |
| `kubespray/inventory.ini` | Kubespray INI inventory (k8s node'ları) |

**5.3 Ansible-Master Otomatik Kurulum (provisioner)**

`null_resource.ansible_master_setup` — ansible-master'a SSH ile bağlanır:

| Adım | İşlem |
|------|-------|
| 1 | cloud-init tamamlanmasını bekle |
| 2 | `git python3-pip python3-venv ansible` kur |
| 3 | `~/.ssh/id_ed25519` private key'i kopyala |
| 4 | Kubespray v2.30.0 clone et, Python venv kur |
| 5 | `inventory/mycluster/` dizin yapısını oluştur |
| 5b | `inventory.ini`'yi kopyala |
| 5c | Tüm k8s node IP'leri için `ssh-keyscan` çalıştır |
| 6 | `group_vars/all.yml` + `k8s_cluster.yml` kopyala |

**Beklenen çıktı (son satırlar):**
```
null_resource.ansible_master_setup (remote-exec): [provisioner] ansible-master setup complete.
null_resource.ansible_master_setup (remote-exec): Run Kubespray with:
null_resource.ansible_master_setup (remote-exec):   ssh ubuntu@10.90.208.30
null_resource.ansible_master_setup (remote-exec):   cd ~/kubespray && source .venv/bin/activate
null_resource.ansible_master_setup (remote-exec):   ansible-playbook -i inventory/mycluster/inventory.ini cluster.yml -b -v

Apply complete! Resources: X added, 0 changed, 0 destroyed.
```

---

## Step 6 — SSH Host Key Tara (terraform apply sonrası zorunlu)

```bash
make ssh-keyscan
```

Bu komutu `terraform apply` bittikten **her seferinde** çalıştır.

**Neden gerekli?**
SSH bağlantısında iki farklı kimlik doğrulama katmanı var:

| Katman | Ne yapar | Senin tarafın |
|--------|----------|---------------|
| **Client auth** | Sen sunucuya kimliğini kanıtlarsın | `~/.ssh/id_ed25519` (private key) |
| **Host verification** | Sunucu sana kimliğini kanıtlar | `~/.ssh/known_hosts` (sunucu parmak izi) |

Public key ile bağlantı (client auth) sorunsuz çalışır. Ama VM destroy + recreate yapıldığında sunucunun host key'i değişir — `known_hosts`'taki eski parmak izi artık eşleşmez ve SSH "host identification has changed" uyarısı verir.

**Neden host key değişiyor?**
Golden image builder, template'e dönüştürmeden önce SSH host key'lerini kasıtlı olarak siliyor (`sudo rm -f /etc/ssh/ssh_host_*`). Bu **doğru davranış** — her clone edilen VM'in ilk boot'ta kendine özgü, benzersiz bir host key üretmesi için. VM yeniden oluşturulunca yeni key üretilir → `make ssh-keyscan` yeni key'i `known_hosts`'a yazar.

### Ping Testi

```bash
make ssh-test
```

Beklenen çıktı:
```
ansible-master-1 | SUCCESS => {"ping": "pong"}
k8s-master-1     | SUCCESS => {"ping": "pong"}
k8s-worker-1     | SUCCESS => {"ping": "pong"}
```

---

## Step 7 — Kubernetes Cluster Kur (Kubespray)

### 7.1 Ansible-Master'a Bağlan

```bash
ssh ubuntu@10.90.208.30
```

### 7.2 Kubespray Ortamını Aktive Et

```bash
cd ~/kubespray
source .venv/bin/activate
```

### 7.3 Inventory Kontrolü

```bash
cat inventory/mycluster/inventory.ini
```

Beklenen içerik:
```ini
[all]
k8s-master-1 ansible_host=10.90.208.40 ip=10.90.208.40 ansible_user=ubuntu
k8s-worker-1 ansible_host=10.90.208.70 ip=10.90.208.70 ansible_user=ubuntu

[kube_control_plane]
k8s-master-1

[etcd]
k8s-master-1

[kube_node]
k8s-worker-1

[calico_rr]
# Boş — Kubespray zorunlu tutar, Cilium kullandığımız için kullanılmaz

[k8s_cluster:children]
kube_control_plane
kube_node
calico_rr
```

> `calico_rr` Kubespray'in legacy Calico Route Reflector grubuydu. CNI olarak **Cilium** kullandığımız için bu grup boş kalır, Calico kurulmaz. Kubespray group validation için varlığı zorunlu.

### 7.4 Connectivity Testi (Kubespray'den Önce)

```bash
ansible -i inventory/mycluster/inventory.ini all -m ping
```

Tüm node'lardan `"ping": "pong"` dönmesi gerekiyor.

### 7.5 Cluster Kurulumunu Başlat

```bash
ansible-playbook -i inventory/mycluster/inventory.ini cluster.yml -b -v
```

> Süre: ~20-35 dakika (network hızına ve resource'a bağlı)

**Süreç boyunca izlenecek kritik adımlar:**

| TASK | Açıklama |
|------|----------|
| `bootstrap-os` | Temel OS paketleri |
| `kubernetes/preinstall` | Kernel modules, sysctl |
| `download` | Container image'ları çek |
| `etcd` | etcd cluster kur |
| `kubernetes/control-plane` | API server, controller, scheduler |
| `kubernetes/node` | Worker node join |
| `network_plugin/cilium` | Cilium CNI kur |
| `kubernetes/client` | kubectl kopyala |
| `kubeconfig` | artifacts/ altına kubeconfig yaz |

**Beklenen final çıktı:**
```
PLAY RECAP *********************************************************************
k8s-master-1    : ok=XXX  changed=XX   unreachable=0    failed=0    ...
k8s-worker-1    : ok=XXX  changed=XX   unreachable=0    failed=0    ...
```

> `failed=0` olmadan devam etme. Hata varsa [Sorun Giderme](#sorun-giderme) bölümüne bak.

---

## Step 8 — Kubeconfig Al ve Cluster Doğrula

### 8.1 Kubeconfig'i Local'e Çek

```bash
# local machine'dan çalıştır
make kubeconfig
```

Bu komut `~/.kube/config` dosyasını ansible-master'daki artifacts klasöründen çeker.

**Manuel yöntem:**
```bash
scp ubuntu@10.90.208.30:~/kubespray/inventory/mycluster/artifacts/admin.conf ~/.kube/config
sed -i '' 's/127.0.0.1/10.90.208.40/g' ~/.kube/config   # macOS
```

### 8.2 Cluster'ı Doğrula

```bash
kubectl get nodes -o wide
```

Beklenen çıktı:
```
NAME           STATUS   ROLES           AGE   VERSION   INTERNAL-IP     OS-IMAGE
k8s-master-1   Ready    control-plane   5m    1.34.3   10.90.208.40    Ubuntu 24.04 LTS
k8s-worker-1   Ready    <none>          4m    1.34.3   10.90.208.70    Ubuntu 24.04 LTS
```

```bash
kubectl get pods -A
```

Tüm pod'lar `Running` veya `Completed` olmalı:
```
NAMESPACE     NAME                                  READY   STATUS    RESTARTS
kube-system   cilium-xxxxx                          1/1     Running   0
kube-system   cilium-xxxxx (worker)                 1/1     Running   0
kube-system   coredns-xxxxx                         1/1     Running   0
kube-system   etcd-k8s-master-1                     1/1     Running   0
kube-system   kube-apiserver-k8s-master-1           1/1     Running   0
kube-system   kube-controller-manager-k8s-master-1  1/1     Running   0
kube-system   kube-scheduler-k8s-master-1           1/1     Running   0
kube-system   metrics-server-xxxxx                  1/1     Running   0
kube-system   nodelocaldns-xxxxx                    1/1     Running   0
...
```

### 8.3 Cilium Durumunu Kontrol Et

```bash
# ansible-master'dan
kubectl -n kube-system exec ds/cilium -- cilium status
```

Beklenen:
```
KubeProxyReplacement:   Strict
Hubble:                 Ok
...
```

---

## Cluster Operasyonları

### Worker Node Ekle

1. Yeni VM YAML dosyası oluştur:

```bash
cat > terraform/envs/test/vms/k8s-worker-2.yaml << 'EOF'
name: k8s-worker-2
ip: 10.90.208.71
template_vm_id: 9000

cores: 4
memory: 8192
disk_size: 50

tags: [kubernetes, worker]
description: "Kubernetes worker node 2"
EOF
```

2. Terraform apply:

```bash
make tf-test-apply
```

VM oluşur + provisioner yeni inventory'yi ansible-master'a push eder.

3. Kubespray scale:

```bash
ssh ubuntu@10.90.208.30
cd ~/kubespray && source .venv/bin/activate
ansible-playbook -i inventory/mycluster/inventory.ini scale.yml -b -v --limit=k8s-worker-2
```

---

### Worker Node Kaldır

```bash
# ansible-master'dan
ansible-playbook -i inventory/mycluster/inventory.ini remove-node.yml -b -v \
  -e "node=k8s-worker-2"
```

Ardından `terraform/envs/test/vms/k8s-worker-2.yaml` dosyasını sil ve `make tf-test-apply`.

---

### Cluster Sıfırla (Reset)

Cluster'ı tamamen temizle, VM'leri koru:

```bash
# ansible-master'dan
ansible-playbook -i inventory/mycluster/inventory.ini reset.yml -b -v
```

> Sonrasında `cluster.yml` ile tekrar kurabilirsin.

---

### Kubernetes Upgrade

1. `kubespray/group_vars/all.yml` içinde versiyonu güncelle:

```yaml
kube_version: v1.36.0    # yeni versiyon
```

2. `terraform apply` ile group_vars'ı ansible-master'a push et:

```bash
make tf-test-apply
```

3. Upgrade çalıştır:

```bash
# ansible-master'dan
ansible-playbook -i inventory/mycluster/inventory.ini upgrade-cluster.yml -b -v
```

---

### Provisioner'ı Zorla Yeniden Çalıştır

group_vars değişikliğini ansible-master'a manuel push etmek için:

```bash
cd terraform/envs/test
terraform taint null_resource.ansible_master_setup
terraform apply
```

---

## Sorun Giderme

### Terraform apply sırasında SSH timeout

```
Error: timeout - last error: dial tcp 10.90.208.30:22: i/o timeout
```

**Sebep:** VM cloud-init henüz tamamlanmadı veya network hazır değil.
**Çözüm:** 2-3 dk bekle ve tekrar dene:
```bash
make tf-test-apply
```

---

### ansible-master'a SSH bağlanamıyorum

```bash
ssh -i ~/.ssh/id_ed25519 ubuntu@10.90.208.30
```

- Golden image'da `~/.ssh/authorized_keys` içinde public key var mı? (`terraform.tfvars` içindeki `ssh_public_key` doğru mu?)
- Proxmox UI'dan VM console'a bak: cloud-init log var mı?
- Ping atılabiliyor mu? (`ping 10.90.208.30`)

---

### Kubespray "unreachable" hatası

```
k8s-master-1 : UNREACHABLE! => {"msg": "Failed to connect to the host via ssh"}
```

**Çözüm:** ansible-master'da host key'lerin registered olduğunu doğrula:

```bash
cat ~/.ssh/known_hosts | grep 10.90.208.40
```

Yoksa:
```bash
ssh-keyscan -T 5 10.90.208.40 10.90.208.70 >> ~/.ssh/known_hosts
sort -u -o ~/.ssh/known_hosts ~/.ssh/known_hosts
```

---

### Cilium pod'ları CrashLoopBackOff

**Sebep genellikle:** `kube-proxy` ile çakışma veya kernel modülü eksikliği.
**Kontrol:**

```bash
kubectl -n kube-system describe pod cilium-xxxxx
kubectl -n kube-system logs cilium-xxxxx --previous
```

Golden image `common.yaml` profilinin `CONFIG_BPF`, `CONFIG_BPF_SYSCALL` kernel modüllerini enable ettiğini doğrula.

---

### etcd "no space left on device"

etcd data dir doldu:

```bash
# k8s-master'dan
sudo du -sh /var/lib/etcd/
ETCDCTL_API=3 etcdctl defrag --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/ssl/etcd/ssl/ca.pem \
  --cert=/etc/ssl/etcd/ssl/member-k8s-master-1.pem \
  --key=/etc/ssl/etcd/ssl/member-k8s-master-1-key.pem
```

---

### Cluster kurulumu başarısız — temiz başla

```bash
# ansible-master'dan
ansible-playbook -i inventory/mycluster/inventory.ini reset.yml -b -v

# Ardından tekrar kur
ansible-playbook -i inventory/mycluster/inventory.ini cluster.yml -b -v
```

---

## Hızlı Referans — Makefile Komutları

```bash
# Golden Image
make template-k8s           # VM 9000 (k8s) build
make template-generic       # VM 9001 (generic) build
make template-docker        # VM 9002 (docker) build
make template-all           # Tümünü build et
make template-dry-run       # Dry-run (hiçbir şey oluşturma)

# Terraform — Test
make tf-test-init           # Provider init
make tf-test-plan           # Plan (sadece göster)
make tf-test-apply          # VM'leri oluştur + ansible-master kur
make tf-test-destroy        # Tüm VM'leri sil

# Kubernetes
make kubeconfig             # Kubeconfig'i local'e çek

# Bağlantı Testleri
make ssh-keyscan            # VM host key'lerini ~/.ssh/known_hosts'a ekle
make ssh-test               # Ansible ping testi

# Diğer
make validate               # terraform validate (test + prod)
make clean                  # Temp dosyaları temizle
```

---

## Dosya Referansı

| Dosya | Açıklama | Durum |
|-------|----------|-------|
| `scripts/template.env` | Proxmox credentials (golden image) | gitignore |
| `terraform/envs/test/terraform.tfvars` | Terraform credentials | gitignore |
| `terraform/envs/test/vms/*.yaml` | VM tanımları (YAML) | commit'lenir |
| `kubespray/group_vars/all.yml` | K8s versiyon, runtime, CNI | commit'lenir |
| `kubespray/group_vars/k8s_cluster.yml` | Cilium config, cgroup | commit'lenir |
| `kubespray/inventory.ini` | Kubespray INI inventory (auto) | gitignore |
| `ansible/dynamic_inventory.json` | Ansible JSON inventory (auto) | gitignore |
