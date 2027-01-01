import asyncio
import json
import os
import re
import secrets
import string
import subprocess
import uuid

import discord
from discord import app_commands
from discord.ext import commands
from dotenv import load_dotenv

load_dotenv()
TOKEN = os.getenv("DISCORD_TOKEN", "").strip()
GUILD_ID = int(os.getenv("GUILD_ID", "0") or 0)
ADMIN_IDS = {int(x.strip()) for x in os.getenv("ADMIN_IDS", "").split(",") if x.strip().isdigit()}
MAX_VPS_PER_USER = int(os.getenv("MAX_VPS_PER_USER", "2"))
DEFAULT_CPU = int(os.getenv("DEFAULT_CPU", "1"))
DEFAULT_RAM = os.getenv("DEFAULT_RAM", "1GiB")
DEFAULT_DISK = os.getenv("DEFAULT_DISK", "8GiB")

# Images are provided by the official Ubuntu remote and the community images remote.
# Availability/aliases can change; verify with `lxc image list <remote>:` if needed.
OS_IMAGES = {
    "Ubuntu 24.04": "ubuntu:24.04",
    "Ubuntu 22.04": "ubuntu:22.04",
    "Debian 13": "debian:13",
    "Debian 12": "debian:12",
    "Alpine Linux": "images:alpine/3.21",
    "Arch Linux": "images:archlinux/current",
    "Fedora": "images:fedora/41",
    "Rocky Linux": "images:rockylinux/9",
    "AlmaLinux": "images: almalinux/9".replace(" ", ""),
    " openSUSE": "images:opensuse/15.6",
}

def run_lxc(*args, timeout=900):
    proc = subprocess.run(
        ["lxc", *args],
        text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        timeout=timeout, check=False
    )
    if proc.returncode != 0:
        raise RuntimeError((proc.stderr or proc.stdout or "lxc command failed").strip()[:1500])
    return proc.stdout.strip()

def safe_name(user_id: int) -> str:
    return f"pvp-{user_id}-{uuid.uuid4().hex[:8]}"

def get_ip(name: str) -> str:
    try:
        data = json.loads(run_lxc("list", name, "--format", "json", timeout=30))
        for nic in data[0].get("state", {}).get("network", {}).values():
            for addr in nic.get("addresses", []):
                if addr.get("family") == "inet" and not addr.get("address", "").startswith("127."):
                    return addr["address"]
    except Exception:
        pass
    return "Pending / not assigned"

def is_admin(interaction: discord.Interaction) -> bool:
    return interaction.user.id in ADMIN_IDS

async def respond(interaction, content, ephemeral=True):
    if interaction.response.is_done():
        await interaction.followup.send(content, ephemeral=ephemeral)
    else:
        await interaction.response.send_message(content, ephemeral=ephemeral)

class DeployBot(commands.Bot):
    async def setup_hook(self):
        if GUILD_ID:
            guild = discord.Object(id=GUILD_ID)
            self.tree.copy_global_to(guild=guild)
            await self.tree.sync(guild=guild)
        else:
            await self.tree.sync()

intents = discord.Intents.none()
bot = DeployBot(command_prefix="!", intents=intents)

@bot.event
async def on_ready():
    print(f"⚡ PVP VPS Deploy Bot online as {bot.user}")

@bot.tree.command(name="deploy", description="Deploy your own Linux container")
@app_commands.describe(os_name="Choose a Linux operating system")
@app_commands.choices(os_name=[app_commands.Choice(name=k.strip(), value=k) for k in OS_IMAGES])
async def deploy(interaction: discord.Interaction, os_name: app_commands.Choice[str]):
    await interaction.response.defer(ephemeral=True, thinking=True)
    try:
        owned = run_lxc("list", "--format", "json", timeout=30)
        instances = json.loads(owned or "[]")
        user_instances = [x for x in instances if x.get("name", "").startswith(f"pvp-{interaction.user.id}-")]
        if len(user_instances) >= MAX_VPS_PER_USER and not is_admin(interaction):
            return await interaction.followup.send(
                f"Limit reached: {MAX_VPS_PER_USER} containers per user.", ephemeral=True
            )

        name = safe_name(interaction.user.id)
        image = OS_IMAGES[os_name.value]
        # LXD is managed through the `lxc` client. Containers run unprivileged by default.
        await interaction.followup.send(f"⏳ Creating **{os_name.name}**…\n`{name}`", ephemeral=True)
        await asyncio.to_thread(
            run_lxc, "launch", image, name,
            "--config", f"limits.cpu={DEFAULT_CPU}",
            "--config", f"limits.memory={DEFAULT_RAM}",
            "--device", f"root,size={DEFAULT_DISK}",
            timeout=1200
        )
        ip = await asyncio.to_thread(get_ip, name)
        await interaction.followup.send(
            f"✅ **PVP VPS deployed!**\n"
            f"OS: **{os_name.name}**\nName: `{name}`\n"
            f"IP: `{ip}`\nCPU: `{DEFAULT_CPU}` vCPU · RAM: `{DEFAULT_RAM}` · Disk: `{DEFAULT_DISK}`\n"
            f"Manage it with `/vps` commands.",
            ephemeral=True
        )
    except Exception as exc:
        await interaction.followup.send(f"❌ Deployment failed: `{str(exc)[:1200]}`", ephemeral=True)

@bot.tree.command(name="vps", description="Manage your PVP VPS container")
@app_commands.describe(action="Action", name="Container name (use /vps list first)")
@app_commands.choices(action=[
    app_commands.Choice(name="list", value="list"),
    app_commands.Choice(name="info", value="info"),
    app_commands.Choice(name="start", value="start"),
    app_commands.Choice(name="stop", value="stop"),
    app_commands.Choice(name="restart", value="restart"),
    app_commands.Choice(name="delete", value="delete"),
])
async def vps(interaction: discord.Interaction, action: app_commands.Choice[str], name: str = ""):
    await interaction.response.defer(ephemeral=True, thinking=True)
    try:
        if action.value == "list":
            rows = json.loads(await asyncio.to_thread(run_lxc, "list", "--format", "json", timeout=30) or "[]")
            owned = [x for x in rows if x.get("name", "").startswith(f"pvp-{interaction.user.id}-")]
            if is_admin(interaction):
                owned = [x for x in rows if x.get("name", "").startswith("pvp-")]
            if not owned:
                return await interaction.followup.send("No PVP VPS containers found.", ephemeral=True)
            lines = [f"`{x['name']}` — {x.get('status','?')} — {get_ip(x['name'])}" for x in owned]
            return await interaction.followup.send("\n".join(lines)[:1900], ephemeral=True)

        if not re.fullmatch(r"pvp-\d+-[a-f0-9]{8}", name):
            return await interaction.followup.send("Invalid container name. Copy the exact name from `/vps list`.", ephemeral=True)

        # Non-admin users can only operate on containers carrying their Discord user ID.
        if not is_admin(interaction) and not name.startswith(f"pvp-{interaction.user.id}-"):
            return await interaction.followup.send("⛔ You do not own this VPS.", ephemeral=True)

        if action.value == "info":
            out = await asyncio.to_thread(run_lxc, "info", name, timeout=30)
        elif action.value == "delete":
            out = await asyncio.to_thread(run_lxc, "delete", name, "--force", timeout=120)
            out = "Container deleted."
        else:
            out = await asyncio.to_thread(run_lxc, action.value, name, timeout=120)
        await interaction.followup.send(f"✅ `{action.value}` completed for `{name}`.\n{out[:1200]}", ephemeral=True)
    except Exception as exc:
        await interaction.followup.send(f"❌ Action failed: `{str(exc)[:1200]}`", ephemeral=True)

@bot.tree.command(name="admin", description="Show bot admin status")
async def admin(interaction: discord.Interaction):
    if not is_admin(interaction):
        return await respond(interaction, "⛔ Admin only.")
    await respond(interaction, f"✅ Admin access active. Per-user limit: {MAX_VPS_PER_USER} containers.")

if __name__ == "__main__":
    if not TOKEN:
        raise SystemExit("DISCORD_TOKEN is missing. Set it in the .env file.")
    bot.run(TOKEN)
