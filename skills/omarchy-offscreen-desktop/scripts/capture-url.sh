#!/usr/bin/env bash
# One-shot offscreen capture of any URL (http/https/file) with live browser URL bar
# inside an isolated maximized labwc headless session.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NODE_BIN="${OFFSCREEN_NODE_BIN:-$(command -v /usr/bin/node || command -v node || true)}"
[[ -n "$NODE_BIN" && -x "$NODE_BIN" ]] || { echo "Node.js is required" >&2; exit 1; }

if (( $# < 2 )) || [[ "$1" == "-h" || "$1" == "--help" ]]; then
	cat >&2 <<'EOF'
Usage: capture-url.sh <url> <out.png> [--width 1220] [--max-height 1700] [--wait-ms 500] [--selector <css>] [--js <expr>] [--vnc-port <port>]
EOF
	exit 2
fi

URL="$1"
OUT="$2"
shift 2

WIDTH=1220
MAX_HEIGHT=1700
VNC_PORT=""
EXTRA_ARGS=()

while (( $# )); do
	case "$1" in
		--width) WIDTH="$2"; EXTRA_ARGS+=(--width "$2"); shift 2 ;;
		--max-height) MAX_HEIGHT="$2"; EXTRA_ARGS+=(--max-height "$2"); shift 2 ;;
		--vnc-port) VNC_PORT="$2"; shift 2 ;;
		--wait-ms|--selector|--js) EXTRA_ARGS+=("$1" "$2"); shift 2 ;;
		*) echo "Unknown option: $1" >&2; exit 2 ;;
	esac
done

RUN_ARGS=(--size "${WIDTH}x950" --maximize)
[[ -n "$VNC_PORT" ]] && RUN_ARGS+=(--vnc-port "$VNC_PORT")

exec "$SKILL_DIR/scripts/desktop.sh" run "${RUN_ARGS[@]}" -- \
	env OFFSCREEN_WIDTH="$WIDTH" OFFSCREEN_MAX_HEIGHT="$MAX_HEIGHT" \
	"$NODE_BIN" "$SKILL_DIR/scripts/browser-cdp.mjs" "$URL" "$OUT" "${EXTRA_ARGS[@]}"
