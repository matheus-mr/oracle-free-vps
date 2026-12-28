# 03 — OCI CLI Setup, Provisioning, Capacity Retries & Idle Policy

This guide sets up everything from your Windows terminal using the official
**Oracle Cloud Infrastructure CLI (`oci`)**—no tedious console clicking.

---

## 1. Install OCI CLI on Windows & Allow Local Scripts

First, allow running local PowerShell scripts in your current terminal window
(fresh Windows setups often block `.ps1` scripts by default):

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned
```

Next, install the OCI CLI using `uv` (cleanest, self-contained install with zero
system Python pollution):

```powershell
uv tool install oci-cli
oci --version
```

*(Alternative using Windows Package Manager: `winget install Oracle.OCI-CLI`.)*

---

## 2. One-Time CLI Authentication (`oci setup bootstrap`)

Oracle requires **one** browser login to authorize API keys for your account.
`oci setup bootstrap` automates key generation, public-key upload, and
`~/.oci/config` creation—no manual OCID copy-pasting:

```powershell
oci setup bootstrap
```

Follow the prompts:
1. **Config location**: Press Enter for default (`C:\Users\<you>\.oci\config`).
2. **Region**: Enter your **Home Region** (e.g., `sa-saopaulo-1`, `us-ashburn-1`, `eu-frankfurt-1` — check the top-right region selector in Oracle Cloud Console).
3. Your browser opens Oracle Cloud sign-in → log in → approve the CLI session.
4. **Profile name**: Press Enter for `DEFAULT`.
5. **Private key passphrase**: Leave empty *only* if you want unattended retry
   scripts (protect your Windows user profile + BitLocker); otherwise enter a
   passphrase.

Verify it works:

```powershell
oci iam region-subscription list --output table
```

Confirm your chosen region is listed with `is-home-region: True`.

---

## 3. Step A — Apply Zero-Cost Guardrails FIRST

Run the guardrails script **before** creating any VM or network resources:

```powershell
cd oracle-free-vps
.\scripts\01-setup-cost-guardrails.ps1 -AlertEmail "you@example.com"
```

### What This Script Does
1. Reads your Tenancy OCID and Home Region from `~/.oci/config`
   and refuses to run if your CLI region does not match your Home Region.
2. Creates (or reuses) a dedicated compartment named `dev-vps`.
3. Creates/updates a tenancy-wide **Compartment Quota** (`AlwaysFree-ZeroCost-Guardrail`) that:
   - Zeroes out `compute-core`, `compute-memory`, `block-storage`, `database`,
     `load-balancer`, `filesystem`, `container-engine`, and `reserved-public-ip-count`
     across the tenancy.
   - Whitelists **ONLY** `standard-a1-core-count = 2`, `standard-a1-core-regional-count = 2`,
     `standard-a1-memory-count = 12`, `standard-a1-memory-regional-count = 12`,
     `total-storage-gb = 200`, and `backup-count = 5` strictly inside your Home Region.
   - *(Wait ~60–90 seconds after creating/updating quotas for OCI's backend cache
     to propagate before launching a VM. To opt into testing the PAYG 4 OCPU / 24 GB
     Price List allowance later, pass `-MaxOcpus 4 -MaxMemoryGB 24` — see
     [02-zero-cost-guardrails.md](02-zero-cost-guardrails.md).)*
4. Creates/updates a tenancy-wide **$1/month Budget** (`AlwaysFree-ZeroCost-Budget`)
   with **two email alert rules** (`1%` ACTUAL and `100%` FORECAST). Re-running
   with a new `-AlertEmail` automatically updates the recipients.
5. Saves created OCIDs to **`~/.oci-dev-vps/state.json`** (outside your git repo
   so deleting or switching worktrees never loses your state!).

---

## 4. Step B — Provision Network & ARM64 VM

Run the provisioning script:

```powershell
.\scripts\02-provision-vps.ps1
```

### Optional Parameters
- `-Ocpus 2 -MemoryGB 12` *(safe guaranteed-free defaults; pass `-Ocpus 4 -MemoryGB 24` only if you also raised quotas with `-MaxOcpus 4 -MaxMemoryGB 24`)*
- `-BootVolumeGB 150` *(default `150` GB—leaves 50 GB headroom under the 200 GB Always Free cap; max `200`)*
- `-RetryIntervalSeconds 90` *(default `90`s + random 0–20s jitter between retries)*
- `-MaxRetries 200` *(default `200` attempts ≈ 5 hours; `0` = retry indefinitely)*
- `-UpdateSshIp` *(if your ISP IP changed since a previous run and you want to update the bootstrap Security List rule)*
- `-StartIfStopped` *(if an existing `oci-dev-vps` instance is in `STOPPED` state and you want to start it)*
- `-AllowAnySshIp` *(not recommended; by default SSH port 22 is restricted strictly to your detected `<current-ip>/32`)*

### What This Script Does (Idempotently & Safely)
1. **Verifies Guardrails First**: Refuses to launch unless `AlwaysFree-ZeroCost-Guardrail`,
   `AlwaysFree-ZeroCost-Budget`, and both alert rules are `ACTIVE`.
2. **Ed25519 SSH Keypair**: Generates `%USERPROFILE%\.ssh\oci_vps_ed25519` (works
   cleanly under both Windows PowerShell 5.1 and PowerShell 7.3+).
3. **Networking**: Creates (or reuses) VCN (`10.0.0.0/16`), Internet Gateway
   (free), Route Table (`0.0.0.0/0` → IGW), Security List (outbound all; inbound
   ONLY TCP `22` from your current IP + ICMP Type 3 Code 4 for Path MTU
   Discovery), and Public Subnet (`10.0.1.0/24`).
   - On reuse, preserves an already-locked-down Security List and warns if your
     ISP IP drifted.
4. **Image Lookup**: Dynamically queries the latest **Canonical Ubuntu 24.04
   Minimal `aarch64`** image OCID in your Home Region.
5. **Duplicate Protection**: Checks for *any* non-terminated existing instance
   (including `STOPPED` VMs) so re-running never creates a duplicate billable VM.
6. **Launch + Immediate State Save + Polling**: Launches `VM.Standard.A1.Flex`,
   immediately saves `instanceOcid` to `~/.oci-dev-vps/state.json`, polls
   `oci compute instance get` until `RUNNING`, fetches the Ephemeral Public IP,
   and waits until TCP port `22` actually accepts connections.

---

## 5. Handling "Out of Host Capacity" (Why Not to Use Third-Party Provisioning Bots)

### Good News First: PAYG Usually Solves This!
Most people on Twitter/Reddit hitting endless `Out of host capacity` errors are
on **un-upgraded Free Tier accounts**, which pull from a tiny, overcrowded free
capacity pool. Upgrading to **PAYG** moves your tenancy into Oracle's standard
paid capacity pool—meaning `VM.Standard.A1.Flex` often provisions **on the very
first attempt**, especially at the default **2 OCPU / 12 GB** size.

### What If Your Region Is Still Temporarily Full?
Single-AD regions (like `sa-saopaulo-1`, which has only `AD-1`) can occasionally
return `Out of host capacity` even on PAYG during peak demand—especially for
`4 OCPU / 24 GB` slices. In our live test on PAYG in `sa-saopaulo-1`, `4/24`
returned `Out of host capacity`, while switching to **`2 OCPU / 12 GB`** launched
immediately on Attempt #1!

**Why NOT use third-party auto-provisioning bots or hosted retry tools?**
1. **Credential Risk**: Any external/hosted bot needs your **OCI API Private
   Key**, which has full admin control over your credit-card-backed PAYG account.
   Never hand your OCI private key to third-party bots or opaque scripts.
2. **API Rate-Limiting / Ban Risk**: Aggressive scripts hammering Oracle every
   5–10 seconds trigger `429 TooManyRequests` throttling and can get your
   tenancy flagged for automated abuse.

### Our Built-In Safe Retry Strategy
`02-provision-vps.ps1` runs **locally on your own PC** using the official `oci`
CLI and parses Oracle's structured JSON error payload (`status`, `code`, `message`):
- Retries **only** on genuine capacity messages (`Out of host capacity` / `Out of capacity`) every **90 seconds + random 0–20s jitter**.
- Backs off for **5 minutes** specifically on HTTP `429` / `TooManyRequests`.
- Safely retries transient network / HTTP `502`/`503`/`504` hiccups **only after re-checking OCI** for an already-created instance (and never launches until a re-check succeeds, so a lost response never launches a duplicate VM).
- Stops **immediately** on any real error (quota exceeded, auth failure, invalid parameter) instead of looping blindly.

### Two Practical Fallbacks If Your Region Stalls Even on PAYG
1. **Launch smaller (`2/12` or `1/6`) and resize up later:** Smaller slices
   frequently succeed immediately when `4/24` (or `2/12`) is full. Launch with:
   ```powershell
   .\scripts\02-provision-vps.ps1 -Ocpus 1 -MemoryGB 6
   ```
   Then resize up later during off-peak hours (e.g., 2–5 AM local datacenter time)
   using `.\scripts\resize-vps.ps1 -Ocpus 2 -MemoryGB 12` (or `-Ocpus 4 -MemoryGB 24`
   if your quota allows it).
2. **Open an OCI Support Ticket:** Upgraded PAYG accounts have access to Oracle
   Cloud support. If your PAYG upgrade is stuck in `"Updating"` or your region
   refuses A1 capacity for >24 hours, opening a support ticket frequently resolves
   tenancy provisioning limits.

---

## 6. Idle VM Reclamation: Myth vs. Reality

Many guides warn that Oracle deletes idle Free Tier VMs. Here is what actually
happens:

1. **Oracle's Idle Compute Instance Reclamation Policy** (documented on the
   [Always Free Resources](https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm)
   page) targets Always Free compute instances that stay idle for **7 consecutive
   days** (95th-percentile CPU `< 20%`, network `< 20%`, and memory `< 20%` on A1).
   Even then, Oracle **stops** the instance (leaving the boot volume intact)
   rather than wiping the disk immediately.
2. **What PAYG changes**: Community and Oracle Support experience consistently
   reports that upgraded **PAYG tenancies are not subjected to Free Tier idle
   reclamation** (though the Always Free documentation itself does not spell out
   a blanket contractual exemption, and Oracle can still enforce Terms of Service
   for abuse or abandoned accounts).

### Do NOT Run Fake CPU-Burner / `stress-ng` Scripts!
Older guides tell people to install cron jobs that artificially burn 25% CPU/RAM
forever ("oracle-keepalive" scripts):
- On PAYG they are unnecessary, waste shared host resources, violate the spirit
  of Oracle's Acceptable Use Policy, and give Oracle a genuine reason to flag
  your tenancy.
- Your normal T3 Code daemon + coding agents already represent real, legitimate
  usage.

### What You *Actually* Need to Protect Against
Instead of CPU burners, protect against the **real** risk—rare, opaque OCI
account suspensions or hardware loss—by making your VPS **effortless to rebuild**:
- Every project lives in a private GitHub repo (pushed frequently).
- `03-bootstrap-vps.sh` rebuilds the entire environment from scratch in ~10
  minutes on any Ubuntu ARM64 VM (OCI or elsewhere).

---

Next step: Once `02-provision-vps.ps1` reports TCP port 22 is reachable, move on
to [04-vps-setup-and-t3code.md](04-vps-setup-and-t3code.md).
