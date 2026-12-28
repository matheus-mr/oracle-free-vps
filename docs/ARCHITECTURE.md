# Technical Architecture & Live-Verified Reference

This document holds the deeper technical details, security boundaries, script
inventory, and platform quirks behind **`oracle-free-vps`**. For the
beginner-friendly overview, start at [README.md](../README.md).

---

## 1. System & Network Architecture

```text
  [ Your Windows PC ]    [ Your Phone (T3 Mobile) ]
          │                          │
          │ 1. T3 Connect (outbound encrypted relay)
          │ 2. Tailscale VPN (ONE-WAY: PC/Phone ──▶ tag:vps ONLY!)
          ▼                          ▼
┌──────────────────────────────────────────────────────────┐
│ Oracle Cloud Infrastructure (Your Home Region)           │
│  ┌────────────────────────────────────────────────────┐  │
│  │ Cost Guardrails (OCI Control Plane — API Level)    │  │
│  │  • Compartment Quota: ONLY A1 Flex + 200GB + 5 bk  │  │
│  │  • Zeroed: paid compute, DB, LB, FS, OKE, Res IP   │  │
│  │  • $1/mo Budget + Daily Alerts (1% / 100%)         │  │
│  └────────────────────────────────────────────────────┘  │
│  ┌────────────────────────────────────────────────────┐  │
│  │ VCN (10.0.0.0/16) ─▶ Public Subnet (10.0.1.0/24)   │  │
│  │  • Security List: ZERO open public TCP/UDP ports   │  │
│  │    (after lockdown; ICMP Type 3 Code 4 kept)       │  │
│  │  ┌──────────────────────────────────────────────┐  │  │
│  │  │ VM.Standard.A1.Flex (Ubuntu 24.04 ARM64)     │  │  │
│  │  │ 2 OCPU / 12 GB RAM (opt-in 4/24) / 150 GB    │  │  │
│  │  │ + 8 GB Swap  •  Tailscale tag:vps (no exp.)  │  │  │
│  │  │                                              │  │  │
│  │  │  Admin `ubuntu` (sudo): OS updates, Tailscale│  │  │
│  │  │  Agent `dev` (NO sudo, NO docker):           │  │  │
│  │  │   • T3 Code systemd daemon (OOM -900)        │  │  │
│  │  │   • Claude Code  • Antigravity (`agy`)       │  │  │
│  │  │   • OpenCode     • GitHub CLI (`gh`)         │  │  │
│  │  │   • ~/projects (private GitHub repos)        │  │  │
│  │  └──────────────────────────────────────────────┘  │  │
│  └────────────────────────────────────────────────────┘  │
└──────────────────────────────────────────────────────────┘
```

---

## 2. Security Boundaries & Privilege Isolation

### 2.1 Two-User Linux Model (`ubuntu` vs. `dev`)
- **`ubuntu` (Admin, has `sudo`)**: Used exclusively for `apt` upgrades,
  `tailscale up`, `tailscale serve`, and system maintenance. Holds zero project
  code, zero GitHub tokens, and zero AI subscriptions.
- **`dev` (Agent User, NO `sudo`, NO `docker`)**: Owns `/home/dev/projects`,
  runs the `t3` `systemd --user` service (with `loginctl enable-linger dev`),
  and holds `claude`, `agy`, `opencode`, and `gh` sessions.
- **Symlink-safe re-runs**: Inside `scripts/03-bootstrap-vps.sh`, every write
  inside `/home/dev` runs via `sudo -u dev -H` (never as `root`), preventing a
  compromised agent from planting symlinks to `/etc/shadow` ahead of a future
  admin re-run.
- **No Tailscale `--operator=dev`**: Granting Tailscale operator status gives
  write access to the root `tailscaled` daemon API (which can reconfigure SSH or
  disconnect Tailscale after port 22 is closed). We keep all Tailscale control
  strictly under `ubuntu`.
- **No `~/.oci` on the VPS**: OCI API keys stay strictly on the user's Windows
  host so no coding agent can touch OCI quotas, billing, or instances.

### 2.2 One-Way Tailscale ACL (`tag:vps`)
- Standard Tailscale policies ship with an allow-all `grants` block that lets
  every peer reach every other peer—meaning a compromised VPS could probe SMB
  (`445`), RDP (`3389`), or local dev servers on your Windows PC.
- We replace the **entire** Tailscale policy (removing the default `grants`
  block) so `autogroup:member` can reach `autogroup:self:*` and `tag:vps:*`,
  while `tag:vps` has **no** rule allowing outbound initiation to
  `autogroup:member`.
- Tagging the VPS with `tag:vps` also **disables Tailscale's 180-day key
  expiry** automatically, preventing silent lockouts once public port 22 is
  removed.

### 2.3 OOM-Killer Priority Hierarchy
To prevent runaway agent builds (`pnpm build`, Rust/TypeScript compiles) from
killing remote access or the T3 Code control plane:
1. **`tailscaled.service` (`OOMScoreAdjust=-900`)**: Written *before*
   `tailscaled` starts so it takes effect immediately.
2. **OpenSSH (`sshd`)**: Protects its own listener natively; no drop-in is added
   to `ssh.service` (which would leak `-900` into child shells).
3. **`dev` interactive & non-interactive shells (`0`)**: `scripts/03-bootstrap-vps.sh`
   prepends `echo 0 > /proc/self/oom_score_adj 2>/dev/null || true` at the very
   top of `/home/dev/.bashrc` (above Ubuntu's non-interactive early return) and
   `/home/dev/.profile` so child builds launched over Tailscale SSH do not
   inherit `tailscaled`'s `-900` score.
4. **T3 Code daemon (`OOM score: -900`, optional)**: Applied once before running
   agents via the temporary-sudo `t3 service protect --yes && t3 service restart`
   procedure in [04-vps-setup-and-t3code.md](04-vps-setup-and-t3code.md) §4.4,
   after which temporary `sudo` is immediately removed and verified gone.

---

## 3. Five-Layer Zero-Cost Defense

1. **OCI Compartment Quotas (`01-setup-cost-guardrails.ps1`)**: Zeroes
   `compute-core`, `compute-memory`, `block-storage`, `database`,
   `load-balancer`, `filesystem`, `container-engine`, and
   `vcn/reserved-public-ip-count` across the tenancy, whitelisting ONLY Ampere
   A1 (`standard-a1-core-count`, `standard-a1-core-regional-count`,
   `standard-a1-memory-count`, `standard-a1-memory-regional-count`),
   `total-storage-gb <= 200`, and `backup-count <= 5` strictly in the detected
   Home Region.
2. **$1 Monthly Budget + Daily Alerts (`01-setup-cost-guardrails.ps1`)**:
   Triggers at `1%` actual (`$0.01`) and `100%` forecasted (`$1.00`), evaluated
   by OCI every 24 hours.
3. **Pre-Launch Guardrail Gate (`02-provision-vps.ps1`)**: Refuses to launch any
   VM unless the Quota, Budget, and both Alert Rules are verified `ACTIVE`.
4. **Local State Outside Git (`~/.oci-dev-vps/state.json`)**: Keeps OCIDs and
   IPs out of git repos and safe across worktree deletions.
5. **UTC Cost & Usage Verification (`check-cost.ps1`)**: Queries OCI's Usage API
   strictly in UTC (preventing timezone rollover bugs that skip day 1 of the
   month) and prints both computed spend and cumulative A1 OCPU-hours / GB-hours.

---

## 4. Automation Scripts Reference

All scripts are PowerShell 5.1 & 7+ compatible (using temp UTF-8-no-BOM JSON
files instead of fragile inline JSON quoting, and separate stdout/stderr capture
so `oci --wait-for-state` progress lines never trigger `NativeCommandError`).

| Script | Where It Runs | Purpose |
|---|---|---|
| [scripts/_oci-common.ps1](../scripts/_oci-common.ps1) | Windows (shared) | Safe `oci` runner, structured `ServiceError` parser, OCI CLI 3.x budget path detector, `~/.oci-dev-vps/state.json` helpers. |
| [scripts/01-setup-cost-guardrails.ps1](../scripts/01-setup-cost-guardrails.ps1) | Windows (OCI CLI) | Verifies Home Region, creates `dev-vps` compartment, applies tenancy-wide Compartment Quotas (both AD & regional A1 statements), and creates `$1` Budget + 2 email alert rules. |
| [scripts/02-provision-vps.ps1](../scripts/02-provision-vps.ps1) | Windows (OCI CLI) | Verifies active guardrails, generates Ed25519 SSH key, creates VCN/Subnet/IGW/Route Table/Security List (locked to your current IP), prevents duplicates (including `STOPPED` VMs), launches `VM.Standard.A1.Flex` (Ubuntu 24.04 Minimal ARM64) with structured capacity/429/502–504 retry + re-check logic, polls until `RUNNING`, and waits for TCP 22. |
| [scripts/03-bootstrap-vps.sh](../scripts/03-bootstrap-vps.sh) | On the VPS (`ubuntu`) | Waits for `cloud-init`, expands root disk, creates 8 GB swap, enables unattended upgrades + 200M journald cap, hardens SSH (`00-hardening.conf` + `sshd -T` verification) + `fail2ban`, creates non-sudo `dev` user + `999-dev-path.conf` + linger + OOM tuning, installs Tailscale, GitHub CLI, Node 22 + pnpm, `uv`, Claude Code, Antigravity CLI (`agy`), OpenCode, and T3 Code. |
| [scripts/04-lockdown-public-ssh.ps1](../scripts/04-lockdown-public-ssh.ps1) | Windows (OCI CLI) | Pre-checks live Tailscale SSH for both `ubuntu` and `dev` (15s timeout), then removes public TCP port 22 from the Security List. Includes `-ReopenMyIp` break-glass toggle. |
| [scripts/05-export-portable-configs.ps1](../scripts/05-export-portable-configs.ps1) | Windows | Exports OS-portable configs (`ready-to-apply/` vs. `review-before-apply/`), excludes credentials/DBs/binaries/`.ps1`, scans for Windows paths and inline secrets (redacted), and packs `portable-configs.tar.gz`. |
| [scripts/resize-vps.ps1](../scripts/resize-vps.ps1) | Windows (OCI CLI) | Safely resizes `VM.Standard.A1.Flex` (`1/6`, `2/12`, `4/24`) without PowerShell JSON quoting bugs. |
| [scripts/check-cost.ps1](../scripts/check-cost.ps1) | Windows (OCI CLI) | UTC-safe month-to-date cost report + cumulative Ampere A1 OCPU-h / GB-h tracker. |

---

## 5. Live-Verified Platform Quirks Documented & Handled

Every item below was encountered and resolved during live end-to-end deployment
and is already handled by our scripts and docs:

1. **OCI CLI 3.99.1 `budgets --help` exits with code 2 on stderr:** Valid nested
   paths (`oci budgets budget budget` and `oci budgets budget alert-rule`) return
   exit code `2` and print help text to `stderr` when probed with `--help`.
   `_oci-common.ps1` inspects combined `StdOut + StdErr` for `^\s+list\b` and
   absence of `No such command`.
2. **OCI requires BOTH AD and regional A1 quota statements:** `zero compute-core
   quotas in tenancy` zeroes `standard-a1-core-regional-count` and
   `standard-a1-memory-regional-count` as well as the AD-scoped quotas. All four
   must be explicitly `set` for `where request.region = <homeRegion>`.
3. **OCI quota propagation lag (1–2 minutes):** Launching immediately after
   `oci limits quota update` can intermittently return `QuotaExceeded` until
   compute nodes refresh their quota cache. Check `oci limits
   resource-availability get` to confirm `effective-quota-value`.
4. **Ubuntu 24.04 `99-environment.conf` clobbers `10-*` `environment.d` files:**
   Ubuntu 24.04 ships `/usr/lib/environment.d/99-environment.conf ->
   /etc/environment` with a hardcoded `PATH=` that overwrites earlier drop-ins.
   Our bootstrap writes `999-dev-path.conf` (sorts after `99-environment.conf`
   and `990-snapd.conf`) using literal `/home/dev/...` paths (because
   `environment.d` does not expand `%h`).
5. **Ubuntu 24.04 Minimal lacks `tmux` and `ping`:** We install `tmux` explicitly
   before running `03-bootstrap-vps.sh`, and verify one-way Tailscale ACL blocking
   via a Python TCP socket check (`445`, `3389`, `135` → `TimeoutError`).
6. **Tailscale GitHub identity format:** Accounts created via GitHub login use
   `<github-username>@github` (visible in **Tailscale Admin → Users**) inside ACL
   `"tests"`, not an email address.
7. **T3 Code isolated Antigravity ACP directory:** T3 launches `agy acp` with a
   separate `--app-data-dir` from terminal `agy login`, requiring a one-time
   click on **Settings → Providers → Antigravity → Sign in** inside T3 Code
   (while `agy mcp add` syncs automatically into T3's isolated MCP config).
8. **`t3 service protect --yes` requires `t3 service restart`:** The running T3
   server only adopts `OOM score: -900` after restarting the user service.
