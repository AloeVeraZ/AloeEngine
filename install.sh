#!/bin/bash
# Installs the latest Aloe Engine into /Applications and opens it:
#   curl -fsSL https://raw.githubusercontent.com/AloeVeraZ/AloeEngine/main/install.sh | bash
# Downloaded this way (not through a browser), macOS doesn't stop it with "can't verify".
set -euo pipefail
repo="AloeVeraZ/AloeEngine"
url=$(curl -fsSL "https://api.github.com/repos/$repo/releases/latest" | grep -o '"browser_download_url": *"[^"]*\.dmg"' | head -1 | sed 's/.*"\(https[^"]*\)"/\1/')
[[ -n "$url" ]] || { echo "Couldn't find the latest release of Aloe Engine."; exit 1; }
work=$(mktemp -d)
trap 'hdiutil detach -quiet "$work/mnt" 2>/dev/null || true; rm -rf "$work"' EXIT
echo "Downloading $(basename "$url")..."
curl -fL --progress-bar -o "$work/AloeEngine.dmg" "$url"
mkdir "$work/mnt"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/mnt" "$work/AloeEngine.dmg"
# An older copy's wallpaper is stopped before it is replaced.
pkill -f "Aloe Engine Wallpaper.app/Contents/MacOS/" 2>/dev/null || true
pgrep -x AloeEngine >/dev/null && osascript -e 'tell application id "io.github.aloeveraz.engine" to quit' 2>/dev/null || true
rm -rf "/Applications/Aloe Engine.app"
ditto "$work/mnt/Aloe Engine.app" "/Applications/Aloe Engine.app"
echo "Installed Aloe Engine in /Applications. Opening it..."
open "/Applications/Aloe Engine.app"
