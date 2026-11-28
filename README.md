# bernoussama.offscreen-desktop

> Isolated offscreen Wayland desktops (`labwc` headless + private `wayvnc`) for AI computer-use agents and Omarchy users — with a live bar stream, non-focus-stealing PiP overlay, interactive VNC viewer, and bundled `omarchy-offscreen-desktop` agent skill.

## Features

- **Completely Isolated Desktop**: Runs an independent headless `labwc` Wayland compositor (`WLR_BACKENDS=headless`) with its own seat, Xwayland display, and clipboard (`wl-clipboard`). Never moves your physical cursor, never steals keyboard focus, and never touches your real monitors or host clipboard.
- **In-Bar PopupCard Live Stream**: Click the bar icon (`󰢹`) to watch live JPEG frames (`2 / 5 / 10 fps`), pause/resume, save screenshots to `~/Pictures/Screenshots/`, pull the offscreen clipboard to your host clipboard, or start/stop/switch sessions.
- **Floating PiP Overlay**: Draggable, corner-snappable, non-focus-stealing LayerShell Picture-in-Picture window (`S / M / L` sizes) with click-through outside the card.
- **Full-Speed Interactive Viewer**: Click **Open Viewer** (or middle-click the bar icon) to bridge `wayvnc`'s private Unix socket to localhost and open `remote-viewer` for direct mouse & keyboard control.
- **Zero Idle Overhead**: Uses a fast glob probe when no offscreen desktop is running and captures frames only while a popup or PiP stream is active and unpaused (with SHA-1 frame deduplication).
- **Bundled Agent Skill**: Ships [`skills/omarchy-offscreen-desktop/`](skills/omarchy-offscreen-desktop/SKILL.md) with `desktop.sh`, RFB pointer/keyboard injector (`input.mjs`), full-page live-URL Chromium capture (`capture-url.sh`), and harness symlinker (`install-links.sh`).

---

## Installation

### Recommended (Omarchy CLI)

1. Install required lightweight packages (`grim`, `wl-clipboard`, `jq`, and `nodejs` are normally already present on Omarchy):

   ```bash
   sudo pacman -S --needed labwc wayvnc wlr-randr virt-viewer
   ```

2. Add and enable the bar plugin directly from GitHub:

   ```bash
   omarchy plugin add https://github.com/bernoussama/bernoussama.offscreen-desktop.git --enable
   ```

3. Link the bundled `omarchy-offscreen-desktop` skill into your AI coding agents (Claude Code, Codex, Gemini/Antigravity, Pi, Hermes, OpenCode, Cursor):

   ```bash
   npx skills add bernoussama/bernoussama.offscreen-desktop
   # Or using the bundled symlinker directly:
   ~/.config/omarchy/plugins/bernoussama.offscreen-desktop/skills/omarchy-offscreen-desktop/scripts/install-links.sh
   ```

### One-line Installer

Checks dependencies, installs via `omarchy plugin add --enable`, and links the agent skill:

```bash
bash <(curl -sSL https://raw.githubusercontent.com/bernoussama/bernoussama.offscreen-desktop/main/install.sh)
```

### Updating

```bash
omarchy plugin update bernoussama.offscreen-desktop
```

---

## Bar Controls

- **Left-click**: Toggle the **Offscreen Desktop** popup card (live stream, session list, FPS/pause, screenshot, clipboard sync, start/stop).
- **Right-click**: Toggle the floating **PiP overlay** for the active session (drag anywhere by its title strip, snap corners, or cycle `S / M / L` sizes).
- **Middle-click**: Launch the full interactive **`remote-viewer`** window for the active session.

---

## Agent Skill CLI Quick Start

Once the skill is linked, any AI agent on Omarchy can spin up and drive its own offscreen desktop:

```bash
DS=~/.agents/skills/omarchy-offscreen-desktop/scripts/desktop.sh

# Start an isolated desktop & launch an app inside it
"$DS" start --name work --size 1280x800 --maximize
"$DS" launch --name work -- /usr/lib/chromium/chromium \
  --ozone-platform=wayland --force-device-scale-factor=1 \
  --no-first-run --new-window "https://example.com"

# Drive pointer/keyboard/clipboard without touching the user's host desktop
"$DS" click --name work 300 220
"$DS" type --name work "Bonjour Omarchy!"
"$DS" screenshot --name work /tmp/out.png
"$DS" stop --name work
```

For full-page screenshots of a URL with the real live browser address bar:

```bash
~/.agents/skills/omarchy-offscreen-desktop/scripts/capture-url.sh "https://example.com" /tmp/page.png
```

---

## Security & Isolation

- Session directories (`/tmp/omarchy-desktop-$USER-<name>`) are verified to be user-owned and symlink-free; session names are strictly validated against `^[A-Za-z0-9._-]{1,64}$`.
- `wayvnc` listens on a user-private Unix socket (`0700` session dir) and only bridges transiently to `127.0.0.1` while **Open Viewer** is open.
- Never uses `ydotool` (`/dev/uinput`) or host `hyprctl` input dispatchers.

## License

MIT — see [LICENSE](LICENSE).
