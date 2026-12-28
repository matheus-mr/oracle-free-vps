# oracle-free-vps

Turn an **Oracle Cloud Always Free** account (upgraded to Pay As You Go) into an **always-on, $0/month ARM64 cloud dev server** for your AI coding agents—**T3 Code**, **Claude Code**, **Google Antigravity (`agy`)**, and **OpenCode**.

Built for developers who are **new to cloud computing** and want an automated, hard-guarded setup they can manage from their PC or phone—even when their desktop is powered off or loses power.

---

## What This Gives You

- **Always-on cloud machine ($0/month):** Runs 24/7 on Oracle's Always Free Ampere ARM64 hardware (`2 OCPU / 12 GB RAM / 150 GB SSD` guaranteed `$0/mo` default, with an optional safe guide to test `4 OCPU / 24 GB RAM` on PAYG).
- **Works from desktop & mobile:** Powered by **T3 Code (`t3`)** + **T3 Connect** so you can kick off threads, monitor agents, and get push notifications from your phone even when your PC is asleep or offline.
- **Aggressive zero-cost guardrails:** Before creating any VM, the scripts lock your Oracle account with **hard Compartment Quotas** (blocking paid compute, extra regions, databases, load balancers, Kubernetes, and oversized disks) plus a **$1 monthly budget** that emails you at the very first cent (`$0.01`).
- **Locked down by default:** Zero open public TCP/UDP ports after setup, private **one-way Tailscale** access (your PC & phone can reach the VPS, but the VPS **cannot** reach back into your PC), and a **non-sudo `dev` user** for autonomous agents.
- **No console clicking & safe capacity retries:** Everything runs from your local terminal via the official Oracle CLI (`oci`), including a polite built-in retry loop for `"Out of host capacity"` errors—no handing your OCI private key to third-party bots.
- **Battle-tested live:** Every script and pitfall in this repo was verified end-to-end on a live Oracle Cloud PAYG tenancy, Ubuntu 24.04 Minimal ARM64, Tailscale, and T3 Code.

---

## Before You Start (Prerequisites)

1. An **Oracle Cloud (OCI) account upgraded to Pay As You Go (PAYG)** (free to upgrade; requires a credit card for verification, which dramatically improves VM availability and avoids Free Tier idle reclamation—our scripts keep your actual spend at `$0.00`).
2. **Windows 10/11** with PowerShell (the local OCI automation scripts are `.ps1`; the VPS bootstrap script `scripts/03-bootstrap-vps.sh` is plain Linux `bash` and works from macOS/Linux too).
3. A free personal **Tailscale** account (installed on your PC and phone).
4. Whichever AI coding subscriptions you use (works with **Claude Pro/Max**, **Google AI Pro**, **OpenCode Go**, and **T3 Code**—all optional/mix-and-match).

> **Quick Note on `2 OCPU / 12 GB` vs. `4 OCPU / 24 GB`:**
> Oracle's public docs currently conflict between `1,500 OCPU-h / 9,000 GB-h` (`2/12` always-on) and `3,000 OCPU-h / 18,000 GB-h` (`4/24` always-on) for PAYG accounts. All scripts default to **`2 OCPU / 12 GB`** (guaranteed `$0.00` under both pages, plus 8 GB swap) and include a safe, honest month-long test procedure if you want to verify `4/24` on your own account. See [docs/02-zero-cost-guardrails.md](docs/02-zero-cost-guardrails.md).

---

## Option 1: Let Your AI Agent Set It Up for You (Fastest)

Don't want to read every doc yourself? Copy and paste the prompt below into **Claude Code**, **Antigravity**, **OpenCode**, **T3 Code**, or **Codex** on your computer—it will clone this repo, ask you a few quick questions, and guide you step by step while running the safe scripts for you:

```text
Clone https://github.com/matheus-mr/oracle-free-vps into my projects folder, read AGENT-SETUP-PROMPT.md and the docs/ folder, and walk me through setting up my own always-on $0/month Oracle Cloud ARM64 dev VPS from start to finish. Follow every safety rule in AGENT-SETUP-PROMPT.md: ask me the onboarding questions first, never skip the cost guardrails before launching a VM, wait for my manual browser logins when needed, verify the one-way Tailscale ACL and service PATH before closing public SSH, and explain each step in plain English.
```

For the full, detailed agent instruction sheet (which you can also paste directly if your agent doesn't have git access yet), see **[AGENT-SETUP-PROMPT.md](AGENT-SETUP-PROMPT.md)**.

---

## Option 2: Human Step-by-Step Guide

Prefer to run everything yourself? Follow the guides in order—each one assumes zero prior cloud experience:

| Step | Guide | What You'll Do |
|---|---|---|
| **1** | [Cloud Fundamentals & Trade-Offs](docs/01-cloud-fundamentals.md) | Plain-English OCI glossary, ARM64 compatibility, and honest pros & cons. |
| **2** | [Zero-Cost Guardrails](docs/02-zero-cost-guardrails.md) | Understand the 2/12 vs. 4/24 allowance, 5-layer cost protection, and classic OCI billing traps. |
| **3** | [OCI CLI & Provisioning](docs/03-oci-cli-provisioning.md) | Install `oci`, apply hard quotas + `$1` budget alerts, and launch your ARM64 VM (with safe capacity retries). |
| **4** | [VPS Hardening, Tailscale & T3 Code](docs/04-vps-setup-and-t3code.md) | Run the automated Linux bootstrap, lock in one-way Tailscale, sign into your AI harnesses, and close public port 22. |
| **5** | [Operations, Recovery & Teardown](docs/05-operations-and-recovery.md) | Disk/RAM hygiene, monthly maintenance, troubleshooting, break-glass recovery, and clean teardown. |
| **6** | [Windows → VPS Config Migration](docs/06-windows-to-vps-migration.md) | Safely bring over portable rules, skills, keybindings, Git identity, and lightweight MCPs without copying broken Windows DBs. |

---

## Want the Technical Deep Dive?

To keep this README easy to read, all architecture diagrams, security boundaries (`ubuntu` vs. `dev`), OOM-killer hierarchy, full script reference, and live-discovered OCI/Ubuntu/T3 quirks live in **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)**.

---

## Disclaimer & License

This project is an independent community blueprint and is not affiliated with Oracle, Tailscale, Anthropic, Google, OpenCode, or T3 Code. Always review Oracle's current [Always Free Resources](https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm) and monitor your billing dashboard—you are responsible for your own cloud account.

Released under the [MIT License](LICENSE).
