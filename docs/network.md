# Kubernetes Cluster — Network Mimarisi & Firewall Gereksinimleri

> **Hedef Kitle:** Network / Firewall ekibi
> **Tarih:** 2026-03-31
> **Ortam:** Proxmox VE uzerinde bare-metal Kubernetes (Kubespray + Cilium CNI)

---

## 1. Topoloji Ozeti

```
                        VLAN 801 — 10.90.208.0/24
                        Gateway: 10.90.208.1
                        Bridge:  vmbr0 (Proxmox)

  ┌──────────────────────────────────────────────────────────────────┐
  │                                                                  │
  │   Control Plane          Workers              Diger              │
  │   ─────────────          ───────              ─────              │
  │   k8s-master-1 .40       k8s-worker-1 .70     ansible-master .30│
  │   k8s-master-2 .41       k8s-worker-2 .71                       │
  │   k8s-master-3 .42       k8s-worker-3 .72                       │
  │                                                                  │
  │                   LoadBalancer VIP                               │
  │                   ─────────────────                              │
  │                   10.90.208.200/29  (.200–.207)                  │
  │                   L2 ARP ile announce edilir                     │
  │                                                                  │
  └──────────────────────────────────────────────────────────────────┘
```

### IP Tahsisi

| Rol | IP Araligi | Aciklama |
|-----|-----------|----------|
| Node IP'leri | 10.90.208.30–.72 | VM'lere statik atanmis |
| **LoadBalancer VIP** | **10.90.208.200–.207** | Cilium LB-IPAM tarafindan yonetilir |
| Pod CIDR | 10.233.64.0/18 | Cluster-internal, disariya cikmaz |
| Service CIDR | 10.233.0.0/18 | Cluster-internal, disariya cikmaz |

> **Not:** 10.233.x.x araliklari tamamen cluster icinde kalir, VLAN'da gorulmez.

---

## 2. Trafik Akisi — Dis Erisim

Disaridan servislere erisim **tek bir noktadan** saglanir: **Cilium Gateway API**

```
Kullanici (VPN/Ofis)
       │
       │  TCP 80 / 443
       ▼
┌─────────────────────────────┐
│  10.90.208.200              │  ← LoadBalancer VIP (L2 ARP ile announce)
│  Cilium Gateway (Envoy)     │
│                             │
│  :80  → 301 HTTPS redirect  │
│  :443 → TLS termination     │
│         + hostname routing   │
└──────────────┬──────────────┘
               │ cluster-internal
               ▼
         Backend Pod'lar
    (ornek: nginx, API, vs.)
```

### L2 Announcement Nasil Calisir?

- Cilium, VIP adresi (10.90.208.200) icin **ARP response** gonderir
- Fiziksel agda bir MAC adresiyle eslestirilir (leader node'un MAC'i)
- Standart L2 trafik — **ek routing veya BGP gerekmez**
- Leader node degisirse Cilium otomatik olarak yeni ARP gonderir (failover)

---

## 3. Firewall Kurallari — Gerekli Acilacak Portlar

### 3.1 Dis Erisim (VPN/Ofis → Cluster)

| # | Kaynak | Hedef | Port | Protokol | Aciklama |
|---|--------|-------|------|----------|----------|
| 1 | VPN subnet | 10.90.208.200 | **80** | TCP | HTTP → HTTPS redirect |
| 2 | VPN subnet | 10.90.208.200 | **443** | TCP | HTTPS (TLS termination) |
| 3 | Yonetici IP'leri | 10.90.208.30–.72 | 22 | TCP | SSH yonetim (mevcut) |
| 4 | Yonetici IP'leri | 10.90.208.40 | 6443 | TCP | Kubernetes API (kubectl) |

> **Onemli:** NodePort araligi (30000-32767) **ACILMAMALIDIR**. Tum dis trafik Gateway VIP uzerinden yonlendirilir.

### 3.2 Cluster-Internal (Node ↔ Node) — Mevcut VLAN icinde

Bu portlar ayni VLAN icindeki node'lar arasi iletisim icindir. VLAN icinde zaten acik olmasi gerekir:

| Port | Protokol | Aciklama |
|------|----------|----------|
| 6443 | TCP | Kubernetes API Server |
| 2379-2380 | TCP | etcd cluster |
| 10250 | TCP | Kubelet API |
| 10257 | TCP | kube-controller-manager |
| 10259 | TCP | kube-scheduler |
| 8472 | UDP | VXLAN (Cilium overlay) |
| 4240 | TCP | Cilium health check |
| 4244 | TCP | Hubble relay |
| 9964 | TCP | Cilium Envoy metrics |
| 51871 | UDP | WireGuard (opsiyonel, encryption) |

### 3.3 Dis Baglanti (Cluster → Internet)

| Hedef | Port | Aciklama |
|-------|------|----------|
| registry-1.docker.io, quay.io, ghcr.io | 443 | Container image pull |
| apt mirrors | 80/443 | OS paket guncelleme |

---

## 4. VIP Adresi Detaylari

```
VIP Blok:        10.90.208.200/29  (8 IP: .200 – .207)
Aktif Kullanim:  10.90.208.200     (Cilium Gateway — tum HTTP/HTTPS trafik)
Kalan:           .201 – .207       (gelecek servisler icin rezerve)
```

**Bu IP araligi DHCP'den haric tutulmalidir.** Cilium bu IP'leri ARP ile sahiplenir, DHCP ile catisma olmamasi gerekir.

---

## 5. DNS Kayitlari (Gerekli)

Asagidaki DNS kayitlarinin olusturulmasi veya `/etc/hosts` ile test edilmesi gerekir:

| Hostname | Tip | Deger |
|----------|-----|-------|
| *.dev.example_company_name.com | A | 10.90.208.200 |

Ornek: `demo-app.dev.example_company_name.com` → `10.90.208.200`

> Wildcard DNS tercih edilir; her yeni servis icin DNS eklemeye gerek kalmaz. Gateway, hostname'e gore dogru servise yonlendirir.

---

## 6. Guvenlik Notalari

| Konu | Aciklama |
|------|----------|
| **Tek giris noktasi** | Tum dis trafik 10.90.208.200 uzerinden gecer. Node IP'lerine dogrudan erisim gerekmez. |
| **TLS zorunlu** | HTTP :80 otomatik olarak HTTPS :443'e redirect edilir. Sertifikalar cert-manager ile otomatik yonetilir. |
| **Hostname-based routing** | Gateway sadece tanimli hostname'lere (`*.dev.example_company_name.com`) cevap verir. Tanimsiz hostname'ler reddedilir. |
| **NodePort kapali** | 30000-32767 araligi disariya acik degildir. Sadece cluster-internal kullanilir. |
| **Pod/Service CIDR izole** | 10.233.x.x araliklari VLAN'a sizmaz, tamamen cluster icinde kalir. |

---

## 7. Dogrulama Adimlari

Firewall kurallari acildiktan sonra asagidaki testler yapilabilir:

```bash
# 1. VIP'e TCP baglanti testi
nc -zv 10.90.208.200 443
nc -zv 10.90.208.200 80

# 2. HTTP redirect testi (301 donmeli)
curl -s -o /dev/null -w "%{http_code}" http://10.90.208.200 -H "Host: demo-app.dev.example_company_name.com"
# Beklenen: 301

# 3. HTTPS testi (200 donmeli, self-signed cert uyarisi normal)
curl -sk https://10.90.208.200 -H "Host: demo-app.dev.example_company_name.com"
# Beklenen: nginx karsilama sayfasi

# 4. DNS ile tam test (/etc/hosts'a ekledikten sonra)
curl -sk https://demo-app.dev.example_company_name.com
# Beklenen: nginx karsilama sayfasi
```

---

## 8. Diagram — Paket Yolu

```
[Kullanici Mac/PC]
        │
        │ TCP SYN → 10.90.208.200:443
        │
   ─────┼───── VPN Tunnel (utun) ─────
        │
   ─────┼───── VLAN 801 Gateway (.1) ──
        │
        │ ARP: 10.90.208.200 kim?
        │ → Cilium leader node cevap verir
        │
        ▼
[k8s-worker-X]  (L2 announce leader)
        │
        │ BPF intercept → Cilium Envoy
        │
        │ TLS termination
        │ Host: demo-app.dev.example_company_name.com
        │ → HTTPRoute match
        │
        ▼
[nginx-demo Pod]
        │
        │ HTTP 200 OK
        │
        ▼
[Kullaniciya response doner]
```
