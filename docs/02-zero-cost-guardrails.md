# 02 — Aggressive Zero-Cost Guardrails (PAYG at $0.00/month)

Because your account is upgraded to **Pay As You Go (PAYG)** with a real credit
card on file, Oracle **will** bill your card if you exceed Always Free limits or
provision a paid resource.

> **Hard Truth:** Oracle Cloud does **not** offer a single "hard cap my bill at
> $0 and auto-shutdown everything" button on PAYG accounts. Instead, we combine
> **five layers of defense**—starting with hard resource blocks (Compartment
> Quotas) so the most expensive paid resources **cannot even be created**.

---

## 1. CRITICAL 2026 UPDATE: The 2 OCPU / 12 GB vs. 4 OCPU / 24 GB Contradiction

In **June 2026**, Oracle cut the Always Free Ampere A1 (`VM.Standard.A1.Flex`)
allowance in half on its Always Free documentation, creating an active
contradiction between two official Oracle pages:

| Official Oracle Source | Monthly Free A1 Pool | Equivalent Always-On VM |
|---|---|---|
| [OCI Always Free Resources](https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm) | *"All tenancies"*: **1,500** OCPU-hours & **9,000** GB-hours | **2 OCPUs / 12 GB RAM** |
| [Oracle Cloud Price List](https://www.oracle.com/cloud/price-list/) & OCI Price API | *"Each paid tenancy"*: **3,000** OCPU-hours & **18,000** GB-hours at `$0` | **4 OCPUs / 24 GB RAM** |

### Why This Matters for Your Credit Card
- A 31-day month has `31 × 24 = 744` hours, and Oracle meters Ampere A1 **cumulatively across the calendar month (UTC)**:
  - `2 OCPUs × 744 h = 1,488 OCPU-h` and `12 GB × 744 h = 8,928 GB-h` → **$0.00 under BOTH Oracle pages**, *as long as nothing else in your tenancy uses A1 compute that month* (there are only **12 OCPU-hours of slack** below 1,500 in a 31-day month).
  - `4 OCPUs × 744 h = 2,976 OCPU-h` and `24 GB × 744 h = 17,856 GB-h` → **$0.00 under the Cloud Price List**, *but* if Oracle enforces the lower `1,500 / 9,000` pool on your tenancy:
    - The first **375 hours (~day 15.6 of the month)** are free under **both** policies—so a 48-hour check proves nothing and triggers **no** alert on day 1!
    - Once the `1,500 / 9,000` pool is exhausted, **every subsequent hour is billed** at **~$1.82/day** for `4/24` or **~$0.91/day** for `2/12` (about **~$28** over a full 31-day month at `4/24`).
    - Because the monthly pool is already empty once billing starts, **resizing down to `2/12` mid-month does NOT stop charges** for the rest of that month—only **stopping the VM** until the 1st of the next UTC month stops compute charges!

| Scenario (31-day month if 1,500/9,000 cap applies) | Approximate Compute Cost |
|---|---|
| `2/12` all month (no other A1 usage) | **$0.00** |
| `4/24` through day 18, then **STOPPED** until the 1st (UTC) | **~$4.33** |
| `4/24` through day 18, then resized to `2/12` (still running) | **~$16.19** |
| `4/24` all 31 days | **~$28.00** |

### Why Always Stick to the 1:6 Core-to-RAM Ratio (`1/6`, `2/12`, or `4/24`)?
Both Oracle pools use an exact **1 OCPU : 6 GB RAM** ratio (`1,500 : 9,000` and `3,000 : 18,000`). If you picked an asymmetric shape like `2 OCPU / 24 GB RAM` on a `1,500 / 9,000` tenancy, your **RAM** pool would still run out on day 15.6 (`24 GB × 375 h = 9,000 GB-h`) and start billing RAM hours even though you have spare OCPU hours. Always pair cores and RAM at 1:6 (`1/6`, `2/12`, or `4/24`).

### Our Safe-by-Default Strategy (Zero Surprise Risk)
1. **Default in all scripts = `2 OCPUs / 12 GB RAM`** (`scripts/01-setup-cost-guardrails.ps1` and `scripts/02-provision-vps.ps1`).
   - Fits inside `1,500 OCPU-h / 9,000 GB-h` every month (`1,488 / 8,928` in a 31-day month) as long as this is your only A1 instance.
   - Combined with our **8 GB swapfile**, 2 ARM cores + 12 GB RAM is already plenty to start using T3 Code, Claude Code, Antigravity, and OpenCode immediately.
2. **Optional Month-Long Probe for `4 OCPUs / 24 GB RAM`** *(only if you explicitly want 24 GB and accept ~$4–$5 worst-case test exposure)*:
   Many PAYG users report running `4/24` full-month at `$0.00` (matching the Oracle Cloud Price List), *but* because Oracle's Always Free page contradicts it, verify on your own tenancy rather than assuming.
   Running at `2/12` never crosses `1,500 OCPU-h`, so it cannot tell you whether your PAYG tenancy receives the `3,000 / 18,000` Price List pool. To test `4/24` cleanly:
   - **Start on (or just before) the 1st of the month (UTC)** when your monthly A1 counters reset to `0`. *(Tip: launching `4/24` in the final few days of a month is also `$0` under both caps because `< 375` hours remain in that month, and then rolls cleanly into the 1st UTC!)*
   - Raise your quota cap and resize (or launch) your VM at `4 / 24`:
     ```powershell
     .\scripts\01-setup-cost-guardrails.ps1 -AlertEmail "you@example.com" -MaxOcpus 4 -MaxMemoryGB 24
     .\scripts\resize-vps.ps1 -Ocpus 4 -MemoryGB 24
     ```
   - **Check after 48–72 hours** via `.\scripts\check-cost.ps1` to confirm **non-compute** items (disk VPUs, region, networking) are `$0.00`—remembering that `$0.00` on day 3 does **not** prove `4/24` compute is free yet!
   - **Check again around day 17–18 (UTC)**—the first time cumulative usage crosses `1,500 OCPU-h` / `9,000 GB-h` (~day 15.6) and OCI billing data catches up—via `.\scripts\check-cost.ps1` (which shows **both** spend and cumulative A1 hours) and **OCI Console → Billing & Cost Management → Cost Analysis** (grouped by **SKU**).
   - **If you see ANY non-zero compute charge (or your `$0.01` budget alert fires):**
     - To halt charges immediately (~$4.33 worst case if caught on day 18), **STOP the VM**, resize back down to `2/12` and re-lock your quota, and leave it stopped until the **1st of the next UTC month** (or knowingly accept `~$0.91/day` at `2/12` for the remainder of that month):
       ```powershell
       $s = Get-Content "$HOME\.oci-dev-vps\state.json" -Raw | ConvertFrom-Json
       oci compute instance action --instance-id $s.instanceOcid --action STOP --wait-for-state STOPPED
       .\scripts\resize-vps.ps1 -Ocpus 2 -MemoryGB 12
       .\scripts\01-setup-cost-guardrails.ps1 -AlertEmail "you@example.com" -MaxOcpus 2 -MaxMemoryGB 12
       # On the 1st of the next UTC month (after the free pool resets):
       oci compute instance action --instance-id $s.instanceOcid --action START --wait-for-state RUNNING
       ```
       *(Note: stopping an Ampere A1 VM releases its physical host slot, so `START`
       on the 1st could occasionally hit a temporary `Out of host capacity` error
       in busy regions—if so, retry the `START` command periodically, or keep
       the VM running at `2/12` and accept `~$0.91/day` for the remaining days of
       that month.)*
   - **If Cost Analysis shows `0.00` net cost past day 18 and through month-end**, your PAYG tenancy is receiving the `3,000 / 18,000` Price List allowance. Keep checking monthly in case Oracle updates the Price List later.

---

## 2. Complete Always Free Allowances (Home Region Only!)

All limits below apply **only in your Home Region** (auto-detected by our scripts, e.g., `sa-saopaulo-1`) and are
shared across your **entire tenancy**:

| Resource | Always Free Limit | What We Provision | Guardrail |
|---|---|---|---|
| **Ampere A1 Compute** (`VM.Standard.A1.Flex`) | 2 OCPU / 12 GB (all tenancies) or 4 OCPU / 24 GB (PAYG Price List) | **2 OCPU / 12 GB default** (optional 4/24 probe) | Quota-capped |
| **AMD Micro Compute** (`VM.Standard.E2.1.Micro`) | Up to 2 VMs (1/8 OCPU, 1 GB RAM each) | 0 (unused; blocked by quota) | Quota-blocked |
| **Boot + Block Volumes** | **200 GB total** across all instances/volumes | **150 GB** single boot volume (50 GB headroom) | Quota-capped at 200 GB |
| **Volume Performance (VPUs)** | **10 VPUs/GB (Balanced)** or `0` (Lower Cost) | OCI default `10` VPUs/GB (never raise >10 or enable Auto-Tune) | Manual rule (check Console if ever edited) |
| **Volume Backups** | Up to **5** volume backups total | 0–5 max | Quota-capped at 5 |
| **Outbound Data Transfer (Egress)** | **10 TB / month** | Normal coding/git/npm traffic is ~10–100 GB/mo | 100× headroom |
| **VCN, Subnet, Internet Gateway, Route Table, Security List** | Free (up to 2 VCNs) | 1 VCN, 1 Subnet, 1 IGW | Free |
| **Public IPv4 (Ephemeral)** | Free when attached to an active VNIC | 1 Ephemeral Public IP | Reserved Public IPs quota-blocked (`0`) |
| **Object Storage** | 20 GB Standard + 20 GB Archive + 50k API reqs/mo | Unused | Not provisioned |

---

## 3. The 5-Layer Zero-Cost Defense Architecture

### Layer 1: Tenancy-Wide Compartment Quotas (Hard Prevention)
**This is your strongest guardrail.** OCI Compartment Quotas are enforced at the
API level *before* a resource is created. Our script
(`scripts/01-setup-cost-guardrails.ps1`) auto-detects your Home Region and applies
this tenancy-wide policy using OCI's official `zero` + regional `set` whitelist pattern
(shown with `<home-region>` such as `sa-saopaulo-1`):

```text
zero compute-core quotas in tenancy
set compute-core quota standard-a1-core-count to 2 in tenancy where request.region = <home-region>
set compute-core quota standard-a1-core-regional-count to 2 in tenancy where request.region = <home-region>
zero compute-memory quotas in tenancy
set compute-memory quota standard-a1-memory-count to 12 in tenancy where request.region = <home-region>
set compute-memory quota standard-a1-memory-regional-count to 12 in tenancy where request.region = <home-region>
zero block-storage quotas in tenancy
set block-storage quota total-storage-gb to 200 in tenancy where request.region = <home-region>
set block-storage quota backup-count to 5 in tenancy where request.region = <home-region>
zero database quotas in tenancy
zero load-balancer quotas in tenancy
zero filesystem quotas in tenancy
zero container-engine quotas in tenancy
set vcn quota reserved-public-ip-count to 0 in tenancy
```

> **Live-Verified OCI Quirk — Both AD & Regional A1 Quotas + Propagation Delay:**
> - `zero compute-core quotas in tenancy` also zeroes `standard-a1-core-regional-count`
>   and `standard-a1-memory-regional-count`. All four A1 statements above are required
>   or `compute instance launch` fails with `QuotaExceeded`.
> - After creating or updating a quota, OCI's backend compute nodes can take **1–2 minutes**
>   to propagate the new limit. If an immediate launch returns `QuotaExceeded`, wait ~60–90
>   seconds and verify propagation with:
>   ```powershell
>   $s = Get-Content "$HOME\.oci-dev-vps\state.json" -Raw | ConvertFrom-Json
>   oci limits resource-availability get --compartment-id $s.compartmentOcid --service-name compute --limit-name standard-a1-core-regional-count
>   ```
>   Confirm `effective-quota-value` matches your target before retrying.

> **Honest Scope:** This blocks **the most expensive common mistakes**—paid
> Intel/AMD/GPU/Bare-Metal VMs, compute or block storage in non-home regions,
> disks >200 GB, backups >5, paid Databases, Load Balancers, File Storage,
> Kubernetes (OKE), and Reserved Public IPs.
>
> **What these quotas do NOT block** (which is why Layers 2–5 exist!):
> - **Other OCI service families** we did not explicitly zero (e.g., Object Storage over 20 GB, OCI Generative AI, Analytics, Functions/API Gateway, Vault HSM, NAT Gateways) if you manually go click them in the Console.
> - **Outbound network egress > 10 TB/month**.
> - **Block Volume VPUs > 10** (e.g., manually turning on *Higher Performance* `20+` VPUs or *Auto-Tune* in the Console).

---

### Layer 2: $1 Monthly OCI Budget + Daily Email Alerts
`01-setup-cost-guardrails.ps1` creates a tenancy-wide monthly Budget of **1**
(in your tenancy's billing currency—USD or BRL) with two alert rules sent to
your email:
1. **Actual Spend ≥ 1%** (triggers at `$0.01` / `R$0.01` — the very first cent!).
2. **Forecasted Spend ≥ 100%** (triggers if projected monthly spend crosses `$1` / `R$1`).

> **Timing Note:** Per Oracle's Budgets documentation, OCI evaluates budget
> alerts **once every 24 hours** (not real-time to the second). That is why
> Layer 1 (Quotas) prevents large mistakes up front and Layer 2 catches any
> slow trickle before it grows.

Additionally, `02-provision-vps.ps1` **refuses to launch a VM** unless it
verifies that your Quota, Budget, and both Alert Rules are `ACTIVE`.

---

### Layer 3: Avoiding the 8 Classic OCI PAYG Beginner Traps

1. **Orphaned Boot Volumes (Console vs. CLI difference!)**:
   - In the **OCI Web Console**, terminating a VM **keeps the boot volume by
     default** unless you check *"Permanently delete the attached boot volume"*.
     Leaving a detached 150 GB boot volume behind and launching a second 150 GB
     VM puts you at `300 GB` (100 GB billable!).
   - In the **OCI CLI**, `oci compute instance terminate` has
     `--preserve-boot-volume` defaulting to **`false`**, which immediately
     **deletes** the boot volume (so push all code to GitHub before terminating!).
2. **Block Volume VPU Auto-Tune / Higher Performance**: Never raise a volume
   above `10 VPUs/GB` (Balanced) and never enable *Dynamic Performance / Auto-Tune*.
3. **Subscribing to a Second Region**: Never subscribe to other regions unless
   you intend to pay; Always Free is Home-Region-only.
4. **NAT Gateway / Service Gateway**: Creating a Private Subnet with a NAT
   Gateway can incur paid gateway/data charges. We use a **Public Subnet +
   Internet Gateway** (100% free) with inbound ports closed via Security List +
   Tailscale.
5. **Paid OCI Platform Add-ons**: Leave OFF / do not enable: OS Management Hub
   paid profiles, Cloud Guard paid recipes, OCI Vault Dedicated HSM, custom
   high-volume Log Analytics, or OKE Enhanced Clusters (`$0.10/hour`).
6. **Bandwidth Abuse / Open Proxies**: Never run Tor exit nodes, open proxies,
   public video streaming, or unauthenticated servers that could blow past
   `10 TB/month` egress.
7. **Never Freeze or Cancel Your Card to "Block Charges"**: If Oracle runs a
   periodic card check or tries to bill `$0.05` and the card declines, Oracle
   can **suspend or terminate your entire tenancy**. Use Quotas + Budgets +
   Monitoring instead.
8. **Keeping `~/.oci` Off the VPS**: Your OCI API credentials live ONLY on your
   Windows PC, never on the VPS—so no coding agent can touch your OCI account.

---

### Layer 4: One-Command Cost & A1 Usage Check (`scripts/check-cost.ps1`)
Run anytime from Windows PowerShell to query **UTC month-to-date spend**
(grouped by service and region) **and** your **cumulative Ampere A1 OCPU-hours /
GB-hours** against both the `1,500 / 9,000` and `3,000 / 18,000` pools (uses
temp JSON files so it works cleanly on PowerShell 5.1 and 7+):

```powershell
.\scripts\check-cost.ps1
```

You can also schedule this via Windows Task Scheduler (weekly or daily) to alert
if computed spend ever exceeds `0.00`.

---

### Layer 5: Optional "Nuclear" Kill-Switch (OCI Events + Functions)
Oracle publishes an official pattern—**Budget Alert → Events Rule → OCI Function
(*Zero Quota Policy Creator*)**—that zeroes all quotas when a budget alert fires.
Because Layer 1 *already* pre-zeroes the major paid families from Day 1, most
beginners do not need the extra complexity of OCI Functions unless they start
experimenting with other OCI services later.

---

Next step: Proceed to [03-oci-cli-provisioning.md](03-oci-cli-provisioning.md)
to install the OCI CLI, apply guardrails, and launch your VM.
