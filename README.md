# Headroom

A tiny native macOS menu bar app that shows how much of your AI coding limits you have left: **Claude Code**, **Codex** and **Antigravity**, all in one place.

<img src="screenshot.png" width="340" alt="Headroom panel">

The menu bar shows three tiny level bars (one per tool) and your highest usage. Click it for a ring per tool (outer ring: week, inner ring: 5 hours), detailed bars with marks at 70% and 90%, and when each limit resets. Colors go green, amber, red as you get close.

- **Zero tokens.** Headroom never sends a prompt to any model.
- **Local first.** Claude and Codex numbers are read from files already on your Mac. Antigravity is read with `agy usage --json`, the same quota lookup as its `/usage` panel, at most every 5 minutes.
- **Tiny.** One Swift file, no dependencies, refreshes every 60 seconds.

## Requirements

- macOS 13 or later
- Xcode Command Line Tools (`xcode-select --install`)

## Install

```bash
git clone https://github.com/dharaneesh-s/headroom.git
cd headroom
./build.sh --install
```

This builds `Headroom.app`, copies it to `~/Applications` and opens it. Turn on **Open at login** in the panel to keep it running.

## Setup per tool

**Codex:** nothing to do. Headroom reads the limit snapshots Codex writes to `~/.codex/sessions`.

**Antigravity:** nothing to do if `agy` is installed (`~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`) and signed in.

**Claude Code:** Claude Code shares its limits with your status line command, so Headroom includes a small hook that saves them. Add this to `~/.claude/settings.json`:

```json
"statusLine": {
  "type": "command",
  "command": "/path/to/headroom/hooks/claude-statusline.sh"
}
```

It also gives you a short status line in Claude Code, like `Opus · 5h 6% · wk 63%`. Claude numbers update whenever a Claude Code session is open. When a window's reset time passes, Headroom shows it as empty again.

## Where data is kept

`~/.cache/headroom/` holds the last Claude limits and the last Antigravity response. Delete it any time.

## Uninstall

```bash
rm -rf ~/Applications/Headroom.app ~/.cache/headroom
```

Then remove the `statusLine` entry from `~/.claude/settings.json`.

## License

MIT
