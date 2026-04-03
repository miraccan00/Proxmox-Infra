#!/usr/bin/env python3
"""
Golden Image Builder for Proxmox
─────────────────────────────────
Builds baked Ubuntu 24.04 templates with:
  - common layer (all images): Zabbix agent, base tools, generic kernel
  - kubernetes profile:        k8s kernel modules, sysctl, swap off
  - generic profile:           server tuning, unattended upgrades

Usage:
  python3 build_golden_image.py --profile kubernetes
  python3 build_golden_image.py --profile generic
  python3 build_golden_image.py --profile kubernetes --dry-run

Requirements:
  pip3 install pyyaml
"""

import argparse
import json
import os
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import date
from pathlib import Path

try:
    import yaml
except ImportError:
    print("ERROR: PyYAML is required. Install it with:")
    print("  pip3 install pyyaml")
    sys.exit(1)

SCRIPT_DIR = Path(__file__).resolve().parent
ENV_FILE = SCRIPT_DIR / "template.env"
PROFILES_DIR = SCRIPT_DIR / "profiles"

# ──────────────────────────────────────────────
# Config loader
# ──────────────────────────────────────────────
def load_env(path: Path) -> dict:
    """Parse shell-style KEY=VALUE env file."""
    config = {}
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            key, _, value = line.partition("=")
            config[key.strip()] = value.strip().strip('"').strip("'")
    return config


def load_profile(name: str) -> dict:
    """Load a YAML profile file."""
    path = PROFILES_DIR / f"{name}.yaml"
    if not path.exists():
        die(f"Profile '{name}' not found at {path}")
    with open(path) as f:
        return yaml.safe_load(f)


# ──────────────────────────────────────────────
# Proxmox API client
# ──────────────────────────────────────────────
class ProxmoxAPI:
    def __init__(self, host: str, port: str, node: str,
                 token_id: str = "", token_secret: str = "",
                 username: str = "", password: str = ""):
        self.base = f"https://{host}:{port}/api2/json"
        self.node = node
        self.ssl_ctx = ssl.create_default_context()
        self.ssl_ctx.check_hostname = False
        self.ssl_ctx.verify_mode = ssl.CERT_NONE

        # Auth: prefer token if available, otherwise use username/password ticket
        self._auth_header = None
        self._csrf_token = None
        self._ticket = None

        if token_id and token_secret:
            self._auth_header = f"PVEAPIToken={token_id}={token_secret}"
        elif username and password:
            self._login(username, password)
        else:
            die("No authentication configured. Set PROXMOX_TOKEN_ID/PROXMOX_TOKEN_SECRET or PROXMOX_USERNAME/PROXMOX_PASSWORD in template.env")

    def _login(self, username: str, password: str):
        """Authenticate with username/password and obtain a ticket + CSRF token."""
        url = f"{self.base}/access/ticket"
        body = urllib.parse.urlencode({"username": username, "password": password}).encode()
        req = urllib.request.Request(url, data=body, method="POST")
        try:
            with urllib.request.urlopen(req, context=self.ssl_ctx) as resp:
                result = json.loads(resp.read().decode())
        except urllib.error.HTTPError as e:
            err_body = e.read().decode()
            die(f"Login failed (HTTP {e.code}): {err_body}")
        except Exception as e:
            die(f"Login failed: {e}")

        data = result.get("data", {})
        self._ticket = data.get("ticket", "")
        self._csrf_token = data.get("CSRFPreventionToken", "")
        if not self._ticket:
            die(f"Login succeeded but no ticket received: {result}")
        print(f"  Authenticated as {username}")

    def _request(self, method: str, endpoint: str, data: dict = None) -> dict:
        url = f"{self.base}{endpoint}"
        body = None
        if data and method == "DELETE":
            url += "?" + urllib.parse.urlencode(data)
        elif data:
            body = urllib.parse.urlencode(data).encode()
        req = urllib.request.Request(url, data=body, method=method)

        if self._auth_header:
            req.add_header("Authorization", self._auth_header)
        elif self._ticket:
            req.add_header("Cookie", f"PVEAuthCookie={self._ticket}")
            if method in ("POST", "PUT", "DELETE") and self._csrf_token:
                req.add_header("CSRFPreventionToken", self._csrf_token)

        try:
            with urllib.request.urlopen(req, context=self.ssl_ctx) as resp:
                return json.loads(resp.read().decode())
        except urllib.error.HTTPError as e:
            body = e.read().decode()
            try:
                return json.loads(body)
            except json.JSONDecodeError:
                return {"error": body, "status": e.code}
        except Exception as e:
            return {"error": str(e)}

    def get(self, endpoint: str) -> dict:
        return self._request("GET", endpoint)

    def post(self, endpoint: str, data: dict = None) -> dict:
        return self._request("POST", endpoint, data)

    def put(self, endpoint: str, data: dict = None) -> dict:
        return self._request("PUT", endpoint, data)

    def delete(self, endpoint: str, data: dict = None) -> dict:
        return self._request("DELETE", endpoint, data)

    def wait_for_task(self, upid: str, description: str = "task", timeout: int = 600):
        """Poll UPID until task completes or times out."""
        print(f"  Waiting for {description}...", end="", flush=True)
        encoded = urllib.parse.quote(upid, safe="")
        elapsed = 0
        while elapsed < timeout:
            resp = self.get(f"/nodes/{self.node}/tasks/{encoded}/status")
            task = resp.get("data", {})
            if task is None:
                print(" FAILED")
                die(f"Task status returned None: {resp}")
            status = task.get("status", "")
            if status == "stopped":
                exit_status = task.get("exitstatus", "OK")
                if exit_status == "OK":
                    print(" done.")
                    return
                else:
                    print(f" FAILED ({exit_status})")
                    die(f"Task failed: {json.dumps(resp, indent=2)}")
            print(".", end="", flush=True)
            time.sleep(3)
            elapsed += 3
        die(f"Task timed out after {timeout}s")


# ──────────────────────────────────────────────
# SSH helpers
# ──────────────────────────────────────────────
def ssh_exec(ip: str, key_path: str, user: str, command: str, timeout: int = 180) -> tuple:
    """Run a command on remote host via SSH. Returns (returncode, stdout, stderr)."""
    result = subprocess.run(
        [
            "ssh",
            "-o", "StrictHostKeyChecking=no",
            "-o", "UserKnownHostsFile=/dev/null",
            "-o", f"ConnectTimeout=10",
            "-o", "BatchMode=yes",
            "-i", key_path,
            f"{user}@{ip}",
            command,
        ],
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    return result.returncode, result.stdout, result.stderr


def wait_for_ssh(ip: str, key_path: str, user: str, timeout: int = 600):
    """Retry SSH until the host is reachable."""
    print(f"  Waiting for SSH on {ip}", end="", flush=True)
    start = time.time()
    while time.time() - start < timeout:
        try:
            rc, _, _ = ssh_exec(ip, key_path, user, "echo ssh_ok", timeout=15)
            if rc == 0:
                print(" ready.")
                return
        except subprocess.TimeoutExpired:
            pass
        except Exception:
            pass
        print(".", end="", flush=True)
        time.sleep(10)
    die(f"SSH to {ip} timed out after {timeout}s")


def run_remote(ip: str, key_path: str, user: str, command: str, description: str = "", dry_run: bool = False):
    """Run a command remotely via stdin pipe to avoid shell quoting issues with heredocs."""
    if description:
        print(f"  → {description}")
    if dry_run:
        print(f"    [dry-run] {command[:120]}{'...' if len(command) > 120 else ''}")
        return
    result = subprocess.run(
        [
            "ssh",
            "-o", "StrictHostKeyChecking=no",
            "-o", "UserKnownHostsFile=/dev/null",
            "-o", "ConnectTimeout=10",
            "-o", "BatchMode=yes",
            "-i", key_path,
            f"{user}@{ip}",
            "sudo bash",
        ],
        input=command,
        capture_output=True,
        text=True,
        timeout=300,
    )
    if result.returncode != 0:
        print(f"    STDOUT: {result.stdout.strip()}")
        print(f"    STDERR: {result.stderr.strip()}")
        die(f"Command failed (rc={result.returncode}): {command[:80]}")
    if result.stdout.strip():
        for line in result.stdout.strip().splitlines():
            print(f"    {line}")


# ──────────────────────────────────────────────
# Utility
# ──────────────────────────────────────────────
def die(msg: str):
    print(f"\nERROR: {msg}")
    sys.exit(1)


def banner(text: str, width: int = 50):
    print("=" * width)
    print(f"  {text}")
    print("=" * width)


# ──────────────────────────────────────────────
# Builder
# ──────────────────────────────────────────────
def build(cfg: dict, common: dict, profile: dict, ssh_key_pub: str, ssh_key_priv: str, dry_run: bool, force_download: bool = False):
    pve = ProxmoxAPI(
        host=cfg["PROXMOX_HOST"],
        port=cfg["PROXMOX_PORT"],
        node=cfg["PROXMOX_NODE"],
        token_id=cfg.get("PROXMOX_TOKEN_ID", ""),
        token_secret=cfg.get("PROXMOX_TOKEN_SECRET", ""),
        username=cfg.get("PROXMOX_USERNAME", ""),
        password=cfg.get("PROXMOX_PASSWORD", ""),
    )

    node = cfg["PROXMOX_NODE"]
    storage = cfg.get("STORAGE_POOL", "DS1-3PAR")
    bridge = cfg.get("BRIDGE", "vmbr0")
    gateway = cfg.get("GATEWAY", "10.90.208.1")
    nameserver = cfg.get("NAMESERVER", "10.90.192.16")
    vlan = cfg.get("VLAN_TAG", "801")
    ci_user = cfg.get("CI_USER", "ubuntu")
    zabbix_server = cfg.get("ZABBIX_SERVER", "")

    vm_id = str(profile["vm_id"])
    template_name = profile["template_name"]
    build_ip = profile["build_ip"]
    cloud_image_url = cfg.get("CLOUD_IMAGE_URL", "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img")
    cloud_image_filename = cfg.get("CLOUD_IMAGE_FILENAME", "noble-server-cloudimg-amd64.img")
    # Ubuntu cloud images are qcow2 format despite the .img extension.
    # Store as .qcow2 so Proxmox performs proper format conversion when importing to LVM.
    import_filename = cloud_image_filename.rsplit(".", 1)[0] + ".qcow2"
    img_volume_id = f"local:import/{import_filename}"

    banner(f"Building: {template_name}")
    print(f"  Profile:    {profile['name']}")
    print(f"  VM ID:      {vm_id}")
    print(f"  Build IP:   {build_ip}")
    print(f"  Storage:    {storage}")
    if dry_run:
        print("  *** DRY RUN — no changes will be made ***")
    print("=" * 50)

    if dry_run:
        print("[dry-run] Skipping all API calls and SSH steps.")
        print("  Packages to install (common + profile):")
        all_pkgs = common.get("packages", []) + profile.get("packages", [])
        for p in all_pkgs:
            print(f"    - {p}")
        return

    # ── [1] Check API ──────────────────────────
    print("[1/9] Checking Proxmox API...")
    resp = pve.get("/version")
    version = resp.get("data", {}).get("version", "")
    if not version:
        die(f"Cannot reach Proxmox API: {resp}")
    print(f"  Connected to Proxmox VE {version}")

    # ── [2] Remove existing VM ─────────────────
    print(f"[2/9] Checking VM {vm_id}...")
    resp = pve.get(f"/nodes/{node}/qemu/{vm_id}/status/current")
    if resp.get("data"):
        print(f"  VM {vm_id} exists — destroying...")
        status = resp["data"].get("status", "")
        if status == "running":
            upid = pve.post(f"/nodes/{node}/qemu/{vm_id}/status/stop").get("data", "")
            if upid:
                pve.wait_for_task(upid, "VM stop")
            time.sleep(3)
        pve.delete(f"/nodes/{node}/qemu/{vm_id}", {"purge": "1", "destroy-unreferenced-disks": "1"})
        time.sleep(3)
        print("  Destroyed.")
    else:
        print("  Does not exist, proceeding.")

    # ── [3] Download cloud image via Proxmox API ──
    print("[3/9] Ensuring cloud image is available on Proxmox host...")
    if not dry_run:
        # Ensure local storage has 'import' content type enabled
        storage_cfg = pve.get("/storage/local").get("data", {})
        content_list = [c.strip() for c in storage_cfg.get("content", "").split(",")]
        if "import" not in content_list:
            content_list.append("import")
            put_resp = pve.put("/storage/local", {
                "content": ",".join(content_list),
                "digest": storage_cfg.get("digest", ""),
            })
            if put_resp.get("errors"):
                die(f"Failed to enable 'import' content on local storage: {put_resp}")
            print("  Enabled 'import' content type on local storage.")

        resp = pve.get(f"/nodes/{node}/storage/local/content")
        existing_vols = [item.get("volid", "") for item in resp.get("data", []) if isinstance(item, dict)]
        already_exists = any(f"import/{import_filename}" in v for v in existing_vols)

        if already_exists and force_download:
            print(f"  Force re-download: deleting cached {img_volume_id}...")
            pve.delete(f"/nodes/{node}/storage/local/content/{img_volume_id}")
            time.sleep(2)
            already_exists = False

        if already_exists:
            print(f"  Already exists ({img_volume_id}), skipping.")
        else:
            print(f"  Downloading {cloud_image_filename} via Proxmox API (no SSH needed)...")
            resp = pve.post(f"/nodes/{node}/storage/local/download-url", {
                "url": cloud_image_url,
                "filename": import_filename,
                "content": "import",
            })
            upid = resp.get("data", "")
            if not upid:
                die(f"Failed to trigger image download via API: {resp}")
            pve.wait_for_task(upid, "image download", timeout=900)
            print(f"  Downloaded as {img_volume_id}")
    else:
        print(f"  [dry-run] Would download {cloud_image_url} via API as {img_volume_id}")

    # ── [4] Create build VM ────────────────────
    print(f"[4/9] Creating build VM {vm_id}...")
    net0 = f"virtio,bridge={bridge}"
    if vlan and vlan != "-1":
        net0 += f",tag={vlan}"

    resp = pve.post(f"/nodes/{node}/qemu", {
        "vmid": vm_id,
        "name": f"{template_name}-build",
        "description": f"Ubuntu 24.04 golden image build VM — {profile['name']} — {date.today()}",
        "ostype": "l26",
        "cpu": "host",
        "cores": "2",
        "memory": "2048",
        "agent": "enabled=0",
        "net0": net0,
        "scsihw": "virtio-scsi-single",
        "scsi0": f"{storage}:0,import-from={img_volume_id}",
        "ide2": f"{storage}:cloudinit",
        "serial0": "socket",
        "boot": "order=scsi0",
        "ciuser": ci_user,
        "sshkeys": urllib.parse.quote(ssh_key_pub.strip(), safe=""),
        "ipconfig0": f"ip={build_ip}/24,gw={gateway}",
        "nameserver": nameserver,
    })
    upid = resp.get("data", "")
    if not upid:
        die(f"Failed to create VM: {resp}")
    pve.wait_for_task(upid, "VM creation + disk import", timeout=600)

    # Resize disk
    print(f"[4/9]   Resizing disk to {cfg.get('DISK_SIZE', '20G')}...")
    pve.put(f"/nodes/{node}/qemu/{vm_id}/resize", {
        "disk": "scsi0",
        "size": cfg.get("DISK_SIZE", "20G"),
    })

    # ── [5] Start VM ───────────────────────────
    print("[5/9] Starting build VM...")
    resp = pve.post(f"/nodes/{node}/qemu/{vm_id}/status/start")
    upid = resp.get("data", "")
    if upid:
        pve.wait_for_task(upid, "VM start")

    # ── [6] Wait for SSH ───────────────────────
    print("[6/9] Waiting for SSH access...")
    wait_for_ssh(build_ip, ssh_key_priv, ci_user, timeout=600)

    # ── [7] Install packages ───────────────────
    print("[7/9] Installing packages...")

    # Wait for cloud-init to finish — it runs apt-get in background on first boot.
    # Without this wait, our apt commands clash and fail with a lock error.
    run_remote(build_ip, ssh_key_priv, ci_user,
               "cloud-init status --wait 2>/dev/null || "
               "while fuser /var/lib/dpkg/lock-frontend /var/lib/apt/lists/lock >/dev/null 2>&1; "
               "do echo 'Waiting for apt lock...'; sleep 5; done",
               "Waiting for cloud-init / apt lock to clear")

    # Kernel upgrade first (common)
    if common.get("kernel_upgrade"):
        kernel_pkg = common.get("kernel_package", "linux-image-generic")
        run_remote(build_ip, ssh_key_priv, ci_user,
                   f"apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y {kernel_pkg}",
                   f"Installing {kernel_pkg} (replaces kvm kernel)")
        if common.get("kernel_purge_kvm"):
            run_remote(build_ip, ssh_key_priv, ci_user,
                       "DEBIAN_FRONTEND=noninteractive apt-get purge -y linux-image-kvm* linux-headers-kvm* || true",
                       "Removing kvm kernel")
        run_remote(build_ip, ssh_key_priv, ci_user,
                   "update-grub || true",
                   "Updating GRUB")

    # Common packages
    common_pkgs = " ".join(common.get("packages", []))
    if common_pkgs:
        run_remote(build_ip, ssh_key_priv, ci_user,
                   f"DEBIAN_FRONTEND=noninteractive apt-get install -y {common_pkgs}",
                   f"Installing common packages ({len(common.get('packages', []))} pkgs)")

    # Profile-specific packages
    profile_pkgs = " ".join(profile.get("packages", []))
    if profile_pkgs:
        run_remote(build_ip, ssh_key_priv, ci_user,
                   f"DEBIAN_FRONTEND=noninteractive apt-get install -y {profile_pkgs}",
                   f"Installing {profile['name']} packages")

    # ── [8] Run configuration commands ────────
    print("[8/9] Running configuration commands...")

    # Common commands
    for cmd in common.get("commands", []):
        cmd = cmd.strip()
        if not cmd:
            continue
        # Inject Zabbix server IP if set
        if zabbix_server:
            cmd = f"ZABBIX_SERVER={zabbix_server}\n" + cmd
        short = cmd.splitlines()[0][:60]
        run_remote(build_ip, ssh_key_priv, ci_user, cmd, f"common: {short}...")

    # Profile commands
    for cmd in profile.get("commands", []):
        cmd = cmd.strip()
        if not cmd:
            continue
        short = cmd.splitlines()[0][:60]
        run_remote(build_ip, ssh_key_priv, ci_user, cmd, f"{profile['name']}: {short}...")

    # Common cleanup — run ALL in a single SSH session.
    # Critical: removing SSH host keys (rm /etc/ssh/ssh_host_*) breaks subsequent
    # SSH connections. Joining into one session ensures all commands run before the
    # connection drops.
    cleanup_cmds = [c.strip() for c in common.get("cleanup_commands", []) if c.strip()]
    if cleanup_cmds:
        print("  Cleaning up golden image...")
        combined = "\n".join(cleanup_cmds)
        run_remote(build_ip, ssh_key_priv, ci_user, combined, "cleanup (cloud-init reset, ssh keys, history, tmp)")

    # ── [9] Shutdown + convert to template ────
    print("[9/9] Shutting down and converting to template...")
    resp = pve.post(f"/nodes/{node}/qemu/{vm_id}/status/shutdown")
    upid = resp.get("data", "")
    if upid:
        pve.wait_for_task(upid, "VM shutdown", timeout=120)
    else:
        # Force stop if graceful shutdown fails
        pve.post(f"/nodes/{node}/qemu/{vm_id}/status/stop")
        time.sleep(10)

    # Rename to final template name
    pve.put(f"/nodes/{node}/qemu/{vm_id}/config", {"name": template_name})

    # Convert to template
    resp = pve.post(f"/nodes/{node}/qemu/{vm_id}/template")
    print("  Converted to template.")

    print()
    banner("Golden Image Built Successfully!")
    print(f"  Profile:  {profile['name']}")
    print(f"  Name:     {template_name}")
    print(f"  VM ID:    {vm_id}")
    print(f"  Node:     {node}")
    print()
    print(f"  Set in terraform.tfvars:")
    print(f"    template_vm_id = {vm_id}")
    print("=" * 50)


# ──────────────────────────────────────────────
# CLI
# ──────────────────────────────────────────────
def main():
    parser = argparse.ArgumentParser(
        description="Build Proxmox golden image templates",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  python3 build_golden_image.py --profile kubernetes
  python3 build_golden_image.py --profile generic
  python3 build_golden_image.py --profile kubernetes --dry-run
  python3 build_golden_image.py --profile kubernetes --list-profiles
        """,
    )
    parser.add_argument(
        "--profile",
        choices=["kubernetes", "generic", "docker"],
        help="Golden image profile to build",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Show what would be done without making changes",
    )
    parser.add_argument(
        "--list-profiles",
        action="store_true",
        help="List available profiles and exit",
    )
    parser.add_argument(
        "--force-download",
        action="store_true",
        help="Delete cached cloud image and re-download",
    )
    args = parser.parse_args()

    if args.list_profiles:
        print("Available profiles:")
        for f in sorted(PROFILES_DIR.glob("*.yaml")):
            if f.stem == "common":
                continue
            p = yaml.safe_load(f.read_text())
            print(f"  {f.stem:15} — VM ID: {p.get('vm_id', '?'):5} — {p.get('description', '')}")
        sys.exit(0)

    if not args.profile:
        parser.error("--profile is required. Use --list-profiles to see options.")

    # Load config
    if not ENV_FILE.exists():
        die(f"Config file not found: {ENV_FILE}\nCopy template.env.example to template.env and fill in your values.")
    cfg = load_env(ENV_FILE)

    # Check SSH key
    ssh_key_priv_path = cfg.get("CI_SSH_KEY_FILE", "~/.ssh/id_ed25519")
    ssh_key_priv_path = os.path.expandvars(os.path.expanduser(ssh_key_priv_path))
    ssh_key_pub_path = ssh_key_priv_path + ".pub"

    if not os.path.exists(ssh_key_priv_path):
        die(f"SSH private key not found: {ssh_key_priv_path}\nSet CI_SSH_KEY_FILE in template.env")
    if not os.path.exists(ssh_key_pub_path):
        die(f"SSH public key not found: {ssh_key_pub_path}")

    with open(ssh_key_pub_path) as f:
        ssh_key_pub = f.read().strip()

    # Load profiles
    common = load_profile("common")
    profile = load_profile(args.profile)

    # Skip Zabbix if no server configured
    zabbix_server = cfg.get("ZABBIX_SERVER", "")
    if not zabbix_server:
        print("NOTE: ZABBIX_SERVER not set in template.env — skipping Zabbix agent installation.")
        common["commands"] = [
            cmd for cmd in common.get("commands", [])
            if "zabbix" not in cmd.lower()
        ]

    build(
        cfg=cfg,
        common=common,
        profile=profile,
        ssh_key_pub=ssh_key_pub,
        ssh_key_priv=ssh_key_priv_path,
        dry_run=args.dry_run,
        force_download=args.force_download,
    )


if __name__ == "__main__":
    main()
