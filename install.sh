#!/bin/sh
# Installs AI Meter into ~/Applications by building it from source.
#
#   curl -fsSL https://raw.githubusercontent.com/feryadialoi/aimeter/main/install.sh | sh
#   ./install.sh               # from a checkout
#   ./install.sh --uninstall
set -eu

REPO="https://github.com/feryadialoi/aimeter.git"
APP="$HOME/Applications/AI Meter.app"

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
die() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

if [ "${1:-}" = "--uninstall" ]; then
  pkill -x AIMeter 2>/dev/null || true
  rm -rf "$APP"
  say "removed $APP"
  exit 0
fi

[ "$(uname -s)" = "Darwin" ] || die "AI Meter runs on macOS only"
major="$(sw_vers -productVersion | cut -d. -f1)"
[ "$major" -ge 14 ] || die "needs macOS 14 or later (found $(sw_vers -productVersion))"
command -v swift >/dev/null 2>&1 || die "Swift not found. Install the Command Line Tools: xcode-select --install"

# Build from the checkout this script sits in, or clone a fresh copy.
SRC=""
if [ -f "$(dirname "$0")/Package.swift" ] && [ -f "$(dirname "$0")/build.sh" ]; then
  SRC="$(cd "$(dirname "$0")" && pwd)"
else
  command -v git >/dev/null 2>&1 || die "git not found"
  SRC="$(mktemp -d)/aimeter"
  trap 'rm -rf "$(dirname "$SRC")"' EXIT
  say "cloning $REPO"
  git clone --depth 1 --quiet "$REPO" "$SRC"
fi

say "building (first build takes a minute)"
pkill -x AIMeter 2>/dev/null || true
sh "$SRC/build.sh" --install >/dev/null

say "installed $APP"
open "$APP"
say "AI Meter is running: look for the gauge icon in the menu bar"
