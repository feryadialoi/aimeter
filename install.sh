#!/bin/sh
# Installs AI Meter into ~/Applications.
#
#   curl -fsSL https://raw.githubusercontent.com/feryadialoi/aimeter/main/install.sh | sh
#   ... | sh -s -- --source       build from source instead (needs the Swift toolchain)
#   ... | sh -s -- --uninstall
set -eu

REPO="feryadialoi/aimeter"
APP="$HOME/Applications/AI Meter.app"
ZIP_URL="https://github.com/$REPO/releases/latest/download/AIMeter.zip"

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
die() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

MODE="download"
case "${1:-}" in
  --uninstall)
    pkill -x AIMeter 2>/dev/null || true
    rm -rf "$APP"
    say "removed $APP"
    exit 0 ;;
  --source) MODE="source" ;;
  "") ;;
  *) die "unknown option $1 (use --source or --uninstall)" ;;
esac

[ "$(uname -s)" = "Darwin" ] || die "AI Meter runs on macOS only"
major="$(sw_vers -productVersion | cut -d. -f1)"
[ "$major" -ge 14 ] || die "needs macOS 14 or later (found $(sw_vers -productVersion))"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$HOME/Applications"

if [ "$MODE" = "download" ]; then
  say "downloading the latest release"
  curl -fsSL "$ZIP_URL" -o "$TMP/AIMeter.zip" || die "download failed: $ZIP_URL"
  ditto -x -k "$TMP/AIMeter.zip" "$TMP"
  [ -d "$TMP/AI Meter.app" ] || die "the release archive has no AI Meter.app"
  pkill -x AIMeter 2>/dev/null || true
  rm -rf "$APP"
  ditto "$TMP/AI Meter.app" "$APP"
else
  command -v swift >/dev/null 2>&1 || die "Swift not found. Install the Command Line Tools: xcode-select --install"
  command -v git >/dev/null 2>&1 || die "git not found"
  say "cloning and building (first build takes a minute)"
  git clone --depth 1 --quiet "https://github.com/$REPO.git" "$TMP/aimeter"
  pkill -x AIMeter 2>/dev/null || true
  sh "$TMP/aimeter/build.sh" --install >/dev/null
fi

say "installed $APP"
open "$APP"
say "AI Meter is running: click its icon in the menu bar"
