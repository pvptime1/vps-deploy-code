```bash
#!/bin/bash
set -Eeuo pipefail

APP="/opt/pvp-vps-deploy-bot"
SERVICE="pvp-vps-deploy-bot"

CYAN='\033[1;36m'
GREEN='\033[1;32m'
RED='\033[1;31m'
YELLOW='\033[1;33m'
PURPLE='\033[1;35m'
NC='\033[0m'

clear

# =================================
# PVP ANIMATED LOGO
# =================================

echo -e "${CYAN}"
cat <<'EOF'
 ____  _   __     __
|  _ \| |  \ \   / /
| |_) | |   \ \ / /
|  __/| |___ \ V /
|_|   |_____| \_/

==================================
       PVP VPS DEPLOY BOT
==================================
          ALL IN ONE
==================================
EOF
echo -e "${NC}"

# =================================
# ANIMATION FUNCTION
# =================================

run_step() {
    local msg="$1"
    shift

    local log
    log=$(mktemp)

    "$@" >"$log" 2>&1 &
    local pid=$!
    local frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧')
    local i=0

    while kill -0 "$pid" 2>/dev/null; do
        printf "\r${CYAN}%s ${YELLOW}%s${NC}" \
        "${frames[$((i % 8))]}" "$msg"
        i=$((i + 1))
        sleep 0.12
    done

    if wait "$pid"; then
        printf "\r${GREEN}✔ %s completed${NC}\n" "$msg"
        rm -f "$log"
    else
        local status=$?
        printf "\r${RED}✘ %s failed${NC}\n" "$msg"
        cat "$log"
        rm -f "$log"
        exit "$status"
    fi
}

# =================================
# ROOT CHECK
# =================================

if [[ "$EUID" -ne 0 ]]; then
    echo -e "${RED}Please run as root!${NC}"
    exit 1
fi

export DEBIAN_FRONTEND=noninteractive

# =================================
# SYSTEM INSTALLATION
# =================================

run_step "Updating system" apt-get update -y

run_step "Installing dependencies" \
apt-get install -y curl ca-certificates snapd python3 python3-venv python3-pip

run_step "Creating application directory" mkdir -p "$APP"

# =================================
# LXD INSTALLATION
# =================================

if ! command -v lxd >/dev/null 2>&1; then
    run_step "Installing LXD" snap install lxd
fi

export PATH="/snap/bin:$PATH"

if ! lxc info >/dev/null 2>&1; then
    run_step "Initializing LXD" lxd init --minimal
fi

# =================================
# CREATE BOT USER
# =================================

if ! id pvpbot >/dev/null 2>&1; then
    useradd --system --create-home \
    --home-dir /var/lib/pvpbot \
    --shell /usr/sbin/nologin pvpbot
fi

usermod -aG lxd pvpbot

# =================================
# PYTHON REQUIREMENTS
# =================================

cat > "$APP/requirements.txt" <<'EOF'
discord.py>=2.4,<3.0
python-dotenv>=1.0,<2.0
EOF

run_step "Creating Python environment" \
python3 -m venv "$APP/venv"

run_step "Installing Python packages" \
"$APP/venv/bin/pip" install --quiet -r "$APP/requirements.txt"

# =================================
# CREATE DISCORD BOT AUTOMATICALLY
# =================================

cat > "$APP/bot.py" <<'PY'
import os
import json
import uuid
import asyncio
import subprocess
import re

import discord
from discord import app_commands
from discord.ext import commands
from dotenv import load_dotenv

load_dotenv()

TOKEN = os.getenv("DISCORD_TOKEN", "").strip()
GUILD_ID = int(os.getenv("GUILD_ID", "0") or 0)

ADMINS = {
    int(x) for x in os.getenv("ADMIN_IDS", "").split(",")
    if x.strip().isdigit()
}

MAX_VPS = int(os.getenv("MAX_VPS_PER_USER", "2"))
CPU = os.getenv("DEFAULT_CPU", "1")
RAM = os.getenv("DEFAULT_RAM", "1GiB")
DISK = os.getenv("DEFAULT_DISK", "8GiB")

OS_IMAGES = {
    "Ubuntu 24.04": "ubuntu:24.04",
    "Ubuntu 22.04": "ubuntu:22.04",
    "Debian 13": "debian:13",
    "Debian 12": "debian:12",
    "Alpine Linux": "images:alpine/3.21",
    "Arch Linux": "images:archlinux/current",
    "Fedora": "images:fedora/41",
    "Rocky Linux": "images:rockylinux/9",
    "AlmaLinux": "images:almalinux/9",
    "openSUSE": "images:opensuse/15.6",
}

def lxc(*args):
    result = subprocess.run(
        ["/snap/bin/lxc", *args],
        capture_output=True,
        text=True,
        timeout=900
    )

    if result.returncode != 0:
        raise RuntimeError(result.stderr[:1200] or result.stdout[:1200])

    return result.stdout.strip()

def admin(user):
    return user.id in ADMINS

def owner_name(user_id):
    return f"pvp-{user_id}-"

def get_ip(name):
    try:
        data = json.loads(lxc("list", name, "--format", "json"))
        for nic in data[0]["state"]["network"].values():
            for addr in nic.get("addresses", []):
                if addr.get("family") == "inet":
                    ip = addr.get("address", "")
                    if ip and not ip.startswith("127."):
                        return ip
    except Exception:
        pass

    return "Pending"

class PVPBot(commands.Bot):

    async def setup_hook(self):
        if GUILD_ID:
            guild = discord.Object(id=GUILD_ID)
            self.tree.copy_global_to(guild=guild)
            await self.tree.sync(guild=guild)
        else:
            await self.tree.sync()

bot = PVPBot(
    command_prefix="!",
    intents=discord.Intents.none()
)

@bot.event
async def on_ready():
    print(f"PVP VPS DEPLOY BOT ONLINE: {bot.user}")

@bot.tree.command(
    name="deploy",
    description="Deploy a Linux VPS container"
)
@app_commands.describe(os_name="Choose your operating system")
@app_commands.choices(
    os_name=[
        app_commands.Choice(name=name, value=name)
        for name in OS_IMAGES
    ]
)
async def deploy(interaction: discord.Interaction, os_name: app_commands.Choice[str]):

    await interaction.response.defer(ephemeral=True)

    try:
        instances = json.loads(
            await asyncio.to_thread(lxc, "list", "--format", "json") or "[]"
        )

        owned = [
            x for x in instances
            if x["name"].startswith(owner_name(interaction.user.id))
        ]

        if len(owned) >= MAX_VPS and not admin(interaction.user):
            return await interaction.followup.send(
                "VPS limit reached!",
                ephemeral=True
            )

        name = f"pvp-{interaction.user.id}-{uuid.uuid4().hex[:8]}"

        await interaction.followup.send(
            f"⏳ Deploying {os_name.name}...\n`{name}`",
            ephemeral=True
        )

        await asyncio.to_thread(
            lxc,
            "launch",
            OS_IMAGES[os_name.value],
            name,
            "--config", f"limits.cpu={CPU}",
            "--config", f"limits.memory={RAM}",
            "--device", f"root,size={DISK}"
        )

        ip = await asyncio.to_thread(get_ip, name)

        await interaction.followup.send(
            f"✅ **PVP VPS DEPLOYED!**\n"
            f"OS: {os_name.name}\n"
            f"Name: `{name}`\n"
            f"IP: `{ip}`\n"
            f"CPU: {CPU}\nRAM: {RAM}\nDisk: {DISK}",
            ephemeral=True
        )

    except Exception as e:
        await interaction.followup.send(
            f"❌ Deployment error: `{str(e)[:1000]}`",
            ephemeral=True
        )

@bot.tree.command(name="vps", description="Manage your VPS")
@app_commands.describe(
    action="Choose an action",
    name="Container name"
)
@app_commands.choices(action=[
    app_commands.Choice(name="List", value="list"),
    app_commands.Choice(name="Info", value="info"),
    app_commands.Choice(name="Start", value="start"),
    app_commands.Choice(name="Stop", value="stop"),
    app_commands.Choice(name="Restart", value="restart"),
    app_commands.Choice(name="Delete", value="delete"),
])
async def vps(
    interaction: discord.Interaction,
    action: app_commands.Choice[str],
    name: str = ""
):

    await interaction.response.defer(ephemeral=True)

    try:
        if action.value == "list":

            instances = json.loads(
                await asyncio.to_thread(lxc, "list", "--format", "json") or "[]"
            )

            if admin(interaction.user):
                owned = [
                    x for x in instances
                    if x["name"].startswith("pvp-")
                ]
            else:
                owned = [
                    x for x in instances
                    if x["name"].startswith(owner_name(interaction.user.id))
                ]

            if not owned:
                return await interaction.followup.send(
                    "No VPS found.",
                    ephemeral=True
                )

            lines = [
                f"`{x['name']}` | {x['status']}"
                for x in owned
            ]

            return await interaction.followup.send(
                "\n".join(lines)[:1900],
                ephemeral=True
            )

        if not re.fullmatch(r"pvp-\d+-[a-f0-9]{8}", name):
            return await interaction.followup.send(
                "Invalid VPS name. Use /vps action:list first.",
                ephemeral=True
            )

        if not admin(interaction.user):
            if not name.startswith(owner_name(interaction.user.id)):
                return await interaction.followup.send(
                    "⛔ This VPS does not belong to you.",
                    ephemeral=True
                )

        if action.value == "delete":
            await asyncio.to_thread(lxc, "delete", name, "--force")
            result = "VPS deleted."

        elif action.value == "info":
            result = await asyncio.to_thread(lxc, "info", name)

        else:
            result = await asyncio.to_thread(
                lxc, action.value, name
            )

        await interaction.followup.send(
            f"✅ {action.value} completed.\n{result[:1200]}",
            ephemeral=True
        )

    except Exception as e:
        await interaction.followup.send(
            f"❌ Error: `{str(e)[:1000]}`",
            ephemeral=True
        )

@bot.tree.command(name="admin", description="Admin information")
async def admin_command(interaction: discord.Interaction):

    if not admin(interaction.user):
        return await interaction.response.send_message(
            "Admin only!",
            ephemeral=True
        )

    await interaction.response.send_message(
        f"👑 PVP Admin Panel\nVPS limit: {MAX_VPS}",
        ephemeral=True
    )

if not TOKEN:
    raise SystemExit("DISCORD_TOKEN missing in .env")

bot.run(TOKEN)
PY

# =================================
# ENV CONFIGURATION
# =================================

if [[ ! -f "$APP/.env" ]]; then
cat > "$APP/.env" <<'EOF'
DISCORD_TOKEN=YOUR_DISCORD_BOT_TOKEN
GUILD_ID=
ADMIN_IDS=
MAX_VPS_PER_USER=2
DEFAULT_CPU=1
DEFAULT_RAM=1GiB
DEFAULT_DISK=8GiB
EOF
fi

chmod 600 "$APP/.env"
chown -R pvpbot:pvpbot "$APP"

# =================================
# SYSTEMD SERVICE
# =================================

cat > "/etc/systemd/system/$SERVICE.service" <<EOF
[Unit]
Description=PVP VPS Deploy Bot
After=network-online.target snap.lxd.daemon.service
Wants=network-online.target

[Service]
Type=simple
User=pvpbot
Group=pvpbot
SupplementaryGroups=lxd
WorkingDirectory=$APP
EnvironmentFile=$APP/.env
Environment=PATH=/snap/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=$APP/venv/bin/python $APP/bot.py
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable "$SERVICE"

# =================================
# FINISH
# =================================

echo
echo -e "${GREEN}"
echo "======================================"
echo "      PVP INSTALLATION COMPLETE"
echo "======================================"
echo -e "${NC}"

echo -e "${YELLOW}"
echo "CONFIGURE DISCORD:"
echo "nano $APP/.env"
echo
echo "START BOT:"
echo "systemctl start $SERVICE"
echo
echo "CHECK LOGS:"
echo "journalctl -u $SERVICE -f"
echo -e "${NC}"

echo -e "${CYAN}MADE WITH LOVE BY PVP ❤️${NC}"
```
