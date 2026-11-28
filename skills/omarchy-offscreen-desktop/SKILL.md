---
name: omarchy-offscreen-desktop
description: >-
  Give an agent its own completely isolated offscreen Wayland desktop on Omarchy
  (headless labwc + private wayvnc + wlr-randr + grim + wl-clipboard) for
  full computer use—separate screen, mouse, keyboard, and clipboard—without ever
  touching the user's real mouse, keyboard focus, clipboard, or physical monitors.
  Use when an agent needs GUI computer use (clicking, dragging, scrolling, typing,
  hotkeys) on any desktop app, IDE, or browser, or needs full-page browser
  screenshots showing the real live URL bar on Omarchy.
---

# Isolated Offscreen Computer-Use Desktop on Omarchy

Runs a **separate headless `labwc` Wayland compositor** (`WLR_BACKENDS=headless`)
with its own private seat, Xwayland display, clipboard, and `wayvnc` RFB socket.
Because it is an independent compositor—never touching the user's Hyprland seat
or `hyprctl`—the agent can move/click the mouse, drag, scroll, type, copy/paste,
launch any Wayland or X11 app, and resize its virtual monitor without interfering
with the user at all.

## When to use this vs Omarchy's built-in tools

- **`omarchy agent look page`** — quick viewport-only headless Chrome check and
  console error dump (no browser URL bar, no multi-step state).
- **`omarchy agent look app`** — single screenshot of a desktop app binary.
- **`omarchy-offscreen-desktop` (this skill)** — full **computer use** on any GUI
  app (browsers, Electron/Qt/GTK/Java apps, IDEs), multi-step flows, or
  auto-fitted browser screenshots that show the **real live URL bar**.

> Below, `SKILL_DIR` is this skill's directory (typically `~/.agents/skills/omarchy-offscreen-desktop`).

## Computer Use (Any GUI App: Screen + Mouse + Keyboard + Clipboard)

1. Start an isolated desktop session (add `--maximize` if you want a single app
   window to fill the entire virtual screen without titlebars; add `--vnc-port 5910`
   only if the user wants to watch live via a VNC viewer):

```bash
"$SKILL_DIR/scripts/desktop.sh" start --name agent1 --size 1280x800
```

2. Launch any Wayland or X11 app inside it (detached):

```bash
"$SKILL_DIR/scripts/desktop.sh" launch --name agent1 -- <command> [args...]
```

3. Observe -> Act loop:

```bash
"$SKILL_DIR/scripts/desktop.sh" screenshot --name agent1 /tmp/screen.png
"$SKILL_DIR/scripts/desktop.sh" click --name agent1 420 310
"$SKILL_DIR/scripts/desktop.sh" type --name agent1 "Hello world"
"$SKILL_DIR/scripts/desktop.sh" key --name agent1 Return
"$SKILL_DIR/scripts/desktop.sh" hotkey --name agent1 "ctrl+shift+p"
"$SKILL_DIR/scripts/desktop.sh" scroll --name agent1 640 400 down --ticks 4
"$SKILL_DIR/scripts/desktop.sh" drag --name agent1 200 200 500 350
"$SKILL_DIR/scripts/desktop.sh" resize --name agent1 1440x900
```

Clipboard inside the isolated desktop:

```bash
"$SKILL_DIR/scripts/desktop.sh" clip-set --name agent1 "copied text"
"$SKILL_DIR/scripts/desktop.sh" clip-get --name agent1
```

4. Always stop the session when finished (kills child apps, `wayvnc`, `labwc`, and
   removes `/tmp/omarchy-desktop-$USER-agent1`):

```bash
"$SKILL_DIR/scripts/desktop.sh" stop --name agent1
```

## Browser URL-Bar Screenshots & Multi-Step CDP Flows

### One-shot capture of any URL (shows live Chromium address bar, auto-fitted height)

```bash
"$SKILL_DIR/scripts/capture-url.sh" \
  "http://localhost:8080/app/items?filter=active" \
  /tmp/shot.png
```

Options: `--width 1220`, `--max-height 1700`, `--wait-ms 500`, `--selector ".page"`,
`--js "<expr>"`, `--vnc-port <port>`.

### Multi-step browser script (Node + CDP inside an ephemeral session)

See [examples/browser-flow.mjs](./examples/browser-flow.mjs):

```bash
"$SKILL_DIR/scripts/desktop.sh" run --maximize -- \
  /usr/bin/node "$SKILL_DIR/examples/browser-flow.mjs"
```

## Critical Isolation Rules

1. **NEVER use `ydotool` or `hyprctl`** inside this workflow. `ydotool` injects
   into kernel `/dev/uinput` (moving the user's real cursor/keyboard); `hyprctl`
   acts on the user's live desktop and monitors. All pointer (`move`, `click`,
   `dblclick`, `rightclick`, `middleclick`, `drag`, `scroll`) and keyboard (`type`,
   `key`, `hotkey`) input goes exclusively through the private `wayvnc` RFB Unix
   socket (`scripts/input.mjs`), with automatic isolated `wl-copy` + RFB `Ctrl+V`
   paste fallback for non-ASCII Unicode characters in `type` (use `clip-set` +
   `hotkey ctrl+shift+v` when pasting Unicode into terminal emulators). Display
   resize, capture, and clipboard use only the session's `WAYLAND_DISPLAY`
   (`wlr-randr`, `grim`, `wl-copy`/`wl-paste`).
2. **Use `/usr/lib/chromium/chromium` directly** (as `browser-cdp.mjs` does) so
   Omarchy's `/usr/bin/chromium` wrapper + `~/.config/chromium-flags.conf`
   (`--enable-unsafe-webgpu`) does not display an unsupported-flag infobar.
3. **Keep `TMPDIR=/tmp`** and pass a `/tmp` `--user-data-dir` when launching
   Chromium so `SingletonSocket` stays under the ~108-byte Unix socket limit.

## Installing on Another Omarchy Machine

```bash
sudo pacman -S --needed labwc wayvnc wlr-randr
./scripts/install-links.sh
```

## Verification After Any Run

Confirm no stray headless compositor or session directory remains and your host
Hyprland monitors are untouched:

```bash
ls -d /tmp/omarchy-desktop-* 2>/dev/null || echo "clean"
pgrep -fa "omarchy-desktop-" || echo "no leftover processes"
hyprctl monitors -j | /usr/bin/node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>console.log(JSON.parse(d).map(m=>[m.name,m.focused])))'
```
