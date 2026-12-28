# 01 — Cloud Fundamentals & Honest Trade-Offs

If you have never run a cloud server before, Oracle Cloud Infrastructure (OCI)
uses enterprise vocabulary for fairly simple building blocks. This document
translates every concept you will encounter and gives an honest look at what
gets better—and what gets trickier—when moving your development workflow off
Windows onto an ARM64 Linux VPS.

---

## 1. Plain-English Glossary of OCI Concepts

| Term | Plain-English Meaning | How It Applies to You |
|---|---|---|
| **Tenancy** | Your entire Oracle Cloud account (the root container for everything you own). | Identified by a Tenancy OCID (`ocid1.tenancy.oc1...`). |
| **OCID** | Oracle Cloud Identifier—a globally unique ID string for every resource (VM, network, disk, budget). | Scripts store these automatically in `~/.oci-dev-vps/state.json` (outside your git repos). |
| **Home Region** | The geographic datacenter chosen when you created your account. **Cannot be changed.** | Scripts auto-detect your Home Region from `~/.oci/config` (e.g., `sa-saopaulo-1`, `us-ashburn-1`, `eu-frankfurt-1`). **Always Free allowances ONLY apply in your Home Region.** |
| **Availability Domain (AD)** | An isolated datacenter building inside a region. Some regions have 3 ADs; others have 1. | Single-AD regions (like `sa-saopaulo-1`) only have `AD-1`; multi-AD regions offer `AD-1`/`AD-2`/`AD-3`. Our provisioning script automatically tries every AD in your Home Region. |
| **Compartment** | A logical folder for grouping resources, permissions, and spending/quota rules. | We create a dedicated `dev-vps` compartment so your VPS resources stay cleanly separated from the root tenancy. |
| **VCN (Virtual Cloud Network)** | Your private virtual network inside Oracle's datacenter (like your home router's LAN, e.g., `10.0.0.0/16`). | Free. You need one VCN to launch a VM. |
| **Subnet** | A slice of IP addresses inside your VCN (e.g., `10.0.1.0/24`). | We create one Public Subnet so the VM can reach the internet directly via an Internet Gateway. |
| **Internet Gateway (IGW)** | The virtual cable connecting your VCN to the public internet. | **Free.** Never confuse this with a *NAT Gateway*, which costs money. |
| **Route Table** | Rules telling traffic where to go (e.g., send `0.0.0.0/0` internet traffic to the Internet Gateway). | Free. Attached to your subnet. |
| **Security List / NSG** | OCI's **cloud-level firewall** sitting *outside* your VM before traffic ever reaches Linux. | Free. Blocks all inbound traffic by default unless explicitly allowed. |
| **Shape** | The virtual hardware template (CPU type, cores, RAM) of a VM. | We use `VM.Standard.A1.Flex` (Ampere ARM64 flexible shape). |
| **OCPU** | Oracle's CPU unit. On ARM (`A1.Flex`), **1 OCPU = 1 physical ARM core** (not hyperthreaded). | Fast for parallel builds, TypeScript/Rust compiles, and multi-agent work. |
| **Boot Volume** | The virtual SSD containing your OS (`/`), apps, and projects. | Minimum 47–50 GB; you get **200 GB total** Always Free across all boot + block volumes. |
| **Ephemeral vs. Reserved Public IP** | Ephemeral IP is tied to the VM's lifetime (released when VM is terminated); Reserved IP persists even when unattached. | Use an **Ephemeral Public IP** (free). With Tailscale + T3 Connect, your public IP rarely matters anyway. |
| **SSH Key Pair** | A cryptographic public/private key file (`ed25519`) that replaces passwords for logging into Linux. | Private key stays on your Windows PC; public key is placed on the VM at creation. |

---

## 2. What Is ARM64 (`aarch64`) and Does Your Stack Work on It?

Your Windows PC uses an **x86_64** (Intel/AMD) processor. Oracle's free high-RAM
shape (`VM.Standard.A1.Flex`) uses an **Ampere Altra ARM64 (`aarch64`)** server
processor—the same CPU instruction family as Apple Silicon Macs and AWS Graviton.

### Compatibility Scorecard for Your Workflow

| Tool / Workload | ARM64 Linux Status | Notes |
|---|---|---|
| **T3 Code (`t3`)** | Native | Official installer (`t3.codes/install.sh`) supports Linux ARM64, `systemd` background service, `t3 connect`, and `t3 service protect`. |
| **Claude Code (`claude`)** | Native | Official installer (`claude.ai/install.sh`) auto-downloads `linux-arm64` native binary. |
| **Google Antigravity CLI (`agy`)** | Native | Official installer (`antigravity.google/cli/install.sh`) auto-downloads `aarch64` binary; headless sign-in uses `agy login`. |
| **OpenCode** | Native | Official installer (`opencode.ai/install`) installs native ARM64 binary into `~/.opencode/bin`. |
| **Node.js, pnpm, Bun, Python, uv, Go, Rust, Docker, Git, GitHub CLI** | Native | First-class ARM64 builds across the board. |
| **Playwright / Headless Chromium** | Native | Supported on Ubuntu 24.04 `arm64` (install system deps via `ubuntu` admin user). |
| **Occasional x86-only CLI / legacy Docker images** | Caveat | Rare proprietary binaries or old `linux/amd64`-only Docker images won't run natively without `qemu-user-static` emulation (which is slower). |
| **Windows / Electron desktop apps & local GPU workloads** | Not supported | The VPS has **no GPU** and **no desktop monitor**. Windows-native or CUDA/GPU projects must stay on your PC. |

---

## 3. Honest Trade-Offs (It Is *Not* 100% Upside)

Moving to an always-on VPS is a massive workflow upgrade, but go in with open
eyes about the real trade-offs:

1. **You become a Linux sysadmin (lightly).**
   Nothing is hard once scripted, but you own OS updates, disk space cleanup,
   firewall rules, and restarting stuck services.
2. **Oracle Cloud is notoriously strict and opaque about account flags.**
   Upgrading to PAYG improves stability, *but* Oracle occasionally suspends
   accounts with little warning or human explanation (billing mismatches,
   VPN/proxy abuse, suspicious traffic). **Never treat an Oracle VPS as the sole
   copy of anything important.** Push to GitHub constantly and treat the server
   as disposable ("cattle, not a pet").
3. **Centralizing secrets increases the value of the VPS as a target.**
   Your VPS will hold OAuth sessions for Claude Pro, Google AI Pro, OpenCode Go,
   and GitHub credentials (`gh`). If you leave weak SSH passwords or exposed
   ports open, an attacker gets *all* of them at once. We mitigate this by
   locking down to **zero public TCP/UDP inbound ports** via Tailscale.
4. **Tailscale by default connects BOTH directions (VPS → PC!).**
   Many beginners assume "Tailscale = safe" and forget that Tailscale's default
   ACL lets *every* device reach *every other* device—meaning a rogue agent on
   the VPS could probe your Windows PC's shared folders, RDP, or local dev
   servers! We fix this explicitly in [04-vps-setup-and-t3code.md](04-vps-setup-and-t3code.md)
   with a **one-way Tailscale ACL** (`PC/Phone → tag:vps` ONLY).
5. **Autonomous agents can still damage your *repos*, even if your PC is safe.**
   Running agents under a non-sudo `dev` user protects the OS and your PC, *but*
   an agent with `git push` access and `gh` credentials can still force-push
   `main` or delete branches unless you enable GitHub branch protection.
6. **Previewing web apps requires a tunnel (Tailscale or SSH port-forward).**
   When an agent runs `npm run dev` on `localhost:3000` on the VPS, opening
   `http://localhost:3000` on your Windows browser won't reach it automatically.
   With **Tailscale Serve** (or SSH port forwarding), you preview cleanly from
   both your PC and phone.
7. **200 GB disk fills up faster than you think.**
   Multiple projects × T3 Code git worktrees × `node_modules` × caches can
   easily eat 100+ GB if you never prune old worktrees and package caches.
8. **OAuth sessions occasionally expire.**
   Every few weeks/months, `claude`, `agy`, `opencode`, or `gh` may ask you to
   re-authenticate. All of them support SSH/headless URL login (~30 seconds).

---

## 4. What You Actually Need (Minimal Mental Model)

Everything in this setup boils down to **four layers**:

1. **Cost Guardrails (OCI Control Plane)**: Hard Compartment Quotas + `$1` Budget Alerts so your credit card stays at `$0.00`.
2. **Infrastructure (OCI VM + Network)**: 1 VCN, 1 Subnet, 1 Internet Gateway, 1 Security List, 1 Ubuntu 24.04 ARM64 VM (`VM.Standard.A1.Flex`).
3. **Private Connectivity**: **T3 Connect** (for T3 Code desktop & mobile app from anywhere) + **one-way Tailscale** (`tag:vps`, zero public ports, key expiry disabled).
4. **Two-User Dev Environment**: `ubuntu` (admin with `sudo`, holds no code/tokens) + `dev` (non-sudo user running T3 Code, Claude Code, Antigravity CLI, OpenCode, and `~/projects`).

Next step: **Read [02-zero-cost-guardrails.md](02-zero-cost-guardrails.md) before creating any cloud resources.**
