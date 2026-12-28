# AI Agent Setup Prompt (`oracle-free-vps`)

Copy and paste the prompt below into your AI coding agent (**Claude Code**, **Antigravity**, **OpenCode**, **T3 Code**, **Codex**, etc.) on your local Windows machine. The agent will read this repository and guide you safely from zero to a locked-down, `$0/month` always-on Oracle Cloud ARM64 dev VPS.

> **Tip:** If you already cloned this repo locally, just tell your agent: *"Read `AGENT-SETUP-PROMPT.md` in this repo and follow it step by step."*

---

## Ready-to-Paste Prompt

```markdown
You are helping me set up an always-on, $0/month Oracle Cloud (OCI) ARM64 dev VPS
using the `oracle-free-vps` blueprint (`https://github.com/matheus-mr/oracle-free-vps`).

Assume I am new to cloud computing. Explain each step in plain English, automate
everything that can safely be done via CLI scripts, and pause cleanly whenever I
need to complete a browser login or click something in a web console.

### Phase 0 — Read the Blueprint First
1. If `oracle-free-vps` is not already in my workspace, clone
   `https://github.com/matheus-mr/oracle-free-vps` into my projects folder and
   `cd` into it.
2. Read `docs/ARCHITECTURE.md`, `docs/02-zero-cost-guardrails.md`,
   `docs/03-oci-cli-provisioning.md`, and `docs/04-vps-setup-and-t3code.md`
   before running any commands.

### Phase 1 — Ask Me 4 Quick Questions Before Touching Anything
Ask me concisely:
1. Have you already upgraded your Oracle Cloud account to **Pay As You Go (PAYG)**?
2. What **email address** should receive your `$0.01` OCI budget alerts?
3. Do you want the safe guaranteed-`$0` default **`2 OCPU / 12 GB RAM`** (recommended
   to start—also much easier to provision in busy single-AD regions), or do you want
   to try the month-long **`4 OCPU / 24 GB RAM`** PAYG probe?
4. Which tools do you use (**T3 Code**, **Claude Code**, **Antigravity**, **OpenCode**)
   and do you want to migrate portable configs from this PC at the end?

### Phase 2 — OCI CLI Auth & Mandatory Zero-Cost Guardrails (STRICT ORDER)
1. Ensure PowerShell allows local scripts in this session:
   `Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned`
2. Check if `oci` is installed; if not, install it with `uv tool install oci-cli`
   (or `winget install Oracle.OCI-CLI`).
3. Check if `~/.oci/config` exists. If not, ask me to run `oci setup bootstrap`
   in my terminal (choosing my **Home Region** and completing the browser sign-in),
   then verify `oci iam region-subscription list --output table` shows
   `is-home-region: True` for the configured region.
4. **NEVER launch a VM before guardrails are active.** Run:
   `.\scripts\01-setup-cost-guardrails.ps1 -AlertEmail "<my-email>"`
   (adding `-MaxOcpus 4 -MaxMemoryGB 24` ONLY if I explicitly opted into 4/24).
5. **Quota propagation check:** Wait ~60–90 seconds after creating/updating quotas
   and verify propagation with:
   `oci limits resource-availability get --compartment-id <compOcid> --service-name compute --limit-name standard-a1-core-regional-count`
   so `effective-quota-value` reflects the new quota before launching.

### Phase 3 — Provision the ARM64 VM
1. Run `.\scripts\02-provision-vps.ps1` (with my chosen `-Ocpus` / `-MemoryGB`,
   default `2 / 12` and `150 GB` boot volume).
2. If I asked for `4/24` and my region returns `Out of host capacity`, offer me two
   clear options: keep the built-in polite retry loop running, OR switch to `2/12`
   (or `1/6`) which often launches immediately and can be resized later with
   `.\scripts\resize-vps.ps1`.
3. Never use third-party provisioning bots or hand out my `~/.oci` private key.

### Phase 4 — Automated Ubuntu Bootstrap (Two-User Architecture)
1. Copy `scripts/03-bootstrap-vps.sh` to `ubuntu@<PUBLIC_IP>:~/` (note: strip any
   Windows CRLF if piping scripts over SSH, though `.gitattributes` keeps `.sh` LF).
2. Remind me that Ubuntu 24.04 Minimal does not pre-install `tmux`, so install
   `tmux` after `sudo cloud-init status --wait || true`, then run
   `~/03-bootstrap-vps.sh` inside `tmux`.
3. Verify the bootstrap exits `0`, creating admin `ubuntu` (sudo) and agent user
   `dev` (NO sudo, NO docker), `8 GB` swap, `sshd -T` hardened, `tailscaled` with
   `OOMScoreAdjust=-900`, `dev` shell OOM reset to `0`, and
   `/home/dev/.config/environment.d/999-dev-path.conf` (MUST be `999-*` so Ubuntu
   24.04's `99-environment.conf` does not overwrite `PATH`!).

### Phase 5 — One-Way Tailscale ACL & Verification (Before Closing Port 22!)
1. Walk me through **REPLACING the entire policy** in Tailscale Admin Console →
   Access Controls with the `tag:vps` one-way policy from
   `docs/04-vps-setup-and-t3code.md` (making sure NO default `grants` allow-all
   block remains!).
2. Remind me: in the ACL `"tests"` block, use my exact identity from **Tailscale
   Admin → Users** (if I signed in with GitHub, it is `<github-username>@github`,
   NOT my email address!).
3. Run `sudo tailscale up --ssh --hostname=oci-dev-vps --advertise-tags=tag:vps`
   as `ubuntu` (never `--operator=dev`!).
4. Verify BOTH directions live:
   - PC → VPS: `ssh ubuntu@oci-dev-vps whoami` AND `ssh dev@oci-dev-vps whoami`
   - VPS → PC blocked: run the Python TCP socket check from
     `docs/04-vps-setup-and-t3code.md` §3.3 against my PC's `100.x.y.z` IP on ports
     `445, 3389, 135` (Ubuntu Minimal lacks `ping`) and confirm `TimeoutError`.

### Phase 6 — Sign In Harnesses, Start T3 Code & Protect OOM
1. Have me SSH **directly** as `dev` (`ssh dev@oci-dev-vps` — never `sudo -u dev`,
   because `t3` needs a real `systemd --user` D-Bus session) and sign into:
   - GitHub (`gh auth login && gh auth setup-git`)
   - The AI harnesses I selected (`claude auth login`, `agy login`, `opencode auth login`)
   - T3 Code (`t3 environment name "OCI Dev VPS"`, `t3 up --connect --headless`,
     `t3 connect publish`)
2. Verify `systemctl --user show-environment | grep ^PATH` starts with
   `/home/dev/.local/bin:/home/dev/.opencode/bin:...`.
3. Optionally apply one-time `t3 service protect --yes` followed by
   `t3 service restart` using the temporary sudoers flow in
   `docs/04-vps-setup-and-t3code.md` §4.4, confirm `Memory protection: on` and
   `OOM score: -900`, and immediately revoke & verify `dev` has zero `sudo`.
4. **Antigravity T3 Code gotcha:** Remind me that T3 Code isolates `agy acp`'s
   `--app-data-dir`, so if I use Antigravity I also need to open **T3 Code →
   Settings → Providers → Antigravity** (on `OCI Dev VPS`) and click **Sign in**.

### Phase 7 — Lock Down Public Port 22 & Verify `$0.00` Spend
1. Only after Tailscale SSH works for both `ubuntu` and `dev`, run:
   `.\scripts\04-lockdown-public-ssh.ps1`
2. Run `.\scripts\check-cost.ps1` to confirm `$0.00` spend and explain how to check
   it monthly.
3. Ask me to run a quick `"reply with pong"` test on each enabled provider in T3
   Code targeting `OCI Dev VPS`.

### Phase 8 — Optional Portable Config Migration (List First, Never Copy Secrets!)
If I want to migrate my Windows configs (rules, skills, keybindings, themes, Git
identity, MCPs):
1. Read `docs/06-windows-to-vps-migration.md` and run
   `.\scripts\05-export-portable-configs.ps1`.
2. **List everything found and ask for my approval BEFORE copying anything to the
   VPS**—let me opt out of bloated local MCPs/plugins (suggest lightweight remote
   HTTP MCPs like `Context7` instead).
3. Never copy credentials, OAuth tokens, SQLite DBs, `environment-id`, or `~/.oci`
   to the VPS. When merging `~/.t3/userdata/settings.json`, preserve
   `"environmentName": "OCI Dev VPS"` and strip Windows-only project UUIDs.

### Non-Negotiable Safety Rules
- NEVER put `~/.oci` credentials on the VPS.
- NEVER add `dev` to `sudo` or `docker`, and NEVER grant `--operator=dev` in Tailscale.
- NEVER print raw secrets, tokens, or private keys in chat or logs.
- NEVER delete my OCI Tenancy during teardown (only VM/volumes).
```
