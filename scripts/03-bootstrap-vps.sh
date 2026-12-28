#!/usr/bin/env bash
# ==============================================================================
# 03-bootstrap-vps.sh
# Runs ON the newly provisioned Ubuntu 24.04 ARM64 Oracle Cloud VPS as `ubuntu`.
#
# Architecture:
#   - `ubuntu` = Admin user (sudo). Used ONLY for OS updates, Tailscale, admin.
#   - `dev`    = Non-sudo agent user. Runs T3 Code, Claude Code, Antigravity
#                CLI (agy), OpenCode, and holds ~/projects (blast-radius safety!).
#
# Usage:
#   chmod +x ~/03-bootstrap-vps.sh
#   ~/03-bootstrap-vps.sh                    # Recommended (no Docker)
#   ~/03-bootstrap-vps.sh --with-docker-admin # Installs Docker (admin `ubuntu` only, NOT `dev`)
# ==============================================================================
set -euo pipefail

WITH_DOCKER_ADMIN=false
DEV_USER="dev"

for arg in "$@"; do
    case "$arg" in
        --with-docker-admin) WITH_DOCKER_ADMIN=true ;;
        *) echo "Unknown option: $arg"; exit 1 ;;
    esac
done

if [[ "$EUID" -eq 0 ]]; then
    echo "[ERROR] Run this script as your admin user ('ubuntu'), NOT as root."
    exit 1
fi

ARCH="$(uname -m)"
echo "=== Bootstrapping OCI Dev VPS (admin=$USER, agent_user=$DEV_USER, arch=$ARCH) ==="
if [[ "$ARCH" != "aarch64" ]]; then
    echo "[WARN] Expected aarch64 (ARM64), detected $ARCH. Continuing anyway..."
fi

APT_OPTS=(-o DPkg::Lock::Timeout=300)

# ------------------------------------------------------------------------------
# 0. Wait for First-Boot cloud-init to Finish (Prevents apt Lock Races)
# ------------------------------------------------------------------------------
echo ""
echo "=== [0/8] Waiting for cloud-init to finish first boot ==="
if command -v cloud-init >/dev/null 2>&1; then
    sudo cloud-init status --wait >/dev/null 2>&1 || true
fi

# ------------------------------------------------------------------------------
# 1. Verify Root Filesystem Expanded to Full Boot Volume
# ------------------------------------------------------------------------------
echo ""
echo "=== [1/8] Checking root disk expansion ==="
sudo apt-get "${APT_OPTS[@]}" update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get "${APT_OPTS[@]}" install -y -qq cloud-guest-utils e2fsprogs >/dev/null
ROOT_SRC="$(findmnt -n -o SOURCE /)"
if [[ "$ROOT_SRC" =~ ^(/dev/[a-z]+)([0-9]+)$ ]]; then
    DISK="${BASH_REMATCH[1]}"
    PART="${BASH_REMATCH[2]}"
    sudo growpart "$DISK" "$PART" 2>/dev/null || true
    sudo resize2fs "$ROOT_SRC" 2>/dev/null || true
elif [[ "$ROOT_SRC" =~ ^(/dev/nvme[0-9]+n[0-9]+)p([0-9]+)$ ]]; then
    DISK="${BASH_REMATCH[1]}"
    PART="${BASH_REMATCH[2]}"
    sudo growpart "$DISK" "$PART" 2>/dev/null || true
    sudo resize2fs "$ROOT_SRC" 2>/dev/null || true
fi
df -h /

# ------------------------------------------------------------------------------
# 2. Configure 8 GB Swapfile Safety Net (Idempotent Recovery on Interrupt)
# ------------------------------------------------------------------------------
echo ""
echo "=== [2/8] Configuring 8 GB swapfile ==="
SWAP_EXPECTED_BYTES=$((8 * 1024 * 1024 * 1024))
SWAP_ACTUAL_BYTES=0
if [[ -f /swapfile ]]; then
    SWAP_ACTUAL_BYTES="$(stat -c%s /swapfile 2>/dev/null || echo 0)"
fi

if [[ ! -f /swapfile ]] || [[ "$SWAP_ACTUAL_BYTES" -lt "$SWAP_EXPECTED_BYTES" ]]; then
    sudo swapoff /swapfile 2>/dev/null || true
    sudo rm -f /swapfile
    sudo fallocate -l 8G /swapfile
    sudo chmod 600 /swapfile
    sudo mkswap /swapfile
fi

if ! swapon --show=NAME --noheadings | grep -qx '/swapfile'; then
    sudo chmod 600 /swapfile
    sudo mkswap /swapfile >/dev/null 2>&1 || true
    sudo swapon /swapfile
fi

if ! grep -q '^/swapfile ' /etc/fstab; then
    echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
fi
free -h

cat <<'EOF' | sudo tee /etc/sysctl.d/99-vps-tuning.conf >/dev/null
vm.swappiness=10
vm.vfs_cache_pressure=50
fs.inotify.max_user_watches=524288
fs.inotify.max_user_instances=512
EOF
sudo sysctl --system >/dev/null

# ------------------------------------------------------------------------------
# 3. OS Updates, Unattended Security Patches & Journald Disk Cap
# ------------------------------------------------------------------------------
echo ""
echo "=== [3/8] Updating OS & configuring unattended security upgrades ==="
sudo DEBIAN_FRONTEND=noninteractive apt-get "${APT_OPTS[@]}" upgrade -y -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get "${APT_OPTS[@]}" install -y -qq \
    unattended-upgrades fail2ban \
    git build-essential curl wget jq unzip ca-certificates gnupg \
    ripgrep fd-find tmux htop lsof pkg-config

cat <<'EOF' | sudo tee /etc/apt/apt.conf.d/51unattended-upgrades-local >/dev/null
Unattended-Upgrade::Automatic-Reboot "false";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
EOF
sudo systemctl enable --now unattended-upgrades

sudo mkdir -p /etc/systemd/journald.conf.d
cat <<'EOF' | sudo tee /etc/systemd/journald.conf.d/99-size-limit.conf >/dev/null
[Journal]
SystemMaxUse=200M
EOF
sudo systemctl restart systemd-journald

# ------------------------------------------------------------------------------
# 4. SSH Hardening (00-hardening.conf Wins First-Match!) + fail2ban
# ------------------------------------------------------------------------------
echo ""
echo "=== [4/8] Hardening SSH & verifying effective sshd config ==="
cat <<'EOF' | sudo tee /etc/ssh/sshd_config.d/00-hardening.conf >/dev/null
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
PubkeyAuthentication yes
X11Forwarding no
MaxAuthTries 4
EOF
sudo sshd -t
sudo systemctl reload ssh || sudo systemctl reload sshd

# Verify OpenSSH effective values (capture first so pipefail never triggers SIGPIPE on grep -q!)
SSHD_EFFECTIVE="$(sudo sshd -T)"
if ! grep -qx 'passwordauthentication no' <<< "$SSHD_EFFECTIVE"; then
    echo "[ERROR] sshd still allows password authentication! Inspect /etc/ssh/sshd_config.d/"
    exit 1
fi
if ! grep -qx 'permitrootlogin no' <<< "$SSHD_EFFECTIVE"; then
    echo "[ERROR] sshd still allows root login! Inspect /etc/ssh/sshd_config.d/"
    exit 1
fi
echo "[OK] Verified effective sshd config: PasswordAuthentication=no, PermitRootLogin=no"
sudo systemctl enable --now fail2ban

# ------------------------------------------------------------------------------
# 5. Create Non-Sudo Agent User (`dev`) + Systemd Lingering + Shell OOM Reset
# ------------------------------------------------------------------------------
echo ""
echo "=== [5/8] Setting up non-sudo agent user '$DEV_USER' ==="
if ! id -u "$DEV_USER" >/dev/null 2>&1; then
    sudo adduser --disabled-password --gecos "T3 Code Agent User" "$DEV_USER"
fi

# Ensure `dev` is NOT in sudo or docker groups
sudo deluser "$DEV_USER" sudo >/dev/null 2>&1 || true
sudo deluser "$DEV_USER" docker >/dev/null 2>&1 || true

# Perform ALL writes inside `dev`'s home AS `dev` (never as root!), so even on a
# re-run a compromised agent cannot trick root via symlinks inside /home/dev.
DEV_HOME="$(getent passwd "$DEV_USER" | cut -d: -f6)"
DEV_PATH="${DEV_HOME}/.local/bin:${DEV_HOME}/.opencode/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

if [[ -f "$HOME/.ssh/authorized_keys" ]]; then
    sudo -u "$DEV_USER" -H bash -c '
        set -euo pipefail
        umask 077
        mkdir -p "$HOME/.ssh"
        chmod 700 "$HOME/.ssh"
        cat > "$HOME/.ssh/authorized_keys"
        chmod 600 "$HOME/.ssh/authorized_keys"
    ' < "$HOME/.ssh/authorized_keys"
fi

sudo -u "$DEV_USER" -H bash -s -- "$DEV_PATH" <<'DEVEOF'
set -euo pipefail
DEV_PATH="$1"
mkdir -p "$HOME/projects" "$HOME/.local/bin" "$HOME/.config/environment.d"

# Write systemd user environment.d BEFORE enabling linger so user@<uid>.service
# picks up the real PATH immediately on first start! Must be named 999-* so it
# sorts AFTER Ubuntu's /usr/lib/environment.d/99-environment.conf (which resets
# PATH from /etc/environment) and 990-snapd.conf.
rm -f "$HOME/.config/environment.d/10-dev-path.conf"
printf 'PATH=%s\n' "$DEV_PATH" > "$HOME/.config/environment.d/999-dev-path.conf"

# Prepend OOM score reset at the VERY TOP of .bashrc (above Ubuntu's non-interactive
# early-return guard) and .profile so SSH shells launched via tailscaled (-900) do
# not inherit OOM protection for runaway builds/agents. Raising oom_score_adj to 0
# requires no privileges.
OOM_RESET_LINE='echo 0 > /proc/self/oom_score_adj 2>/dev/null || true'
for rc in "$HOME/.bashrc" "$HOME/.profile"; do
    touch "$rc"
    if ! grep -q '/proc/self/oom_score_adj' "$rc"; then
        tmp_rc="$(mktemp)"
        printf '%s\n' "$OOM_RESET_LINE" > "$tmp_rc"
        cat "$rc" >> "$tmp_rc"
        mv "$tmp_rc" "$rc"
    fi
    if ! grep -q '\.opencode/bin' "$rc"; then
        echo 'export PATH="$HOME/.local/bin:$HOME/.opencode/bin:$PATH"' >> "$rc"
    fi
done
DEVEOF

# Essential: keeps `dev`'s T3 Code systemd user service running after SSH logout & reboot
sudo loginctl enable-linger "$DEV_USER"
# If dev's user systemd instance was already running (re-run), update its live PATH directly.
# Use `sudo test -S` because /run/user/<uid> is 0700 owned by `dev` (unreadable by `ubuntu`).
DEV_UID="$(id -u "$DEV_USER")"
if sudo test -S "/run/user/${DEV_UID}/bus"; then
    sudo -u "$DEV_USER" XDG_RUNTIME_DIR="/run/user/${DEV_UID}" systemctl --user set-environment "PATH=${DEV_PATH}" >/dev/null 2>&1 || true
    sudo -u "$DEV_USER" XDG_RUNTIME_DIR="/run/user/${DEV_UID}" systemctl --user daemon-reload >/dev/null 2>&1 || true
    echo "[INFO] Updated live systemd --user PATH for '$DEV_USER'. If T3 Code is already running, run 't3 service restart' as '$DEV_USER'."
fi

# ------------------------------------------------------------------------------
# 6. Install Tailscale (Write OOM Drop-In BEFORE Starting tailscaled!)
# ------------------------------------------------------------------------------
echo ""
echo "=== [6/8] Installing Tailscale ==="
# Write OOM protection drop-in BEFORE installing/starting tailscaled so it takes
# effect immediately on first start. (OpenSSH sshd already protects its own listener;
# dev's .bashrc/.profile reset oom_score_adj back to 0 so SSH child builds aren't shielded.)
OOM_CREATED=false
if [[ ! -f /etc/systemd/system/tailscaled.service.d/oom.conf ]]; then
    sudo mkdir -p /etc/systemd/system/tailscaled.service.d
    cat <<'EOF' | sudo tee /etc/systemd/system/tailscaled.service.d/oom.conf >/dev/null
[Service]
OOMScoreAdjust=-900
EOF
    sudo systemctl daemon-reload
    OOM_CREATED=true
fi

TAILSCALE_WAS_ACTIVE=false
if systemctl is-active --quiet tailscaled 2>/dev/null; then
    TAILSCALE_WAS_ACTIVE=true
fi

if ! command -v tailscale >/dev/null 2>&1; then
    curl -fsSL https://tailscale.com/install.sh | sh
fi
sudo systemctl enable --now tailscaled
if [[ "$OOM_CREATED" == "true" && "$TAILSCALE_WAS_ACTIVE" == "true" ]]; then
    echo "[INFO] Tailscale OOM drop-in was added while tailscaled was already active; it will take effect after 'sudo systemctl restart tailscaled' or reboot."
fi

# ------------------------------------------------------------------------------
# 7. Install Core Dev Toolchains (GitHub CLI, Node.js 22 LTS, pnpm, Optional Docker)
# ------------------------------------------------------------------------------
echo ""
echo "=== [7/8] Installing GitHub CLI, Node.js 22 LTS, pnpm ==="
if ! command -v gh >/dev/null 2>&1; then
    sudo mkdir -p -m 755 /etc/apt/keyrings
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null
    sudo chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        | sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null
    sudo apt-get "${APT_OPTS[@]}" update -qq
    sudo DEBIAN_FRONTEND=noninteractive apt-get "${APT_OPTS[@]}" install -y -qq gh
fi

if ! command -v node >/dev/null 2>&1; then
    curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
    sudo DEBIAN_FRONTEND=noninteractive apt-get "${APT_OPTS[@]}" install -y -qq nodejs
fi
if ! command -v pnpm >/dev/null 2>&1; then
    sudo npm install -g pnpm
fi

# Optional Docker Engine: writes log-rotation config BEFORE installing, admin `ubuntu` ONLY (docker group = root!)
if [[ "$WITH_DOCKER_ADMIN" == "true" ]]; then
    echo "[INFO] Installing Docker Engine (admin '$USER' only — '$DEV_USER' is NOT added for security)..."
    sudo mkdir -p /etc/docker
    DOCKER_CFG_CREATED=false
    if [[ ! -f /etc/docker/daemon.json ]]; then
        cat <<'EOF' | sudo tee /etc/docker/daemon.json >/dev/null
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  }
}
EOF
        DOCKER_CFG_CREATED=true
    else
        echo "[WARN] /etc/docker/daemon.json already exists; leaving it untouched."
    fi

    if ! command -v docker >/dev/null 2>&1; then
        curl -fsSL https://get.docker.com | sudo sh
    fi
    sudo usermod -aG docker "$USER"
    sudo systemctl enable --now docker
    if [[ "$DOCKER_CFG_CREATED" == "true" ]]; then
        sudo systemctl restart docker
    fi
fi

# ------------------------------------------------------------------------------
# 8. Install uv, Claude Code, Antigravity CLI (agy), OpenCode & T3 Code for `dev`
# ------------------------------------------------------------------------------
echo ""
echo "=== [8/8] Installing uv, AI Harnesses & T3 Code for user '$DEV_USER' ==="
sudo -u "$DEV_USER" -H bash -lc '
set -euo pipefail
cd "$HOME"
export PATH="$HOME/.local/bin:$HOME/.opencode/bin:$PATH"

echo "-> Installing uv..."
if ! command -v uv >/dev/null 2>&1; then
    curl -LsSf https://astral.sh/uv/install.sh | sh
fi

echo "-> Installing Claude Code..."
if ! command -v claude >/dev/null 2>&1; then
    curl -fsSL https://claude.ai/install.sh | bash
else
    echo "   [OK] claude already installed."
fi

echo "-> Installing Google Antigravity CLI (agy)..."
if ! command -v agy >/dev/null 2>&1; then
    curl -fsSL https://antigravity.google/cli/install.sh | bash
else
    echo "   [OK] agy already installed."
fi

echo "-> Installing OpenCode..."
if ! command -v opencode >/dev/null 2>&1; then
    curl -fsSL https://opencode.ai/install | bash
else
    echo "   [OK] opencode already installed."
fi

echo "-> Installing T3 Code..."
if ! command -v t3 >/dev/null 2>&1; then
    curl -fsSL https://t3.codes/install.sh | sh
else
    echo "   [OK] t3 already installed."
fi

echo ""
echo "Installed versions for user $USER:"
echo "  node     : $(node --version 2>/dev/null || echo missing)"
echo "  gh       : $(gh --version 2>/dev/null | head -n1 || echo missing)"
echo "  uv       : $(uv --version 2>/dev/null || echo missing)"
echo "  claude   : $(claude --version 2>/dev/null || echo missing)"
echo "  agy      : $(agy --version 2>/dev/null || echo missing)"
echo "  opencode : $(opencode --version 2>/dev/null || echo missing)"
echo "  t3       : $(t3 --version 2>/dev/null || echo missing)"
'

# ------------------------------------------------------------------------------
# Summary & Interactive Next Steps
# ------------------------------------------------------------------------------
echo ""
echo "========================================================================"
echo " BOOTSTRAP COMPLETE!"
echo "========================================================================"
echo "STEP 1 (as admin 'ubuntu', right here):"
echo "  a) First REPLACE your Tailscale policy with the tag:vps one-way ACL (see docs/04-vps-setup-and-t3code.md)."
echo "  b) Connect Tailscale with tag:vps (auto-disables 180-day key expiry!):"
echo "       sudo tailscale up --ssh --hostname=oci-dev-vps --advertise-tags=tag:vps"
echo ""
echo "STEP 2 (from Windows PowerShell — SSH DIRECTLY as '$DEV_USER' over Tailscale):"
echo "  ssh $DEV_USER@oci-dev-vps"
echo "  Then inside that '$DEV_USER' shell, verify service PATH and authenticate:"
echo "       systemctl --user show-environment | grep ^PATH"
echo "       gh auth login && gh auth setup-git"
echo "       claude auth login"
echo "       agy login"
echo "       opencode auth login"
echo "       t3 environment name \"OCI Dev VPS\""
echo "       t3 up --connect --headless"
echo "       t3 connect publish"
echo ""
echo "STEP 3 (Optional one-time T3 OOM protection — see docs/04-vps-setup-and-t3code.md §4.4),"
echo "       then lock down public port 22 from Windows PowerShell:"
echo "       .\\scripts\\04-lockdown-public-ssh.ps1"
echo "========================================================================"
