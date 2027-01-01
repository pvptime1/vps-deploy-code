#!/usr/bin/env bash
set -Eeuo pipefail

APP_DIR="/opt/pvp-vps-deploy-bot"
SERVICE="pvp-vps-deploy-bot"

# Animated installer
spin() {
  local msg="$1"; shift
  local frames='|/-\'
  "$@" &
  local pid=$!
  local i=0
  while kill -0 "$pid" 2>/dev/null; do
    printf "\r\033[1;36m[%s]\033[0m %s" "${frames:i++%4:1}" "$msg"
    sleep 0.15
  done
  wait "$pid"
  printf "\r\033[1;32m[✓]\033[0m %s\n" "$msg"
}

banner() {
cat <<'EOF'
 ____  _   _______   __   __ ____  ____  
|  _ \| | | |  __ \  \ \ / /|  _ \|  _ \ 
| |_) | | | | |__) |  \ V / | |_) | |_) |
|  __/| |_| |  ___/    | |  |  __/|  __/ 
|_|    \___/|_|        |_|  |_|   |_|     
        PVP VPS DEPLOY BOT
EOF
}
banner
if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root: sudo bash install.sh"
  exit 1
fi
if ! grep -qiE 'ubuntu|debian' /etc/os-release; then
  echo "This installer currently supports Ubuntu/Debian hosts."
  exit 1
fi

mkdir -p "$APP_DIR"
spin "Updating package lists" apt-get update -y
spin "Installing system dependencies" apt-get install -y python3 python3-venv python3-pip snapd curl
if ! command -v lxd >/dev/null 2>&1; then
  spin "Installing LXD (Snap)" snap install lxd
fi
if ! getent group lxd >/dev/null; then
  groupadd --system lxd
fi
id pvpbot >/dev/null 2>&1 || useradd --system --create-home --home-dir /var/lib/pvpbot --shell /usr/sbin/nologin pvpbot
usermod -aG lxd pvpbot

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cp "$SCRIPT_DIR/bot.py" "$APP_DIR/bot.py"
cp "$SCRIPT_DIR/requirements.txt" "$APP_DIR/requirements.txt"
python3 -m venv "$APP_DIR/venv"
spin "Installing Python packages" "$APP_DIR/venv/bin/pip" install --upgrade pip
"$APP_DIR/venv/bin/pip" install -r "$APP_DIR/requirements.txt"
chown -R pvpbot:pvpbot "$APP_DIR"

if [[ ! -f "$APP_DIR/.env" ]]; then
  cat > "$APP_DIR/.env" <<'ENV'
DISCORD_TOKEN=PUT_YOUR_DISCORD_BOT_TOKEN_HERE
# Optional: Discord server ID for instant slash-command sync
GUILD_ID=
# Comma-separated Discord user IDs allowed to administer all bot VPS instances
ADMIN_IDS=
MAX_VPS_PER_USER=2
DEFAULT_CPU=1
DEFAULT_RAM=1GiB
DEFAULT_DISK=8GiB
ENV
  chown pvpbot:pvpbot "$APP_DIR/.env"
  chmod 600 "$APP_DIR/.env"
fi

cat > "/etc/systemd/system/${SERVICE}.service" <<EOF
[Unit]
Description=PVP VPS Deploy Bot
After=network-online.target snap.lxd.daemon.service
Wants=network-online.target

[Service]
Type=simple
User=pvpbot
Group=pvpbot
SupplementaryGroups=lxd
WorkingDirectory=${APP_DIR}
EnvironmentFile=${APP_DIR}/.env
ExecStart=${APP_DIR}/venv/bin/python ${APP_DIR}/bot.py
Restart=always
RestartSec=5
NoNewPrivileges=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
# Initialize LXD with safe defaults only if not initialized yet.
if ! lxc info >/dev/null 2>&1; then
  lxd init --minimal
fi
systemctl enable "$SERVICE"
echo
echo "Installation files ready in $APP_DIR"
echo "1) Edit: nano $APP_DIR/.env"
echo "2) Set DISCORD_TOKEN and ADMIN_IDS (your Discord numeric user ID)."
echo "3) Start: systemctl start $SERVICE"
echo "4) Logs: journalctl -u $SERVICE -f"
echo
echo "IMPORTANT: The bot's lxd-group access is highly privileged. Keep the bot token private."
echo "LXD uses the LXC engine; this bot manages containers through the LXD `lxc` client."
echo "Native standalone LXC (without the LXD daemon) is not implemented by this build."
