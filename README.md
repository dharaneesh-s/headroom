# Headroom

A tiny native macOS menu bar app. Out of the box it shows how much of your AI coding limits you have left (**Claude Code**, **Codex** and **Antigravity**). Drop any script into its plugins folder and it gets its own menu bar item too.

<p align="center">
<img src="screenshot-phosphor.png" width="460" alt="Headroom with the Phosphor theme: glowing green terminal over falling code rain">
</p>

The menu bar shows one number per tool with a small label, like `CL 64  CX 8  AG 7` (Claude, Codex, Antigravity). Click it to see the 5-hour and weekly limits for each tool, when each resets, and how much of the week you used today. Bars turn amber at 70% and red at 90%.

**Phosphor look.** Glowing green terminal text and block bars over falling code rain, with a matching green pill in the menu bar. The rain is drawn from scratch and only animates while the panel is open (15 fps, paused when hidden).

Prefer something calmer? Click the theme name in the footer to switch to **Minimal** (dark glass, quiet bars) or **Notebook** (handwritten on lined paper). Your choice is remembered.

<p>
<img src="screenshot.png" width="280" alt="Minimal theme">
<img src="screenshot-notebook.png" width="280" alt="Notebook theme">
</p>

- **Zero tokens.** Headroom never sends a prompt to any model.
- **Local first.** Claude and Codex numbers are read from files already on your Mac. Antigravity is read with `agy usage --json`, the same quota lookup as its `/usage` panel, at most every 5 minutes.
- **Tiny.** One Swift file, no dependencies, refreshes every 60 seconds.

## Requirements

- macOS 13 or later
- Xcode Command Line Tools (`xcode-select --install`), only if building from source

## Install

**Build from source (recommended).** You can read every line before it runs:

```bash
git clone https://github.com/dharaneesh-s/headroom.git
cd headroom
./build.sh --install
```

This builds `Headroom.app`, copies it to `~/Applications` and opens it. Turn on **Login** in the panel footer to start it when you log in.

**Or download it.** Each [release](https://github.com/dharaneesh-s/headroom/releases/latest) has a `Headroom.zip` (Apple Silicon and Intel) built from that release's tagged source with `./build.sh --release`, plus its SHA-256. Check it before opening:

```bash
shasum -a 256 -c Headroom.zip.sha256
```

The app is ad-hoc signed, not notarized by Apple, so macOS blocks the first launch. Open it once, then go to System Settings → Privacy & Security and click **Open Anyway** (on macOS 14 and earlier, right-click → **Open** also works). Building from source avoids this.

## Setup per tool

**Codex:** nothing to do. Headroom reads the limit snapshots Codex writes to `~/.codex/sessions`.

**Antigravity:** nothing to do if `agy` is installed (`~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`) and signed in. Antigravity groups its models (for example Gemini and Claude), each with its own limits; if your plan has more than one group, each gets its own rows and the menu bar shows the one closest to its limit.

**Claude Code:** Claude Code shares its limits with your status line command, so Headroom includes a small hook that saves them. Add this to `~/.claude/settings.json`:

```json
"statusLine": {
  "type": "command",
  "command": "/path/to/headroom/hooks/claude-statusline.sh"
}
```

It also gives you a short status line in Claude Code, like `Opus · 5h 6% · wk 63%`. Claude Code shares the 5-hour and weekly limits, so those are what Headroom shows. Claude numbers update whenever a Claude Code session is open. When a window's reset time passes, Headroom shows it as empty again.

## Plugins

Any executable script in `~/.config/headroom/plugins` gets its own menu bar item. Click **Plugins** in the panel to open the folder. New scripts show up within a few seconds.

The file name sets how often it runs: `weather.10m.sh` runs every 10 minutes (`s`, `m`, `h` or `d`; default 5 minutes).

What the script prints becomes the menu:

```bash
#!/bin/bash
echo "651Gi | sfimage=internaldrive"        # menu bar title
echo "---"                                    # everything below is the menu
echo "Free space: 651Gi"
echo "Open storage settings | href=x-apple.systempreferences:com.apple.settings.Storage"
echo "Say hi | shell=say param1=hello"
echo "More"
echo "--A submenu item"                       # -- nests under the line above
```

Options go after a `|`:

| Option | Does |
|---|---|
| `color=#ff6b6b` | Text color (hex, or `red`, `green`, `orange`…) |
| `sfimage=name` | Adds an SF Symbol icon |
| `font=Menlo size=12` | Font and size |
| `href=URL` | Opens a link or app URL when clicked |
| `shell=/path/or/command param1=… param2=…` | Runs a command when clicked (`bash=` works too) |
| `refresh=true` | Re-runs the plugin after the click |
| `disabled=true` | Greys the item out |

The format is close to the classic menu bar plugin format, so many existing plugins work as they are. See `examples/` for a starter.

## Where data is kept

`~/.cache/headroom/` holds the last Claude limits, the last Antigravity response, and the starting point for today's number. Delete it any time.

## Uninstall

```bash
rm -rf ~/Applications/Headroom.app ~/.cache/headroom ~/.config/headroom
```

Then remove the `statusLine` entry from `~/.claude/settings.json`.

## License

MIT
