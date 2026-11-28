#!/usr/bin/env bash
# Installer for bernoussama.offscreen-desktop (Omarchy shell plugin + bundled AI agent skill)
set -euo pipefail

PLUGIN_ID="bernoussama.offscreen-desktop"
REPO_URL="https://github.com/bernoussama/bernoussama.offscreen-desktop.git"
PLUGIN_DIR="$HOME/.config/omarchy/plugins/$PLUGIN_ID"
LINKS_SCRIPT="$PLUGIN_DIR/skills/omarchy-offscreen-desktop/scripts/install-links.sh"

declare -A CMD_PKG=(
  [labwc]=labwc
  [wayvnc]=wayvnc
  [wlr-randr]=wlr-randr
  [remote-viewer]=virt-viewer
  [grim]=grim
  [wl-copy]=wl-clipboard
  [jq]=jq
  [node]=nodejs
)

PKGS=()
add_pkg() {
  local pkg="$1" p
  for p in "${PKGS[@]+"${PKGS[@]}"}"; do
    [[ "$p" == "$pkg" ]] && return 0
  done
  PKGS+=("$pkg")
}

for cmd in labwc wayvnc wlr-randr remote-viewer grim wl-copy jq node; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    add_pkg "${CMD_PKG[$cmd]}"
  fi
done

if (( ${#PKGS[@]} > 0 )); then
  echo "Installing missing system packages: ${PKGS[*]}"
  sudo pacman -S --needed "${PKGS[@]}"
fi

if [[ -d "$PLUGIN_DIR/.git" ]]; then
  echo "Plugin already installed at $PLUGIN_DIR; checking for updates..."
  omarchy plugin update "$PLUGIN_ID"
else
  echo "Installing $PLUGIN_ID via omarchy plugin add..."
  omarchy plugin add "$REPO_URL" --enable
fi

if [[ -f "$LINKS_SCRIPT" ]]; then
  chmod +x "$LINKS_SCRIPT"
  "$LINKS_SCRIPT"
fi

echo "Done! Click the Offscreen Desktop icon in your Omarchy bar (right-click for PiP, middle-click for interactive viewer)."
