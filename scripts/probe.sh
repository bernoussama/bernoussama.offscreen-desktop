#!/usr/bin/env bash
# Discover active isolated headless offscreen-desktop sessions for the current user.
# Outputs compact JSON: {"sessions":[...]} with zero subshell overhead when idle.
set -euo pipefail

shopt -s nullglob
USER_NAME="${USER:-$(id -un)}"
PREFIX="/tmp/omarchy-desktop-${USER_NAME}-"
DIRS=("${PREFIX}"*)

if (( ${#DIRS[@]} == 0 )); then
  printf '{"sessions":[]}\n'
  exit 0
fi

trim_env_val() {
  local v="$1"
  # Strip leading/trailing whitespace
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  # Unwrap single or double quotes written by printf %q or shell assignments
  if [[ ${#v} -ge 2 ]]; then
    if [[ ( ${v:0:1} == "'" && ${v: -1} == "'" ) || ( ${v:0:1} == '"' && ${v: -1} == '"' ) ]]; then
      v="${v:1:${#v}-2}"
    fi
  fi
  printf '%s' "$v"
}

parse_env_sh() {
  local env_file="$1"
  local line key val
  WD=""
  XD=""
  VNC=""
  [[ -f "$env_file" && ! -L "$env_file" && -O "$env_file" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line#export }"
    [[ "$line" == *=* ]] || continue
    key="${line%%=*}"
    val=$(trim_env_val "${line#*=}")
    case "$key" in
      WAYLAND_DISPLAY)
        [[ "$val" =~ ^[A-Za-z0-9._-]+$ ]] && WD="$val"
        ;;
      DISPLAY)
        [[ "$val" =~ ^:[0-9]+$ ]] && XD="$val"
        ;;
      OFFSCREEN_VNC_ADDR)
        if [[ "$val" =~ ^(unix:/tmp/omarchy-desktop-[A-Za-z0-9._-]+/vnc\.sock|127\.0\.0\.1:[0-9]+)$ ]]; then
          VNC="$val"
        fi
        ;;
    esac
  done <"$env_file"
}

OBJECTS=()
for d in "${DIRS[@]}"; do
  [[ -d "$d" && ! -L "$d" && -O "$d" ]] || continue
  name="${d#"$PREFIX"}"
  [[ "$name" =~ ^[A-Za-z0-9._-]{1,64}$ ]] || continue

  [[ -f "$d/labwc.pid" && ! -L "$d/labwc.pid" ]] || continue
  lpid=$(<"$d/labwc.pid")
  [[ "$lpid" =~ ^[0-9]+$ ]] || continue
  kill -0 "$lpid" 2>/dev/null || continue

  WD="" XD="" VNC=""
  parse_env_sh "$d/env.sh" || continue
  [[ -n "$WD" ]] || continue

  vnc_alive=false
  if [[ -f "$d/wayvnc.pid" && ! -L "$d/wayvnc.pid" ]]; then
    wpid=$(<"$d/wayvnc.pid")
    if [[ "$wpid" =~ ^[0-9]+$ ]] && kill -0 "$wpid" 2>/dev/null; then
      if [[ "$VNC" == unix:* ]]; then
        [[ -S "${VNC#unix:}" ]] && vnc_alive=true
      elif [[ -n "$VNC" ]]; then
        vnc_alive=true
      fi
    fi
  fi

  width=1280
  height=800
  if randr_json=$(timeout 0.8 env -u HYPRLAND_INSTANCE_SIGNATURE -u SWAYSOCK -u I3SOCK -u DISPLAY \
      WAYLAND_DISPLAY="$WD" wlr-randr --json 2>/dev/null); then
    wh=$(jq -r '[.[] | select(.enabled == true) | (.modes[] | select(.current == true) // .modes[0])] | .[0] | "\(.width // 1280) \(.height // 800)"' <<<"$randr_json" 2>/dev/null || true)
    if [[ "$wh" =~ ^([0-9]+)\ ([0-9]+)$ ]]; then
      width="${BASH_REMATCH[1]}"
      height="${BASH_REMATCH[2]}"
    fi
  fi

  app_names=()
  app_count=0
  if [[ -f "$d/children.pids" && ! -L "$d/children.pids" ]]; then
    while IFS= read -r cpid || [[ -n "$cpid" ]]; do
      [[ "$cpid" =~ ^[0-9]+$ ]] || continue
      if kill -0 "$cpid" 2>/dev/null; then
        app_count=$((app_count + 1))
        if (( ${#app_names[@]} < 3 )) && [[ -r "/proc/$cpid/comm" ]]; then
          comm=$(tr -d '\0\r\n<>&' <"/proc/$cpid/comm" 2>/dev/null | head -c 32 || true)
          [[ -n "$comm" ]] && app_names+=("$comm")
        fi
      fi
    done <"$d/children.pids"
  fi

  if (( ${#app_names[@]} > 0 )); then
    apps_json=$(printf '%s\n' "${app_names[@]}" | jq -R . | jq -s .)
  else
    apps_json='[]'
  fi

  obj=$(jq -nc \
    --arg name "$name" \
    --arg wayland "$WD" \
    --arg display "$XD" \
    --arg vnc "$VNC" \
    --argjson vncAlive "$vnc_alive" \
    --argjson width "$width" \
    --argjson height "$height" \
    --argjson appCount "$app_count" \
    --argjson apps "$apps_json" \
    '{name: $name, wayland: $wayland, display: $display, vnc: $vnc, vncAlive: $vncAlive, width: $width, height: $height, appCount: $appCount, apps: $apps}')
  OBJECTS+=("$obj")
done

if (( ${#OBJECTS[@]} == 0 )); then
  printf '{"sessions":[]}\n'
else
  printf '%s\n' "${OBJECTS[@]}" | jq -s -c '{sessions: (sort_by(.name))}'
fi
