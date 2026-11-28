#!/usr/bin/env bash
# Isolated headless Wayland computer-use session manager powered by
# labwc (headless) + wayvnc (private RFB input) + wlr-randr + wtype + grim + wl-clipboard.
# Never touches the user's running Hyprland session, monitors, mouse, or keyboard.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NODE_BIN="${OFFSCREEN_NODE_BIN:-$(command -v /usr/bin/node || command -v node || true)}"

usage() {
	cat >&2 <<'EOF'
Usage: desktop.sh <command> [options]

Session lifecycle:
  start      [--name default] [--size 1280x800] [--maximize] [--vnc-port <port>]
  stop       [--name default]
  status     [--name default]
  run        [--size 1280x800] [--maximize] [--vnc-port <port>] -- <cmd> [args...]
  vnc-info   [--name default]

Apps & display:
  launch     [--name default] -- <cmd> [args...]
  exec       [--name default] -- <cmd> [args...]
  resize     [--name default] <WxH>
  screenshot [--name default] <out.png>

Isolated input & clipboard:
  move       [--name default] <x> <y>
  click      [--name default] <x> <y>
  dblclick   [--name default] <x> <y>
  rightclick [--name default] <x> <y>
  middleclick [--name default] <x> <y>
  drag       [--name default] <x1> <y1> <x2> <y2> [--steps 12]
  scroll     [--name default] <x> <y> <up|down|left|right> [--ticks 3]
  type       [--name default] <text>
  key        [--name default] <keyname>
  hotkey     [--name default] <mod1+mod2+key>
  clip-get   [--name default]
  clip-set   [--name default] <text>
EOF
	exit 2
}

(( $# >= 1 )) || usage
SUBCMD="$1"
shift

NAME="default"
SIZE="1280x800"
MAXIMIZE=0
VNC_PORT=""

require_node() {
	[[ -n "$NODE_BIN" && -x "$NODE_BIN" ]] || { echo "Node.js is required" >&2; exit 1; }
}

session_dir() {
	local safe
	safe=$(printf '%s' "$1" | tr -cd 'A-Za-z0-9._-')
	[[ -n "$safe" ]] || { echo "Invalid session name" >&2; exit 2; }
	echo "/tmp/omarchy-desktop-${USER}-${safe}"
}

load_session() {
	local sdir
	sdir=$(session_dir "$1")
	[[ -f "$sdir/env.sh" ]] || { echo "Session '$1' is not running ($sdir/env.sh missing)" >&2; exit 1; }
	# shellcheck source=/dev/null
	source "$sdir/env.sh"
	echo "$sdir"
}

is_alive() {
	local pidfile="$1"
	[[ -f "$pidfile" ]] || return 1
	local pid
	pid=$(<"$pidfile")
	[[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null
}

write_labwc_config() {
	local cfgdir="$1" maximize="$2"
	mkdir -p "$cfgdir"
	cat >"$cfgdir/environment" <<'EOF'
XDG_CURRENT_DESKTOP=labwc:wlroots
EOF

	local rules_block=""
	local theme_extra=""
	if (( maximize == 1 )); then
		theme_extra='    <cornerRadius>0</cornerRadius>
    <keepBorder>no</keepBorder>
    <maximizedDecoration>none</maximizedDecoration>
    <dropShadows>no</dropShadows>'
		rules_block='  <windowRules>
    <windowRule identifier="*" serverDecoration="no">
      <action name="Maximize" />
    </windowRule>
  </windowRules>'
	else
		theme_extra='    <cornerRadius>6</cornerRadius>
    <keepBorder>yes</keepBorder>
    <dropShadows>no</dropShadows>'
	fi

	cat >"$cfgdir/rc.xml" <<EOF
<?xml version="1.0"?>
<labwc_config>
  <core>
    <decoration>server</decoration>
    <gap>0</gap>
    <autoEnableOutputs>yes</autoEnableOutputs>
    <primarySelection>yes</primarySelection>
  </core>
  <placement>
    <policy>center</policy>
  </placement>
  <theme>
    <name>Clearlooks-3.4</name>
${theme_extra}
  </theme>
${rules_block}
</labwc_config>
EOF
}

write_startup_script() {
	local sdir="$1" size="$2" vnc_mode="$3"
	cat >"$sdir/startup.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
SDIR="$1"
SIZE="$2"
VNC_MODE="$3"
exec >"$SDIR/startup.log" 2>&1

wlr-randr --output HEADLESS-1 --custom-mode "${SIZE}"

if [[ "$VNC_MODE" == "unix" ]]; then
	rm -f "$SDIR/vnc.sock"
	wayvnc -u "$SDIR/vnc.sock" &
	echo "$!" >"$SDIR/wayvnc.pid"
	VNC_ADDR="unix:$SDIR/vnc.sock"
else
	VNC_PORT="${VNC_MODE#tcp:}"
	wayvnc 127.0.0.1 "$VNC_PORT" &
	echo "$!" >"$SDIR/wayvnc.pid"
	VNC_ADDR="127.0.0.1:$VNC_PORT"
fi

{
	printf 'export WAYLAND_DISPLAY=%q\n' "${WAYLAND_DISPLAY:-}"
	if [[ -n "${DISPLAY:-}" ]]; then
		printf 'export DISPLAY=%q\n' "${DISPLAY}"
	fi
	printf 'export OFFSCREEN_VNC_ADDR=%q\n' "${VNC_ADDR}"
} >"$SDIR/env.sh.tmp"
mv "$SDIR/env.sh.tmp" "$SDIR/env.sh"
EOF
	chmod +x "$sdir/startup.sh"
}

spawn_labwc() {
	local sdir="$1" size="$2" renderer="${3:-}"
	rm -f "$sdir/env.sh" "$sdir/env.sh.tmp" "$sdir/labwc.pid" "$sdir/wayvnc.pid"
	local -a env_cmd=(
		env -u HYPRLAND_INSTANCE_SIGNATURE -u SWAYSOCK -u I3SOCK -u WAYLAND_DISPLAY -u DISPLAY
		TMPDIR=/tmp
		WLR_BACKENDS=headless
		WLR_LIBINPUT_NO_DEVICES=1
		WLR_HEADLESS_OUTPUTS=1
	)
	if [[ -n "$renderer" ]]; then
		env_cmd+=("WLR_RENDERER=$renderer")
	fi
	"${env_cmd[@]}" labwc -C "$sdir/config" \
		-s "$sdir/startup.sh ${sdir@Q} ${size@Q} ${VNC_MODE@Q}" \
		>"$sdir/labwc.log" 2>&1 &
	local lpid=$!
	echo "$lpid" >"$sdir/labwc.pid"

	for _ in $(seq 1 50); do
		if [[ -f "$sdir/env.sh" ]]; then
			# shellcheck source=/dev/null
			source "$sdir/env.sh"
			if [[ "$VNC_MODE" == "unix" ]]; then
				[[ -S "$sdir/vnc.sock" ]] && return 0
			else
				require_node
				if "$NODE_BIN" -e "const n=require('net'),s=n.connect(${VNC_MODE#tcp:},'127.0.0.1');s.on('connect',()=>{s.end();process.exit(0)});s.on('error',()=>process.exit(1))" >/dev/null 2>&1; then
					return 0
				fi
			fi
		fi
		kill -0 "$lpid" 2>/dev/null || return 1
		sleep 0.1
	done
	return 1
}

cmd_start() {
	while (( $# )); do
		case "$1" in
			--name) NAME="$2"; shift 2 ;;
			--size) SIZE="$2"; shift 2 ;;
			--maximize) MAXIMIZE=1; shift ;;
			--vnc-port) VNC_PORT="$2"; shift 2 ;;
			-h|--help) usage ;;
			*) echo "Unknown start option: $1" >&2; usage ;;
		esac
	done
	[[ "$SIZE" =~ ^[0-9]+x[0-9]+(@[0-9]+(Hz)?)?$ ]] || { echo "Invalid --size: $SIZE" >&2; exit 2; }
	for cmd in labwc wayvnc wlr-randr grim wl-copy wl-paste; do
		command -v "$cmd" >/dev/null 2>&1 || {
			echo "Missing required tool: $cmd (install with: sudo pacman -S --needed labwc wayvnc wlr-randr grim wl-clipboard)" >&2
			exit 1
		}
	done

	local sdir
	sdir=$(session_dir "$NAME")
	if is_alive "$sdir/labwc.pid" && [[ -f "$sdir/env.sh" ]]; then
		echo "Session '$NAME' already running at $sdir"
		return 0
	fi

	rm -rf "$sdir"
	mkdir -p "$sdir"
	chmod 700 "$sdir"
	: >"$sdir/children.pids"

	if [[ -n "$VNC_PORT" ]]; then
		[[ "$VNC_PORT" =~ ^[0-9]+$ ]] || { echo "Invalid --vnc-port: $VNC_PORT" >&2; exit 2; }
		VNC_MODE="tcp:${VNC_PORT}"
	else
		VNC_MODE="unix"
	fi

	write_labwc_config "$sdir/config" "$MAXIMIZE"
	write_startup_script "$sdir" "$SIZE" "$VNC_MODE"

	if ! spawn_labwc "$sdir" "$SIZE"; then
		is_alive "$sdir/labwc.pid" && kill "$(<"$sdir/labwc.pid")" 2>/dev/null || true
		if ! spawn_labwc "$sdir" "$SIZE" "pixman"; then
			echo "Failed to start headless labwc session '$NAME'. Logs:" >&2
			cat "$sdir/labwc.log" "$sdir/startup.log" 2>/dev/null >&2 || true
			rm -rf "$sdir"
			exit 1
		fi
	fi

	# shellcheck source=/dev/null
	source "$sdir/env.sh"
	echo "READY name=$NAME wayland=${WAYLAND_DISPLAY} display=${DISPLAY:-none} vnc=${OFFSCREEN_VNC_ADDR} size=${SIZE}"
}

cmd_stop() {
	while (( $# )); do
		case "$1" in
			--name) NAME="$2"; shift 2 ;;
			*) echo "Unknown stop option: $1" >&2; usage ;;
		esac
	done
	local sdir
	sdir=$(session_dir "$NAME")
	[[ -d "$sdir" ]] || return 0

	if [[ -f "$sdir/children.pids" ]]; then
		while IFS= read -r cpid; do
			[[ -n "$cpid" ]] && { kill -- -"$cpid" 2>/dev/null || kill "$cpid" 2>/dev/null || true; }
		done <"$sdir/children.pids"
	fi
	for pf in "$sdir/wayvnc.pid" "$sdir/labwc.pid"; do
		if [[ -f "$pf" ]]; then
			local p
			p=$(<"$pf")
			if [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null; then
				kill "$p" 2>/dev/null || true
				for _ in $(seq 1 20); do
					kill -0 "$p" 2>/dev/null || break
					sleep 0.05
				done
				kill -9 "$p" 2>/dev/null || true
			fi
		fi
	done
	rm -rf "$sdir"
	echo "STOPPED name=$NAME"
}

cmd_status() {
	while (( $# )); do
		case "$1" in
			--name) NAME="$2"; shift 2 ;;
			*) echo "Unknown status option: $1" >&2; usage ;;
		esac
	done
	local sdir
	sdir=$(session_dir "$NAME")
	if is_alive "$sdir/labwc.pid" && [[ -f "$sdir/env.sh" ]]; then
		# shellcheck source=/dev/null
		source "$sdir/env.sh"
		echo "RUNNING name=$NAME wayland=${WAYLAND_DISPLAY} display=${DISPLAY:-none} vnc=${OFFSCREEN_VNC_ADDR}"
		WAYLAND_DISPLAY="$WAYLAND_DISPLAY" wlr-randr --json 2>/dev/null || true
	else
		echo "STOPPED name=$NAME"
		return 1
	fi
}

cmd_launch() {
	while (( $# )); do
		case "$1" in
			--name) NAME="$2"; shift 2 ;;
			--) shift; break ;;
			*) break ;;
		esac
	done
	(( $# > 0 )) || { echo "launch requires a command after --" >&2; usage; }
	local sdir
	sdir=$(load_session "$NAME")
	# shellcheck source=/dev/null
	source "$sdir/env.sh"

	local -a env_cmd=(
		env -u HYPRLAND_INSTANCE_SIGNATURE -u SWAYSOCK -u I3SOCK
		TMPDIR=/tmp
		"WAYLAND_DISPLAY=$WAYLAND_DISPLAY"
	)
	if [[ -n "${DISPLAY:-}" ]]; then
		env_cmd+=("DISPLAY=$DISPLAY")
	else
		env_cmd+=(-u DISPLAY)
	fi
	"${env_cmd[@]}" setsid "$@" </dev/null >>"$sdir/apps.log" 2>&1 &
	local cpid=$!
	echo "$cpid" >>"$sdir/children.pids"
	echo "LAUNCHED pid=$cpid"
}

cmd_exec() {
	while (( $# )); do
		case "$1" in
			--name) NAME="$2"; shift 2 ;;
			--) shift; break ;;
			*) break ;;
		esac
	done
	(( $# > 0 )) || { echo "exec requires a command after --" >&2; usage; }
	local sdir
	sdir=$(load_session "$NAME")
	# shellcheck source=/dev/null
	source "$sdir/env.sh"

	local -a env_cmd=(
		env -u HYPRLAND_INSTANCE_SIGNATURE -u SWAYSOCK -u I3SOCK
		TMPDIR=/tmp
		"WAYLAND_DISPLAY=$WAYLAND_DISPLAY"
	)
	if [[ -n "${DISPLAY:-}" ]]; then
		env_cmd+=("DISPLAY=$DISPLAY")
	else
		env_cmd+=(-u DISPLAY)
	fi
	"${env_cmd[@]}" "$@"
}

cmd_run() {
	local run_name="auto-$$"
	while (( $# )); do
		case "$1" in
			--size) SIZE="$2"; shift 2 ;;
			--maximize) MAXIMIZE=1; shift ;;
			--vnc-port) VNC_PORT="$2"; shift 2 ;;
			--) shift; break ;;
			*) echo "Unknown run option: $1" >&2; usage ;;
		esac
	done
	(( $# > 0 )) || { echo "run requires a command after --" >&2; usage; }

	local -a start_args=(--name "$run_name" --size "$SIZE")
	(( MAXIMIZE == 1 )) && start_args+=(--maximize)
	[[ -n "$VNC_PORT" ]] && start_args+=(--vnc-port "$VNC_PORT")

	trap "cmd_stop --name ${run_name@Q} >/dev/null 2>&1 || true" EXIT
	cmd_start "${start_args[@]}" >/dev/null

	local sdir
	sdir=$(session_dir "$run_name")
	# shellcheck source=/dev/null
	source "$sdir/env.sh"
	export OFFSCREEN_SESSION_NAME="$run_name"
	export OFFSCREEN_SESSION_DIR="$sdir"
	export OFFSCREEN_DESKTOP_SH="$SKILL_DIR/scripts/desktop.sh"
	env -u HYPRLAND_INSTANCE_SIGNATURE -u SWAYSOCK -u I3SOCK \
		TMPDIR=/tmp \
		"WAYLAND_DISPLAY=$WAYLAND_DISPLAY" \
		${DISPLAY:+"DISPLAY=$DISPLAY"} \
		"OFFSCREEN_VNC_ADDR=$OFFSCREEN_VNC_ADDR" \
		"OFFSCREEN_SESSION_NAME=$run_name" \
		"OFFSCREEN_SESSION_DIR=$sdir" \
		"OFFSCREEN_DESKTOP_SH=$SKILL_DIR/scripts/desktop.sh" \
		"$@"
}

cmd_resize() {
	while (( $# )) && [[ "$1" == -* ]]; do
		case "$1" in
			--name) NAME="$2"; shift 2 ;;
			*) echo "Unknown resize option: $1" >&2; usage ;;
		esac
	done
	local target_size="${1:-}"
	[[ "$target_size" =~ ^[0-9]+x[0-9]+(@[0-9]+(Hz)?)?$ ]] || { echo "Usage: desktop.sh resize [--name <n>] <WxH>" >&2; exit 2; }
	local sdir
	sdir=$(load_session "$NAME")
	# shellcheck source=/dev/null
	source "$sdir/env.sh"
	WAYLAND_DISPLAY="$WAYLAND_DISPLAY" wlr-randr --output HEADLESS-1 --custom-mode "$target_size"
}

cmd_screenshot() {
	while (( $# )) && [[ "$1" == -* ]]; do
		case "$1" in
			--name) NAME="$2"; shift 2 ;;
			*) echo "Unknown screenshot option: $1" >&2; usage ;;
		esac
	done
	local out="${1:-}"
	[[ -n "$out" ]] || { echo "Usage: desktop.sh screenshot [--name <n>] <out.png>" >&2; exit 2; }
	mkdir -p "$(dirname "$out")"
	local sdir
	sdir=$(load_session "$NAME")
	# shellcheck source=/dev/null
	source "$sdir/env.sh"
	WAYLAND_DISPLAY="$WAYLAND_DISPLAY" grim "$out"
	echo "$out"
}

cmd_input() {
	local action="$1"
	shift
	local -a args=()
	while (( $# )); do
		case "$1" in
			--name) NAME="$2"; shift 2 ;;
			*) args+=("$1"); shift ;;
		esac
	done
	require_node
	local sdir
	sdir=$(load_session "$NAME")
	# shellcheck source=/dev/null
	source "$sdir/env.sh"
	WAYLAND_DISPLAY="$WAYLAND_DISPLAY" OFFSCREEN_VNC_ADDR="$OFFSCREEN_VNC_ADDR" \
		"$NODE_BIN" "$SKILL_DIR/scripts/input.mjs" "$action" "${args[@]}"
}

cmd_clip_get() {
	while (( $# )); do
		case "$1" in
			--name) NAME="$2"; shift 2 ;;
			*) echo "Unknown clip-get option: $1" >&2; usage ;;
		esac
	done
	local sdir
	sdir=$(load_session "$NAME")
	# shellcheck source=/dev/null
	source "$sdir/env.sh"
	WAYLAND_DISPLAY="$WAYLAND_DISPLAY" wl-paste --no-newline
}

cmd_clip_set() {
	while (( $# )) && [[ "$1" == -* ]]; do
		case "$1" in
			--name) NAME="$2"; shift 2 ;;
			*) echo "Unknown clip-set option: $1" >&2; usage ;;
		esac
	done
	local text="${1:-}"
	local sdir
	sdir=$(load_session "$NAME")
	# shellcheck source=/dev/null
	source "$sdir/env.sh"
	printf '%s' "$text" | WAYLAND_DISPLAY="$WAYLAND_DISPLAY" wl-copy >/dev/null 2>&1
}

cmd_vnc_info() {
	while (( $# )); do
		case "$1" in
			--name) NAME="$2"; shift 2 ;;
			*) echo "Unknown vnc-info option: $1" >&2; usage ;;
		esac
	done
	local sdir
	sdir=$(load_session "$NAME")
	# shellcheck source=/dev/null
	source "$sdir/env.sh"
	echo "$OFFSCREEN_VNC_ADDR"
}

case "$SUBCMD" in
	start) cmd_start "$@" ;;
	stop) cmd_stop "$@" ;;
	status) cmd_status "$@" ;;
	launch) cmd_launch "$@" ;;
	exec) cmd_exec "$@" ;;
	run) cmd_run "$@" ;;
	resize) cmd_resize "$@" ;;
	screenshot) cmd_screenshot "$@" ;;
	move|click|dblclick|rightclick|middleclick|drag|scroll|type|key|hotkey) cmd_input "$SUBCMD" "$@" ;;
	clip-get) cmd_clip_get "$@" ;;
	clip-set) cmd_clip_set "$@" ;;
	vnc-info) cmd_vnc_info "$@" ;;
	-h|--help) usage ;;
	*) echo "Unknown subcommand: $SUBCMD" >&2; usage ;;
esac
