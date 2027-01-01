```bash
#!/bin/bash
set -Eeuo pipefail

APP="/opt/pvp-vps-deploy-bot"

CYAN='\033[1;36m'
GREEN='\033[1;32m'
RED='\033[1;31m'
YELLOW='\033[1;33m'
PURPLE='\033[1;35m'
NC='\033[0m'

clear

logo() {
echo -e "${CYAN}"
echo " ____  _   __     __"
echo "|  _ \\| |  \\ \\   / /"
echo "| |_) | |   \\ \\ / / "
echo "|  __/| |___ \\ V /  "
echo "|_|   |_____| \\_/   "
echo
echo "      VPS DEPLOY BOT"
echo "       VERSION 1.0"
echo -e "${NC}"
}

loading() {
    local msg="$1"
    local duration="${2:-3}"
    local frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    local end=$((SECONDS + duration))

    while (( SECONDS < end )); do
        for frame in "${frames[@]}"; do
            printf "\r${CYAN}%s ${YELLOW}%s${NC}" "$frame" "$msg"
            sleep 0.1
        done
    done

    printf "\r${GREEN}✔ %s completed${NC}\n" "$msg"
}

step() {
    echo
    echo -e "${PURPLE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${YELLOW}➤ $1${NC}"
}

if [[ $EUID -ne 0 ]]; then
    echo -e "${RED}Run this installer as root!${NC}"
    exit 1
fi

logo

echo -e "${GREEN}Welcome to PVP VPS Deploy Bot Installer${NC}"
sleep 1

step "Updating system packages"
apt-get update -y >/dev/null

step "Installing dependencies"
apt-get install -y python3 python3-venv python3-pip snapd curl >/dev/null

step "Installing LXD"
if ! command -v lxd >/dev/null 2>&1; then
    snap install lxd
fi

step "Checking project files"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

for file in bot.py requirements.txt; do
    if [[ ! -f "$SCRIPT_DIR/$file" ]]; then
        echo -e "${RED}Missing file: $file${NC}"
        exit 1
    fi
done

mkdir -p "$APP"
cp "$SCRIPT_DIR/bot.py" "$APP/"
cp "$SCRIPT_DIR/requirements.txt" "$APP/"

step "Creating Python environment"
python3 -m venv "$APP/venv"

step "Installing Python packages"
"$APP/venv/bin/pip" install --quiet --upgrade pip
"$APP/venv/bin/pip" install --quiet -r "$APP/requirements.txt"

step "Creating bot configuration"
if [[ ! -f "$APP/.env" ]]; then
cat > "$APP/.env" <<'ENV'
DISCORD_TOKEN=YOUR_DISCORD_BOT_TOKEN
GUILD_ID=
ADMIN_IDS=
MAX_VPS_PER_USER=2
DEFAULT_CPU=1
DEFAULT_RAM=1GiB
DEFAULT_DISK=8GiB
ENV
fi

chmod 600 "$APP/.env"

step "Installation complete"

echo
echo -e "${GREEN}"
echo "╔════════════════════════════════════╗"
echo "║     PVP VPS DEPLOY BOT READY!      ║"
echo "╚════════════════════════════════════╝"
echo -e "${NC}"

echo -e "${YELLOW}Configure Discord Bot:${NC}"
echo "nano $APP/.env"

echo
echo -e "${YELLOW}Start bot:${NC}"
echo "cd $APP && ./venv/bin/python bot.py"

echo
echo -e "${CYAN}Made with ❤️ PVP${NC}"
```
