# AI Meter

A small frosted-glass macOS window that shows, at a glance, how much of your AI coding limits you have used.

| Tool | What it shows | Where the data comes from |
|---|---|---|
| Claude | 5 hour and weekly limits, plan | Claude Code's login in the Keychain, then the Anthropic usage API |
| Codex | rate limit windows, plan | the latest `rate_limits` entry in `~/.codex/sessions` |
| Antigravity | quota per model pool, plan | the running Antigravity app's local language server |
| OpenCode | spend and tokens for today, 7 and 30 days | `~/.local/share/opencode/opencode.db` |

A card only appears for a tool that is installed.

## Install

Needs macOS 14 or later.

```sh
curl -fsSL https://raw.githubusercontent.com/feryadialoi/aimeter/main/install.sh | sh
```

This downloads the latest prebuilt release (Apple silicon and Intel), installs it to `~/Applications/AI Meter.app` and starts it. Run it again to update. No clone or toolchain needed.

To build from source instead (needs `xcode-select --install`):

```sh
curl -fsSL https://raw.githubusercontent.com/feryadialoi/aimeter/main/install.sh | sh -s -- --source
```

To remove it:

```sh
curl -fsSL https://raw.githubusercontent.com/feryadialoi/aimeter/main/install.sh | sh -s -- --uninstall
```

Every push to `main` publishes a new release through GitHub Actions.

## Use

- Click the ring icon in the menu bar to show or hide the window. The ring fills to your highest usage across all tools. Right-click it for Refresh and Quit.
- The pin button keeps the window above other windows. Drag anywhere on the window to move it.
- Data refreshes every minute (Claude every 5) and each time the window is shown.

Notes:

- Antigravity quota is read from the Antigravity app, so it shows while the app is open. After that the card keeps the last reading, marked with its age.
- Claude is checked at most every 5 minutes, because its usage endpoint rate limits. On a rate limit the card keeps the last reading.
- Codex shows the snapshot from your most recent Codex session, so it updates when you use Codex.

## Develop

```sh
./build.sh              # builds build/AI Meter.app
./build.sh --install    # also copies it to ~/Applications
swift build -c release && .build/release/AIMeter --dump   # print every provider's data
```
