#!/usr/bin/env bash
# Example: launch any GUI app inside a persistent isolated offscreen desktop,
# drive it with isolated mouse + keyboard, take screenshots, and stop cleanly.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DSH="$SKILL_DIR/scripts/desktop.sh"
NAME="demo-$$"
trap '"$DSH" stop --name "$NAME" >/dev/null 2>&1 || true' EXIT

"$DSH" start --name "$NAME" --size 1280x800 --maximize
"$DSH" launch --name "$NAME" -- /usr/lib/chromium/chromium \
	--ozone-platform=wayland --no-first-run --no-default-browser-check \
	--disable-extensions --password-store=basic \
	--user-data-dir="/tmp/omarchy-demo-prof-$$" "https://example.com"
sleep 2

"$DSH" screenshot --name "$NAME" /tmp/demo-1.png
"$DSH" hotkey --name "$NAME" "ctrl+l"
"$DSH" type --name "$NAME" "about:blank"
"$DSH" key --name "$NAME" Return
sleep 0.5
"$DSH" screenshot --name "$NAME" /tmp/demo-2.png
rm -rf "/tmp/omarchy-demo-prof-$$"
