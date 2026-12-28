# 04 — VPS Hardening, One-Way Tailscale, AI Harnesses & T3 Code Setup

Once `02-provision-vps.ps1` finishes, you have a brand-new **Ubuntu 24.04 ARM64**
server running in your Home Region with temporary SSH restricted strictly to
your PC's current public IP.

This guide turns it into a locked-down, two-user, always-on **T3 Code command
center** accessible from your Windows PC and phone—with **zero public TCP/UDP
inbound ports** and **one-way Tailscale isolation** so the VPS cannot reach back
into your Windows PC.

---

## 1. Two-User Security Architecture (`ubuntu` vs. `dev`)

Our bootstrap script separates **system administration** from **autonomous AI
coding agents**:

| Linux User | Role | Has `sudo`? | Holds Code & AI Tokens? |
|---|---|---|---|
| **`ubuntu`** | Admin account (OS updates, `tailscale up`, system packages) | Yes | **No** |
| **`dev`** | Daily coding & T3 Code account (Claude Code, `agy`, OpenCode, `gh`, `~/projects`) | **No** | Yes |

**Why this matters:** An autonomous coding agent running as `dev` has full
freedom inside `/home/dev` (`git`, `npm`, `pnpm`, `uv`, tests, builds), *but*
cannot modify `/etc/ssh`, disable `fail2ban`, install rootkits, or run
privileged network commands. Whenever a project needs a system-level `apt`
package (e.g., `sqlite3` or Playwright OS libraries), you SSH in briefly as
`ubuntu` and approve it explicitly.

---

## 2. First Login & Automated Bootstrap

From PowerShell on your Windows PC (replace `<PUBLIC_IP>` with the IP printed by
`02-provision-vps.ps1`, also saved in `~/.oci-dev-vps/state.json`):

```powershell
# 1. Copy the bootstrap script onto the VPS
scp -i "$HOME\.ssh\oci_vps_ed25519" .\scripts\03-bootstrap-vps.sh ubuntu@<PUBLIC_IP>:~/

# 2. SSH in as admin `ubuntu`
ssh -i "$HOME\.ssh\oci_vps_ed25519" ubuntu@<PUBLIC_IP>
```

Once connected inside the VPS, first install `tmux` (the Ubuntu 24.04 Minimal
ARM64 image does not pre-install `tmux`), then run the bootstrap inside **`tmux`**
so a Wi-Fi drop never interrupts installation (if disconnected, SSH back in and
run `tmux attach`):

```bash
sudo cloud-init status --wait || true
sudo apt-get -o DPkg::Lock::Timeout=300 update && sudo apt-get -o DPkg::Lock::Timeout=300 install -y tmux
chmod +x ~/03-bootstrap-vps.sh
tmux new -s bootstrap '~/03-bootstrap-vps.sh; rc=$?; echo "Finished with exit code $rc — press Enter"; read'
```

*(Need Docker later for admin-managed containers? Pass `--with-docker-admin`,
which configures `10m × 3` log rotation before starting Docker and adds ONLY
`ubuntu`—never `dev`, because membership in the `docker` group is equivalent to
root!)*

### What `03-bootstrap-vps.sh` Configures Automatically
1. **First-Boot Safety**: Waits for `cloud-init status --wait` and passes
   `-o DPkg::Lock::Timeout=300` to `apt-get` so first-boot background jobs never
   cause lock failures.
2. **Disk Expansion Check**: Verifies the root filesystem expanded to your full
   150 GB boot volume (`growpart` + `resize2fs`).
3. **8 GB Swapfile + Kernel Tuning**: Idempotently creates `/swapfile`, verifies
   `swapon` and `/etc/fstab` independently, sets `vm.swappiness=10`, and raises
   `fs.inotify.max_user_watches` for Node/TypeScript watchers.
4. **OS Updates + `unattended-upgrades` + Journald Cap**: Enables nightly
   security patches (no automatic reboots) and caps systemd logs at `200M`.
5. **SSH Hardening (`00-hardening.conf` + Live Verification)**: Writes
   `/etc/ssh/sshd_config.d/00-hardening.conf` (first-match-wins over cloud-init
   drop-ins!), reloads SSH, and **asserts via `sudo sshd -T`** that
   `passwordauthentication no` and `permitrootlogin no` actually took effect.
   Also enables `fail2ban`.
6. **Non-Sudo `dev` User + Systemd Lingering + OOM Protection**:
   - Creates `dev` (not in `sudo` or `docker`), copies your SSH public key to
     `/home/dev/.ssh/authorized_keys`, and enables `loginctl enable-linger dev`
     so T3 Code stays alive after logout and starts automatically on boot.
   - Writes an `OOMScoreAdjust=-900` drop-in for `tailscaled.service` **before**
     starting Tailscale (OpenSSH already protects its own listener) and resets
     `/proc/self/oom_score_adj` back to `0` at the top of `dev`'s `.bashrc` and
     `.profile` so runaway builds started over SSH don't inherit `-900`—greatly
     reducing the chance of losing remote access under memory pressure.
7. **Tailscale**: Installs official Linux ARM64 `tailscaled` (Tailscale manages
   its own `iptables` chains dynamically—we intentionally do *not* run
   `netfilter-persistent save` so ephemeral rules are never frozen).
8. **Dev Toolchain & AI Harnesses**:
   - System-wide: `git`, `gh` (GitHub CLI), `build-essential`, `ripgrep`,
     `fd-find`, `tmux`, `htop`, Node.js 22 LTS + `pnpm`.
   - Installed under `/home/dev`: `uv`, **Claude Code**, **Google Antigravity
     CLI (`agy`)**, **OpenCode** (`~/.opencode/bin`), and **T3 Code (`t3`)**.
   - Writes `/home/dev/.config/environment.d/999-dev-path.conf` with literal
     `/home/dev/.local/bin` and `/home/dev/.opencode/bin` paths **before**
     enabling lingering so `systemd` user services (which do *not* read
     `~/.bashrc` or expand `%h` in `environment.d`!) always find `claude`,
     `agy`, `opencode`, `uv`, and `t3`. *(It must be named `999-*` so it sorts
     **after** Ubuntu 24.04's `/usr/lib/environment.d/99-environment.conf`, which
     hardcodes `PATH=...` from `/etc/environment` and would otherwise silently
     clobber `10-*` files!)*

---

## 3. Configure One-Way Tailscale ACL & Connect (Mandatory Before Lockdown!)

### 3.1 Why One-Way ACL + Tagging Matters (Solves Two Huge Risks!)
1. **Stops VPS → PC Access**: Tailscale's default ACL allows *any* device to
   connect to *any other* device. Tagging the VPS as `tag:vps` lets us enforce
   **one-way access**: your PC and phone can reach the VPS, while the VPS
   **cannot initiate connections back to your Windows PC or phone**.
2. **Prevents the 180-Day Key Expiry Lockout**: Standard Tailscale nodes expire
   after 180 days and drop off your tailnet. **Tagged nodes (`tag:vps`) have key
   expiry disabled automatically**—no surprise lockout 6 months from now!

### 3.2 Replace Your Tailscale Policy (One-Time in Tailscale Admin Console)
1. Install **Tailscale** on your **Windows PC** and your **phone** (free personal
   plan covers up to 100 devices).
2. Open [Tailscale Admin Console → Access Controls](https://login.tailscale.com/admin/acls/file).
   > **CRITICAL — Replace the ENTIRE policy file!** Tailscale's modern default
   > policy includes a `"grants"` allow-all block, and `grants` and `acls`
   > **coexist**. If you only append `acls` and leave the default `grants`
   > allow-all block in place, `tag:vps → PC` remains silently **OPEN**!
   >
   > Replace the entire file with the policy below (and replace
   > `you@example.com` inside `"tests"` with your actual Tailscale login identity
   > shown in **Tailscale Admin → Users** — note that if you signed into Tailscale
   > with **GitHub**, your identity is `<github-username>@github`, NOT your email
   > address!):
   ```json
   {
     "tagOwners": {
       "tag:vps": ["autogroup:admin"]
     },
     "acls": [
       // Your personal devices (PC, phone) can reach your own devices AND tag:vps.
       // tag:vps is NOT in autogroup:member, so the VPS CANNOT initiate traffic to your PC!
       {
         "action": "accept",
         "src": ["autogroup:member"],
         "dst": ["autogroup:self:*", "tag:vps:*"]
       }
     ],
     "ssh": [
       {
         "action": "accept",
         "src": ["autogroup:member"],
         "dst": ["tag:vps"],
         "users": ["ubuntu", "dev"]
       }
     ],
     "tests": [
       {
         "src": "you@example.com",
         "accept": ["tag:vps:22", "tag:vps:3000"]
       },
       {
         "src": "tag:vps",
         "deny": [
           "you@example.com:22",
           "you@example.com:445",
           "you@example.com:3389",
           "you@example.com:8080"
         ]
       }
     ]
   }
   ```
   *(Note: If you later want `check` mode on `ubuntu` admin SSH for extra browser
   re-approval, add a separate SSH rule for `ubuntu`—just keep `dev` on `accept`
   or pass `-Force` to the lockdown script after verifying interactively.)*
3. *(Optional, only if you want Method B phone HTTPS previews in §6)* While in
   the Tailscale Admin Console, go to **DNS → Enable HTTPS Certificates**.

### 3.3 Bring Up Tailscale on the VPS (as `ubuntu`)
Still inside your `ubuntu` SSH session on the VPS:

```bash
# Connect Tailscale with tag:vps (auto-disables 180-day key expiry!)
sudo tailscale up --ssh --hostname=oci-dev-vps --advertise-tags=tag:vps
```

*(We intentionally do **not** run `tailscale set --operator=dev`: granting
operator access gives `dev` write access to the root `tailscaled` daemon API,
which would undermine the non-sudo boundary between `dev` and `ubuntu`.)*

Open the printed URL in your Windows browser and approve the node. Confirm in
Tailscale Admin Console that `oci-dev-vps` shows tag `tag:vps` and **Key expiry:
Disabled**.

**Verify BOTH directions** before proceeding:
1. From a **new** Windows PowerShell window, confirm PC → VPS works for **both** users:
   ```powershell
   ssh ubuntu@oci-dev-vps "whoami"
   ssh dev@oci-dev-vps "whoami"
   ```
2. From inside the VPS (`ubuntu` or `dev`), confirm **VPS → PC is blocked**
   (replace `<YOUR_PC_TAILSCALE_IP>` with your PC's `100.x.y.z` IP from
   `tailscale ip -4` on Windows). Ubuntu 24.04 Minimal does not pre-install
   `iputils-ping`, so test TCP ports directly with Python—every port should
   print `BLOCKED (TimeoutError)`:
   ```bash
   python3 -c '
   import socket
   for port in (445, 3389, 135):
       s = socket.socket()
       s.settimeout(2)
       try:
           s.connect(("<YOUR_PC_TAILSCALE_IP>", port))
           print(f"PORT {port}: OPEN (ACL NOT BLOCKING!)")
       except TimeoutError:
           print(f"PORT {port}: BLOCKED (TimeoutError)")
       except Exception as e:
           print(f"PORT {port}: {type(e).__name__}: {e}")
       finally:
           s.close()
   '
   ```
   *(If you have `ping` installed, regular ICMP `ping -c 2 -W 2 <YOUR_PC_TAILSCALE_IP>`
   should also show 100% packet loss—unlike `tailscale ping`, which tests
   control-plane reachability.)*

---

## 4. Authenticate Harnesses & Start T3 Code (Directly as `dev`)

> **Important:** SSH **directly** as `dev` (`ssh dev@oci-dev-vps`) rather than
> using `sudo -u dev` from `ubuntu`. Direct SSH starts a proper `systemd --user`
> session (`XDG_RUNTIME_DIR` / D-Bus), which `t3 up` requires to install its
> background service!

From Windows PowerShell:

```powershell
ssh dev@oci-dev-vps
```

Inside that `dev` shell on the VPS:

### 4.1 Authenticate Git & GitHub (Private Repos)
```bash
git config --global user.name "Your Name"
git config --global user.email "your-github-email@users.noreply.github.com"
git config --global init.defaultBranch main
git config --global pull.rebase false

gh auth login
gh auth setup-git
```

### 4.2 Authenticate Your 3 AI Coding Harnesses
Every tool supports headless browser-URL sign-in (copy the printed URL into
your Windows browser and approve):

```bash
# 1. Claude Code (Anthropic Claude Pro $20 sub)
claude auth login

# 2. Google Antigravity CLI (Google AI Pro $20 sub)
agy login

# 3. OpenCode (OpenCode Go $10 sub)
opencode auth login
```

### 4.3 Start T3 Code Headless Daemon & Enable Mobile Notifications
```bash
# Give this server a clear name across your desktop & mobile apps
t3 environment name "OCI Dev VPS"

# Set up T3 Connect + install persistent systemd user service
t3 up --connect --headless

# Enable mobile push notifications & Live Activities (no "on" argument!)
t3 connect publish

# Verify service, remote connectivity, AND that systemd --user itself sees all 3 harnesses
t3 status
t3 connect status
t3 service status
systemctl --user show-environment | grep ^PATH
which claude agy opencode
```

Confirm the `systemctl --user show-environment | grep ^PATH` output begins with
`/home/dev/.local/bin:/home/dev/.opencode/bin:...` (that proves T3's background
service—not just your login shell—can launch `claude`, `agy`, and `opencode`).

*(Alternative if you prefer not to sign into your T3 account directly on the VPS:
run `t3 connect --for you@example.com` and approve the join request from your
already-signed-in PC or phone!)*

### 4.4 Optional One-Time T3 OOM Protection (Before Running Any Agents)
`03-bootstrap-vps.sh` already applies `OOMScoreAdjust=-900` to
`tailscaled.service` (while OpenSSH protects its own listener and `dev` shells
reset to `0`), which helps keep remote recovery access alive under heavy memory
pressure. If you also want T3's own daemon protected from the Linux OOM killer,
`t3 service protect` must run as `dev` and calls `sudo` internally to lower
`user@<uid>.service`. Do this **once right now before starting any agents**,
using a temporary sudoers file that you delete immediately:

1. **As `ubuntu`**, grant temporary `sudo` to `dev`:
   ```bash
   echo 'dev ALL=(ALL) NOPASSWD: ALL' | sudo tee /etc/sudoers.d/99-temp-t3-protect >/dev/null
   sudo chmod 440 /etc/sudoers.d/99-temp-t3-protect
   ```
2. **As `dev`** (in your direct `ssh dev@oci-dev-vps` session), apply protection and restart the service so `OOM score: -900` takes effect immediately:
   ```bash
   t3 service protect --yes
   t3 service restart
   t3 service status
   ```
   Confirm `t3 service status` reports `Memory protection: on` and `OOM score: -900`.
3. **Immediately as `ubuntu`**, revoke the temporary grant and verify `dev` has zero `sudo`:
   ```bash
   sudo rm -f /etc/sudoers.d/99-temp-t3-protect
   if sudo -u dev sudo -n true 2>/dev/null; then echo "[ERROR] dev still has sudo!"; else echo "[OK] dev sudo revoked"; fi
   ```

### 4.5 Verify Providers in T3 Code (Important Antigravity Note!)
Open the **T3 Code** app on your PC or phone, select **`OCI Dev VPS`**, and open
**Settings → Providers**:
- **Claude** and **OpenCode** should already show as signed in (they read the
  sessions created by `claude auth login` and `opencode auth login`).
- **Antigravity (`agy`)**: T3 Code launches `agy acp` with its own isolated
  `--app-data-dir` (separate from `~/.gemini/antigravity-cli/` where terminal
  `agy login` stores tokens). Even when `agy` works over SSH, T3 Code will show
  Antigravity as **`Not signed in`** until you click **Sign in** right inside
  **T3 Code → Settings → Providers → Antigravity**!

### 4.6 Optional: Zero-Bloat Remote HTTP MCP (`Context7`) Across All 3 Harnesses
If you want live library docs across Claude, Antigravity, and OpenCode without
installing heavy local MCP daemons on the VPS, you can add a remote HTTP MCP
like [Context7](https://context7.com) as `dev`:

```bash
# 1. Claude Code
claude mcp add --transport http --scope user context7 https://mcp.context7.com/mcp

# 2. Antigravity (T3 Code automatically picks this up into its isolated ACP config!)
agy mcp add --type http context7 https://mcp.context7.com/mcp
```
For **OpenCode**, add the remote server to `~/.config/opencode/opencode.json`:
```json
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "context7": {
      "type": "remote",
      "url": "https://mcp.context7.com/mcp",
      "enabled": true
    }
  }
}
```
Finally, send a quick `"reply with pong"` test thread on **`OCI Dev VPS`** for
**Claude**, **Antigravity**, and **OpenCode** to confirm all three work end to end!

---

## 5. Close Public Port 22 (Zero Public TCP/UDP Inbound Ports!)

From Windows PowerShell (the script **automatically verifies live Tailscale SSH
for both `ubuntu` and `dev`** before removing port 22 so you cannot lock
yourself out):

```powershell
.\scripts\04-lockdown-public-ssh.ps1
```

### What This Achieves
- Removes public TCP port `22` from OCI's Security List (leaving only ICMP Type
  3 Code 4 for Path MTU Discovery—**zero open public TCP/UDP ports**).
- Automated internet port scanners and SSH brute-force bots see a black hole.
- **Tailscale** and **T3 Connect** both work via *outbound* encrypted
  connections, so your PC and mobile app keep working seamlessly.
- **Break-glass recovery** (if Tailscale ever breaks or loses auth):
  1. From Windows PowerShell: `.\scripts\04-lockdown-public-ssh.ps1 -ReopenMyIp`
  2. SSH via public IP: `ssh -i "$HOME\.ssh\oci_vps_ed25519" ubuntu@<PUBLIC_IP>`
  3. Re-authenticate Tailscale: `sudo tailscale up --force-reauth --ssh --hostname=oci-dev-vps --advertise-tags=tag:vps`
  4. Re-lock: `.\scripts\04-lockdown-public-ssh.ps1`
  *(Note: OCI's browser Serial Console requires a Linux password login, which
  the `ubuntu` user does not have by default—so `-ReopenMyIp` is your primary
  break-glass path.)*

---

## 6. How to Preview Web Apps (`localhost:3000`) From PC or Phone

When an agent starts a dev server on the VPS (e.g., Next.js / Vite on port `3000`
or `5173`):

### Method A: SSH Port Forward (Default / Recommended for Windows PC)
Requires zero admin privileges on the VPS and zero app config changes—works
with Vite, Next.js, OAuth `localhost` callbacks, and everything else out of the
box. From Windows PowerShell:

```powershell
ssh -N -L 3000:127.0.0.1:3000 dev@oci-dev-vps
```

Open `http://localhost:3000` in your Windows browser.

### Method B: Tailscale Serve via Admin `ubuntu` (Private HTTPS on PC & Phone)
If you want to preview a dev server from your **phone browser** over private
HTTPS (requires **DNS → Enable HTTPS Certificates** in Tailscale Admin Console),
run `tailscale serve` from your **`ubuntu` admin session** (keeping `dev`
isolated from `tailscaled`):

```bash
# Run as `ubuntu` (proxying port 3000 on localhost where `dev`'s server listens)
sudo tailscale serve --bg 3000
```

Open `https://oci-dev-vps.<your-tailnet>.ts.net` on your **phone** or **PC**
browser (while Tailscale is on). Turn it off when done:
`sudo tailscale serve reset`.

> **Vite / React / SvelteKit Gotcha:** Modern Vite rejects requests from unknown
> hostnames (`Blocked request. This host is not allowed`). In `vite.config.ts`,
> add your Tailscale domain (or `allowedHosts: [".ts.net"]`) under `server`:
> ```ts
> server: { allowedHosts: [".ts.net"] }
> ```

---

## 7. Cloning Your Private GitHub Repos

SSH as `dev` (`ssh dev@oci-dev-vps`) and clone under `~/projects`:

```bash
cd ~/projects
gh repo clone <your-username>/<repo-name>
```

…or clone and register projects directly from the T3 Code UI while connected to
**`OCI Dev VPS`**.

Next steps:
- Migrate your existing Windows rules, skills, keybindings, themes, and MCP setups cleanly with [06-windows-to-vps-migration.md](06-windows-to-vps-migration.md).
- Read [05-operations-and-recovery.md](05-operations-and-recovery.md) for day-2 operations, backups, troubleshooting, and clean teardown.
