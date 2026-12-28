# 05 — Security, Day-2 Operations, Disaster Recovery & Teardown

Getting a VPS running takes an hour. Keeping it **secure, fast, free, and
impossible to lose work on** over the next year comes down to a handful of
simple habits.

---

## 1. Containing AI Agent Blast Radius

With our two-user + one-way Tailscale architecture (`dev` has no `sudo`,
`tag:vps` cannot reach your PC), your Windows PC and Linux OS are well isolated.
What remains exposed to an autonomous agent is **your GitHub repos and AI
subscription sessions**—protect them too:

1. **Protect `main` on GitHub**:
   On every important private repo (GitHub → Settings → Rules / Branches):
   - Block force-pushes to `main`.
   - Block branch deletion on `main`.
   - Let agents work on feature branches / worktrees (T3 Code defaults to
     worktrees) and merge via PRs.
2. **Keep Cloud & Production Secrets Off the Dev VPS (`.env` Hygiene)**:
   - **Never copy `~/.oci` onto the VPS**—OCI CLI credentials stay strictly on
     your Windows PC so no agent can touch your Oracle Cloud quotas or billing.
   - Autonomous agents running as `dev` can read `.env` files inside `~/projects`.
     Put only **dev/sandbox/test keys** in `.env` files on this VPS—keep Stripe
     live keys, production database passwords, and cloud admin keys off it.
3. **Never Add `dev` to `sudo` or `docker`**:
   - Being in the `docker` group is equivalent to full `root` access on Linux.
   - Keep `ubuntu` for OS-level admin (`apt`, `tailscale`, `systemctl`) and
     `dev` strictly non-privileged for T3 Code and coding agents.
4. **Keep `dev` Isolated From Tailscale Control & Never Enable Funnel**:
   - Do **not** run `tailscale set --operator=dev` (operator access grants write
     control over the root `tailscaled` daemon API).
   - Do **not** grant `nodeAttrs` `funnel` to `tag:vps` in your Tailscale ACL,
     guaranteeing nothing on the VPS can publish a port to the public internet.
5. **Docker & Firewall (`0.0.0.0` Bypass Gotcha — If You Use `--with-docker-admin`)**:
   - By default, `docker run -p 3000:3000` (or Compose `ports: ["3000:3000"]`)
     binds `0.0.0.0` and edits `iptables` directly, bypassing host firewalls like
     `ufw`.
   - **On OCI**, your external **OCI Security List** sits *outside* the VM and
     blocks all public inbound TCP/UDP ports after lockdown anyway, so Docker
     cannot expose ports to the public internet.
   - **Still bind explicitly to loopback** (`-p 127.0.0.1:3000:3000` or
     `"127.0.0.1:3000:3000"` in `compose.yaml`), especially if you ever reuse
     `03-bootstrap-vps.sh` on a non-OCI VPS! *(Note: setting `"ip": "127.0.0.1"`
     in `/etc/docker/daemon.json` only affects the default bridge network—Docker
     Compose creates user-defined networks that ignore `"ip"` unless you bind
     `127.0.0.1` explicitly or configure `default-network-opts`.)*

---

## 2. Keeping Disk & RAM Healthy (150–200 GB Cap)

Coding agents + T3 Code git worktrees + JavaScript/Python caches eat disk space
silently.

### Quick Health Check Command (Run as `dev`)
```bash
df -h / && free -h && du -sh ~/projects/* ~/.t3 ~/.cache 2>/dev/null | sort -hr | head -n 15
```

### Common Space Hogs & Safe Cleanup
| Culprit | Check Size | Safe Cleanup |
|---|---|---|
| **Old T3 Code worktrees** | `du -sh ~/.t3/worktrees` | Archive/delete finished threads in T3 Code, then run `git worktree prune` inside repos. |
| **npm / pnpm / uv caches** | `du -sh ~/.npm ~/.local/share/pnpm ~/.cache/uv` | `pnpm store prune`, `npm cache clean --force`, `uv cache prune` |
| **Docker images (if admin-installed)** | `docker system df` *(as `ubuntu`)* | `docker system prune -af --volumes` *(only if no needed volumes)* |
| **Systemd journal logs** | `journalctl --disk-usage` | Already capped at `200M` by `03-bootstrap-vps.sh`. |
| **Old `node_modules` / `.venv`** | `find ~/projects -name node_modules -maxdepth 3 -type d` | Remove unused dependency folders; `pnpm install` / `uv sync` restores them quickly. |

### RAM & Concurrency Guide
- **2 OCPU / 12 GB RAM (+ 8 GB swap, default)**: Great for 1–3 parallel coding
  agents and 1 active build/dev server at a time.
- **4 OCPU / 24 GB RAM (+ 8 GB swap, optional month-long PAYG probe)**: Comfortable for
  3–5 parallel coding agents + multiple builds/dev servers.

---

## 3. "Cattle, Not a Pet" — Backup & 10-Minute Recovery Plan

Assume that on any random Tuesday, Oracle *could* lose a host or suspend a
tenancy. If you follow these three rules, losing the VPS costs you **zero code**
and **~10 minutes to rebuild**:

1. **Push early, push often**:
   Push feature branches to private GitHub repos at the end of every session.
   Never leave days of unpushed work sitting only on the VPS.
2. **Keep your setup scripts in Git**:
   This `oracle-free-vps/` repository reproduces the server from scratch. Whenever
   you permanently add a new toolchain (Go, Rust, etc.), add it to
   `scripts/03-bootstrap-vps.sh`.
3. **No irreplaceable databases on the VPS**:
   Keep local SQLite/Postgres data strictly disposable/seedable from migrations.

### Optional: Config-Only Dotfiles Backup (No Secrets!)
If you want to back up non-secret preferences (`CLAUDE.md`, custom skills/rules,
shell aliases), keep them in a private `dotfiles` repo and symlink them on
bootstrap. **Never commit OAuth token files or API keys to Git.**

### Plan B: Paid Fallback Providers (If Oracle Ever Suspends or Runs Out)
Because `scripts/03-bootstrap-vps.sh` targets plain **Ubuntu 24.04 + Tailscale +
T3 Code** (nothing OCI-specific), you can migrate to a paid VPS in ~10 minutes
if Oracle ever disappoints:
- **Netcup** (Europe, ~€15–€31/mo): Strongest late-2026 reputation for 24/7
  coding agents without aggressive CPU throttling (higher latency from Brazil,
  ~180–220 ms, which is fine for T3 Code / SSH agents).
- **Contabo** (~€15/mo for 24 GB RAM): Cheapest RAM per dollar, works for T3
  Code stacks, *but* known for noisy neighbors / overcommitted CPU.
- **Avoid Hostinger for 24/7 agents:** Requires 24-month upfront payment for
  headline pricing and throttles CPU under sustained continuous load.
- *(Note: On non-OCI providers without an external Security List, enable `ufw`
  default-deny inbound—allowing only `tailscale0`—and strictly bind any Docker
  ports to `127.0.0.1`!)*

---

## 4. Routine Monthly Maintenance Cheatsheet

**As `dev` (`ssh dev@oci-dev-vps`):**
```bash
t3 update
claude update || true
```

**As `ubuntu` (`ssh ubuntu@oci-dev-vps`):**
```bash
sudo apt update && sudo apt upgrade -y && sudo apt autoremove -y
[ -f /var/run/reboot-required ] && echo "Reboot recommended: run 'sudo reboot'"
```
*(After `sudo reboot`, Tailscale and `dev`'s T3 Code background service come back
online automatically within ~60 seconds thanks to `loginctl enable-linger dev`.)*

**From Windows PowerShell (30 seconds once a month):**
```powershell
.\scripts\check-cost.ps1
```
Also glance at **OCI Console → Billing & Cost Management → Cost Analysis** to
confirm `0.00` net cost.

---

## 5. Troubleshooting Quick Reference

| Symptom | Likely Cause | Fix |
|---|---|---|
| **T3 Mobile app shows VPS offline** | Service stopped or VM rebooting | `ssh dev@oci-dev-vps` → `t3 status` → `t3 service restart` → `t3 connect status`. |
| **SSH over Tailscale hangs** | Tailscale disconnected, re-auth needed, or VM stopped | Check VM state from Windows: `oci compute instance list --compartment-id <COMP_OCID> --output table`. If running but Tailscale broke, run `.\scripts\04-lockdown-public-ssh.ps1 -ReopenMyIp`, SSH as `ubuntu@<PUBLIC_IP>`, run `sudo tailscale up --force-reauth --ssh --hostname=oci-dev-vps --advertise-tags=tag:vps`, then re-lock! |
| **One AI harness missing in T3 Code** | `systemd --user` didn't pick up `/home/dev/.local/bin` or `/home/dev/.opencode/bin` | As `dev`, run `systemctl --user show-environment \| grep ^PATH`. If those folders are missing (or show literal `%h`), run `systemctl --user set-environment "PATH=/home/dev/.local/bin:/home/dev/.opencode/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" && t3 service restart` (and verify `/home/dev/.config/environment.d/999-dev-path.conf` exists and sorts after `99-environment.conf`). |
| **Antigravity shows `Not signed in` in T3 Code (works over SSH)** | T3 Code runs `agy acp` with an isolated `--app-data-dir`, separate from `~/.gemini/antigravity-cli/` | Open **T3 Code → Settings → Providers → Antigravity** (with `OCI Dev VPS` selected) and click **Sign in**. |
| **Windows Tailscale stuck in `Switching...` / `Out of sync` after reboot or power outage** | Windows booted faster than the router/DNS and the Tailscale client stalled in `NoState` | Open the Tailscale Windows app → **Troubleshoot → Reset options → Restart**, then flip the connection toggle ON. |
| **Agent fails with OAuth / 401 error** | Subscription token expired | `ssh dev@oci-dev-vps` and re-run `claude auth login`, `agy login`, or `opencode auth login` (or click **Sign in** inside T3 Code for Antigravity). |
| **`git push` fails with permission denied** | `gh` token expired | As `dev`: `gh auth login && gh auth setup-git`. |
| **Vite says "Blocked request. This host is not allowed"** | Vite host check blocking `.ts.net` | Add `server: { allowedHosts: [".ts.net"] }` in `vite.config.ts` (or use SSH port forward `ssh -N -L 5173:127.0.0.1:5173 dev@oci-dev-vps`). |
| **Budget email alert fires (> $0.00)** | Non-zero SKU, VPU > 10, orphaned volume, or monthly 1,500 OCPU-h A1 pool exhausted | Run `.\scripts\check-cost.ps1` (check BOTH spend and cumulative A1 hours) and open **OCI Console → Cost Analysis** grouped by **SKU** and **Region**. If the monthly A1 free pool is already exhausted, resizing to `2/12` will still bill ~$0.91/day—follow the full `STOP → resize to 2/12 → re-lock quota → START on the 1st (UTC)` recovery sequence in [02-zero-cost-guardrails.md](02-zero-cost-guardrails.md). |

---

## 6. Clean Teardown (How to Delete Everything Completely)

If you ever decide to stop using Oracle Cloud or want a clean slate—**without
leaving orphaned billable volumes behind**—follow these steps in order:

1. **Push all code to GitHub** from every repo in `/home/dev/projects`!
   *(Verify with `git status` inside each repo—terminating via CLI permanently
   deletes the boot volume by default!)*
2. **Disconnect T3 Connect & Tailscale** cleanly (optional but tidy):
   - As `dev`: `t3 connect unlink && t3 service uninstall`
   - As `ubuntu`: `sudo tailscale logout`
3. **Terminate the VM via OCI CLI** (from Windows PowerShell — loads OCIDs from
   `~/.oci-dev-vps/state.json`):
   ```powershell
   $s = Get-Content "$HOME\.oci-dev-vps\state.json" -Raw | ConvertFrom-Json

   # --preserve-boot-volume false permanently deletes the 150 GB boot volume (CLI default, stated explicitly for clarity)
   oci compute instance terminate --instance-id $s.instanceOcid --preserve-boot-volume false --force --wait-for-state TERMINATED
   ```
4. **Verify ZERO leftover Boot or Block Volumes** (prevents surprise storage charges!):
   ```powershell
   oci bv boot-volume list --compartment-id $s.compartmentOcid --availability-domain (oci iam availability-domain list --compartment-id $s.tenancyOcid --query "data[0].name" --raw-output) --output table
   oci bv volume list --compartment-id $s.compartmentOcid --output table
   ```
   Confirm both tables are empty (or only `TERMINATED`).
5. **Remove Networking (Optional — VCN/Subnet/IGW are Always Free even if kept)**:
   ```powershell
   oci network subnet delete --subnet-id $s.subnetOcid --force --wait-for-state TERMINATED
   oci network route-table update --rt-id $s.routeTableOcid --route-rules "[]" --force
   oci network internet-gateway delete --ig-id $s.igwOcid --force --wait-for-state TERMINATED
   oci network security-list delete --security-list-id $s.securityListOcid --force --wait-for-state TERMINATED
   oci network route-table delete --rt-id $s.routeTableOcid --force --wait-for-state TERMINATED
   oci network vcn delete --vcn-id $s.vcnOcid --force --wait-for-state TERMINATED
   ```
6. **Keep your Tenancy, Quotas & `$1` Budget active** even after teardown!
   - Quotas and Budgets cost `$0` and keep protecting your PAYG tenancy forever.
   - **NEVER delete your OCI Tenancy!** In some countries (for example, Brazil),
     new OCI signups have tightened requirements (such as requiring a business
     tax ID / CNPJ instead of a personal ID), and Oracle commonly blocks creating
     a new account with the same identity/card after a tenancy is deleted. Always
     terminate **only the VM/volumes**, not the tenancy itself.
