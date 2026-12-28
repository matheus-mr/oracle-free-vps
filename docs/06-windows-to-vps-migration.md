# 06 — Migrating From Windows to Your Linux ARM64 VPS

Once your VPS is provisioned, locked down over Tailscale, and signed into
GitHub, Claude Code, Antigravity, OpenCode, and T3 Code
([04-vps-setup-and-t3code.md](04-vps-setup-and-t3code.md)), you can bring over
your personal rules, skills, keybindings, themes, workflows, and MCP setups
from Windows—**without breaking Linux paths, corrupting databases, or leaking
Windows credentials**.

---

## 1. The Golden Rule: What Migrates vs. What Must Stay Behind

Moving from Windows (`C:\Users\<You>\...`, x86_64) to Ubuntu Linux
(`/home/dev/...`, ARM64) is **not** a raw folder copy. Many local tool folders
contain OS-specific paths, compiled Windows binaries, machine identity IDs, or
SQLite databases keyed to `C:\` paths.

| Tool | Copy Cleanly (`ready-to-apply/`) | Review & Adapt First (`review-before-apply/`) | NEVER Copy Raw (Recreate / Re-Auth on Linux) |
|---|---|---|---|
| **T3 Code** | `keybindings.json`, `themes/`, `workflows/` | `settings.json`, `client-settings.json` (adapt paths & MCP commands) | `statev2.sqlite*` (Windows paths), `environment-id` (**would collide with your PC in T3 Connect!**), `usage-host-id`, `secrets/`, `clerk/`, `providers/`, `worktrees/` |
| **Claude Code** | `CLAUDE.md`, `skills/` | `settings.json` (check hooks & shell commands for Windows paths/PowerShell) | `.credentials.json`, `.claude.json` (re-run `claude auth login`), `projects/` (keyed by `C--Users-...`), `sessions/`, `shell-snapshots/` |
| **Antigravity (`agy`)** | `GEMINI.md`, `keybindings.json`, `skills/` | `settings.json`, `mcp_config.json` (adapt Windows paths/binaries) | `AppData\Roaming\Antigravity\credential-user-scope` (re-run `agy login`), `conversations/`, `brain/`, `conversation_summaries.db` |
| **OpenCode** | `AGENTS.md`, `skills/`, `package.json` | `opencode.json` / `opencode.jsonc`, `cli.json` | `node_modules/` (Windows binaries — run `npm install` on Linux), `*.ps1` scripts (PowerShell won't run as-is), `~/.local/share/opencode/opencode.db*`, auth tokens (`opencode auth login`) |
| **Git & GitHub** | Safe global settings (`user.name`, `user.email`, `init.defaultBranch`) | Generated `git-identity-commands.sh` | Windows `credential.helper = manager` (use `gh auth login && gh auth setup-git` on Linux), local unpushed repos (push to GitHub, clone fresh!) |

> **Why not copy `statev2.sqlite` or `opencode.db`?**
> Every thread and session inside those databases stores absolute Windows
> project/worktree paths (`C:\Users\...\project`) and Windows shell metadata.
> Copying them onto Linux causes broken worktrees, missing files, and cryptic
> agent errors. Instead, keep your Windows PC and your VPS as **two separate
> T3 Code environments** (Section 5 below).

---

## 2. Step 1 — Export Your Portable Bundle on Windows

Run the helper script from `oracle-free-vps/` in Windows PowerShell. It writes
strictly outside your git repository (into `~/.oci-dev-vps/migration-bundle/`),
excludes all secrets/DBs/Windows binaries, and runs a safety scan for Windows
paths and inline API keys:

```powershell
.\scripts\05-export-portable-configs.ps1
```

*(Optional: if you want a **read-only searchable archive** of your old Windows
Claude/Antigravity prompt history on the VPS so agents can grep past decisions
even when your PC is off, add `-IncludeHistoryArchive`. It is placed in a
separate `archive-windows-sessions/` folder and never touches live Linux DBs.)*

### Inspect the Scan Report Before Transferring
Open the generated scan report:

```powershell
notepad "$HOME\.oci-dev-vps\migration-bundle\staging\SCAN-REPORT.txt"
```

- **`[WINDOWS_PATH_OR_SCRIPT]`**: Normal in `review-before-apply/` files (e.g.,
  an MCP server pointing to `C:\...` or a `.ps1` script). You will adapt those
  lines for Linux in Step 3.
- **`[POSSIBLE_SECRET]`**: The scanner flags any line that looks like an inline
  API key, cookie, or token (**without printing the secret value**). Decide
  whether you actually want that token on the VPS; if not, scrub it from
  `staging\review-before-apply\` and rebuild the tarball before `scp`:
  ```powershell
  tar -czf "$HOME\.oci-dev-vps\migration-bundle\portable-configs.tar.gz" -C "$HOME\.oci-dev-vps\migration-bundle\staging" .
  ```

---

## 3. Step 2 — Copy & Apply `ready-to-apply/` on the VPS

Transfer the tarball over Tailscale directly to the non-sudo **`dev`** user:

```powershell
scp "$HOME\.oci-dev-vps\migration-bundle\portable-configs.tar.gz" dev@oci-dev-vps:~/
```

SSH into the VPS as **`dev`** (`ssh dev@oci-dev-vps`) and extract the bundle:

```bash
mkdir -p ~/migration-bundle
tar -xzf ~/portable-configs.tar.gz -C ~/migration-bundle
cat ~/migration-bundle/MANIFEST.txt
```

Now apply the OS-portable files from `ready-to-apply/` (each `if` safely skips
anything you did not have on Windows):

```bash
B=~/migration-bundle/ready-to-apply

# 1. Claude Code rules & skills (tip: skip skills/synced/ if you don't want old marketplace caches)
mkdir -p ~/.claude
[ -f "$B/claude/CLAUDE.md" ] && cp "$B/claude/CLAUDE.md" ~/.claude/
[ -d "$B/claude/skills" ]    && cp -r "$B/claude/skills" ~/.claude/

# 2. Antigravity (agy) rules, keybindings & skills
mkdir -p ~/.gemini
[ -f "$B/gemini/GEMINI.md" ]        && cp "$B/gemini/GEMINI.md" ~/.gemini/
[ -f "$B/gemini/keybindings.json" ] && cp "$B/gemini/keybindings.json" ~/.gemini/
[ -d "$B/gemini/skills" ]           && cp -r "$B/gemini/skills" ~/.gemini/
if [ -d "$B/gemini/antigravity-skills" ]; then
  mkdir -p ~/.gemini/antigravity
  cp -r "$B/gemini/antigravity-skills" ~/.gemini/antigravity/skills
fi

# 3. OpenCode rules, skills & package.json (reinstall Linux ARM64 deps cleanly!)
mkdir -p ~/.config/opencode
[ -f "$B/opencode/AGENTS.md" ]    && cp "$B/opencode/AGENTS.md" ~/.config/opencode/
[ -d "$B/opencode/skills" ]       && cp -r "$B/opencode/skills" ~/.config/opencode/
if [ -f "$B/opencode/package.json" ]; then
  cp "$B/opencode/package.json" ~/.config/opencode/
  (cd ~/.config/opencode && npm install)
fi

# 4. T3 Code keybindings, themes & workflows
mkdir -p ~/.t3/userdata ~/.t3/workflows
[ -f "$B/t3/keybindings.json" ] && cp "$B/t3/keybindings.json" ~/.t3/userdata/
[ -d "$B/t3/themes" ]           && cp -r "$B/t3/themes" ~/.t3/userdata/
[ -d "$B/t3/workflows" ]        && cp -r "$B/t3/workflows" ~/.t3/

# 5. Optional read-only history archive (if you passed -IncludeHistoryArchive)
if [ -d ~/migration-bundle/archive-windows-sessions ]; then
  mkdir -p ~/archive-windows-sessions
  cp -r ~/migration-bundle/archive-windows-sessions/* ~/archive-windows-sessions/
fi
```

---

## 4. Step 3 — Adapt Settings, Hooks & MCP Servers (`review-before-apply/`)

Never blindly overwrite Linux `settings.json` or `mcp_config.json` with a
Windows copy. Inspect each file in `~/migration-bundle/review-before-apply/`
first:

```bash
ls -la ~/migration-bundle/review-before-apply/
cat ~/migration-bundle/SCAN-REPORT.txt
```

### Common Things to Adapt for Linux ARM64
1. **Windows paths & shells**: Replace `C:\Users\<You>\...` with `/home/dev/...`
   and replace `powershell` / `cmd.exe` hook commands with POSIX `bash`
   commands.
2. **PowerShell helper scripts (`*.ps1`)**: The export script intentionally
   skipped any `*.ps1` scripts (for example, custom MCP wrapper scripts in
   `~/.config/opencode/`). Either rewrite them as a small bash/Node script on
   Linux or remove that entry from `opencode.json` / `opencode.jsonc`.
3. **MCP Servers on Linux ARM64** (minimalist tip: prefer remote HTTP MCPs!):
   - **Remote HTTP MCPs (lowest bloat, zero RAM/disk)**: Instead of porting
     dozens of local Windows MCP daemons, consider installing only lightweight
     remote HTTP MCPs such as **Context7** (`https://mcp.context7.com/mcp`) —
     see [04-vps-setup-and-t3code.md](04-vps-setup-and-t3code.md) §4.6 for the
     exact commands for Claude, Antigravity, and OpenCode.
   - **NPX / UVX MCP servers**: Node/Python servers work identically on Linux
     ARM64 once `node`/`npx` and `uvx` are installed (already installed by
     `03-bootstrap-vps.sh`).
   - **Compiled CLI MCP servers**: Install the **Linux ARM64** binary (or
     install via `npm`/`cargo`/`uv` on the VPS) and verify it is on `dev`'s
     `PATH` (including `~/.config/environment.d/999-dev-path.conf` so T3's
     background daemon sees it!).
   - **T3 Code `settings.json` merge**: Do **not** blindly overwrite
     `~/.t3/userdata/settings.json`! When copying UI/editor preferences,
     **preserve `"environmentName": "OCI Dev VPS"`** and strip Windows-only
     project UUIDs/paths. Configure T3's MCP servers cleanly through the
     **T3 Code UI (Settings → MCP Servers)** on the `OCI Dev VPS` environment.
4. **Harness plugins**: Reinstall Claude Code / Antigravity plugins cleanly
   inside the Linux CLI rather than copying Windows plugin cache directories.

Once you have edited any settings file you want to keep, copy it into place
(for example `~/.claude/settings.json`, `~/.gemini/settings.json`,
`~/.gemini/mcp_config.json`, or `~/.config/opencode/opencode.json`), then
restart the T3 background service so it picks up changes:

```bash
t3 service restart
```

---

## 5. Step 4 — Git Identity & Cloning Your Private GitHub Repos

On the VPS as **`dev`**, review and run the portable Git identity script (it
sets only safe keys like `user.name`, `user.email`, `init.defaultBranch`, and
omits Windows Git Credential Manager):

```bash
cat ~/migration-bundle/review-before-apply/git-identity-commands.sh
bash ~/migration-bundle/review-before-apply/git-identity-commands.sh
```

Then confirm GitHub CLI auth (from Doc 04) and clone your private repos fresh
into `~/projects/`:

```bash
gh auth status
mkdir -p ~/projects
cd ~/projects

# Example: clone your private repos cleanly
gh repo clone <your-github-username>/<your-repo>
# List all your repos if you want to pick which ones to clone:
gh repo list --limit 50
```

> **Clean up the staging bundle once done:**
> ```bash
> rm -rf ~/migration-bundle ~/portable-configs.tar.gz
> ```
> *(Keep `~/archive-windows-sessions` if you opted into the read-only history
> archive.)*

---

## 6. Step 5 — T3 Code Multi-Environment & Active Thread Handoff

Instead of trying to merge SQLite databases across OSes, use T3 Code's built-in
multi-environment workflow:

1. **Both machines stay registered in T3 Connect (local-first architecture)**:
   - T3 Code is local-first (it does not cloud-sync thread databases across
     machines). Your **Windows PC** keeps all your historical local threads
     intact (viewable in the T3 app whenever your PC is awake).
   - Your **OCI Dev VPS** (`OCI Dev VPS`) becomes your primary always-on
     environment for all new work, accessible from desktop and mobile 24/7 even
     when your PC is powered off.
2. **Link the two environments (optional, for direct handoff)**:
   - On the VPS (or via T3 Code UI), check `t3 environment list`.
   - Use T3 Code's environment linking (`t3 environment link`) if you want an
     agent on your PC to hand off an active thread directly to `OCI Dev VPS`.
3. **Handing off an active work-in-progress branch**:
   - On Windows: commit & push your WIP branch to GitHub (`git push -u origin <branch>`).
   - On `OCI Dev VPS`: clone/fetch that branch and start a fresh thread (or use
     T3 thread handoff) pointing at `/home/dev/projects/<repo>`.
   - You immediately get clean Linux worktrees, full ARM64 toolchains, and zero
     broken `C:\` paths.

---

## 7. Step 6 — End-to-End Verification Checklist

Run these quick checks as **`dev`** on `oci-dev-vps`:

```bash
# 1. All 3 harnesses + T3 visible to BOTH shell and systemd background service
which claude agy opencode t3 gh git node python3 uv
systemctl --user show-environment | grep ^PATH

# 2. T3 Code daemon & T3 Connect healthy
t3 status
t3 connect status
t3 service status

# 3. Git identity & GitHub push access ready
git config --global --list
gh auth status
```

Finally, open **T3 Code** on your PC or phone, switch to **`OCI Dev VPS`**, add
one cloned repo from `/home/dev/projects/`, and send a 1-line test prompt on
each provider (**Claude**, **Antigravity**, and **OpenCode**) to confirm all
three harnesses, your rules/skills, and your MCP servers work end to end!
