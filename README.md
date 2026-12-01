# AI Meter

A small frosted-glass macOS window that shows, at a glance, how much of your AI coding limits you have used.

| Tool | What it shows | Where the data comes from |
|---|---|---|
| Claude | 5 hour and weekly limits, plan | Claude Code's login in the Keychain, then the Anthropic usage API |
| Codex | rate limit windows, plan | the latest `rate_limits` entry in `~/.codex/sessions` |
| Antigravity | quota per model pool, plan | the running Antigravity app's local language server |
| OpenCode | spend and tokens for today, 7 and 30 days | `~/.local/share/opencode/opencode.db` |

A card only appears for a tool that is installed. Each card uses that tool's own app icon when the app is installed.

## Install

Needs macOS 14 or later and the Swift toolchain (`xcode-select --install`). Xcode is not required.

```sh
curl -fsSL https://raw.githubusercontent.com/feryadialoi/aimeter/main/install.sh | sh
```

The script builds AI Meter from source, installs it to `~/Applications/AI Meter.app` and starts it. Run it again to update.

To remove it:

```sh
curl -fsSL https://raw.githubusercontent.com/feryadialoi/aimeter/main/install.sh | sh -s -- --uninstall
```

## Use

- Click the gauge icon in the menu bar to show or hide the window. Right-click it for Refresh and Quit.
- The pin button keeps the window above other windows. Drag anywhere on the window to move it.
- Data refreshes every 2 minutes and each time the window is shown.

Notes:

- Antigravity quota is only available while the Antigravity app is open.
- Codex shows the snapshot from your most recent Codex session, so it updates when you use Codex.

## Develop

```sh
./build.sh              # builds build/AI Meter.app
./build.sh --install    # also copies it to ~/Applications
swift build -c release && .build/release/AIMeter --dump   # print every provider's data
```
