#!/usr/bin/env bash
# Execute validated actions on an isolated offscreen desktop session.
# Actions: start [name] [size], stop <name>, screenshot <name>, copy-clip <name>
set -euo pipefail

PLUGIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

resolve_desktop_sh() {
  local cand
  for cand in \
    "$PLUGIN_DIR/skills/omarchy-offscreen-desktop/scripts/desktop.sh" \
    "$HOME/.agents/skills/omarchy-offscreen-desktop/scripts/desktop.sh" \
    "$HOME/.config/agents/skills/omarchy-offscreen-desktop/scripts/desktop.sh" \
    "$HOME/.gemini/config/skills/omarchy-offscreen-desktop/scripts/desktop.sh" \
    "$HOME/.claude/skills/omarchy-offscreen-desktop/scripts/desktop.sh"; do
    if [[ -x "$cand" ]]; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

check_start_deps() {
  local missing=()
  local cmd
  for cmd in labwc wayvnc wlr-randr grim wl-copy wl-paste; do
    command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
  done
  if (( ${#missing[@]} > 0 )); then
    local msg="Missing tools: ${missing[*]}. Install with: sudo pacman -S --needed labwc wayvnc wlr-randr grim wl-clipboard virt-viewer"
    echo "$msg" >&2
    notify "Offscreen Desktop" "$msg"
    exit 1
  fi
}

notify() {
  local title="$1" body="$2"
  command -v omarchy-notification-send >/dev/null 2>&1 && omarchy-notification-send "$title" "$body" >/dev/null 2>&1 || true
}

DESKTOP_SH=$(resolve_desktop_sh || true)
[[ -n "$DESKTOP_SH" ]] || {
  echo "Could not locate desktop.sh in local skill directories." >&2
  exit 1
}

ACTION="${1:-}"
[[ -n "$ACTION" ]] || { echo "Usage: action.sh <start|stop|screenshot|copy-clip> [args...]" >&2; exit 2; }
shift

validate_name() {
  local n="$1"
  [[ "$n" =~ ^[A-Za-z0-9._-]{1,64}$ ]] || { echo "Invalid session name: $n" >&2; exit 2; }
}

case "$ACTION" in
  start)
    check_start_deps
    name="${1:-default}"
    size="${2:-1280x800}"
    validate_name "$name"
    [[ "$size" =~ ^[0-9]{3,4}x[0-9]{3,4}$ ]] || { echo "Invalid size: $size" >&2; exit 2; }
    "$DESKTOP_SH" start --name "$name" --size "$size" --maximize
    ;;
  stop)
    name="${1:-}"
    validate_name "$name"
    "$DESKTOP_SH" stop --name "$name"
    ;;
  screenshot)
    name="${1:-}"
    validate_name "$name"
    shots_dir="$HOME/Pictures/Screenshots"
    mkdir -p "$shots_dir"
    out="$shots_dir/offscreen-${name}-$(date +%Y-%m-%d_%H-%M-%S).png"
    "$DESKTOP_SH" screenshot --name "$name" "$out"
    notify "Offscreen Desktop" "Saved $(basename "$out")"
    ;;
  copy-clip)
    name="${1:-}"
    validate_name "$name"
    clip_data=$("$DESKTOP_SH" clip-get --name "$name" 2>/dev/null || true)
    if [[ -z "$clip_data" ]]; then
      notify "Offscreen Desktop" "Clipboard is empty in ${name}"
      exit 0
    fi
    # Redirect stdout/stderr so wl-copy's forked Wayland selection owner does not hold pipes open.
    printf '%s' "$clip_data" | wl-copy >/dev/null 2>&1
    notify "Offscreen Desktop" "Copied clipboard from ${name}"
    ;;
  *)
    echo "Unknown action: $ACTION" >&2
    exit 2
    ;;
esac
