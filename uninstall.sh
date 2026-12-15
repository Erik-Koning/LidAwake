#!/bin/bash
#
# uninstall.sh — turn LidAwake off, restore normal sleep and Energy Mode, and
# remove everything install.sh put in place.
#
#   LIDAWAKE_ID     the ID it was installed with (default: local.lidawake)
#
set -euo pipefail

ID="${LIDAWAKE_ID:-local.lidawake}"
GUI="gui/$(id -u)"

APP_DIR="$HOME/Applications"
BIN_DIR="$HOME/.local/bin"
SHARE_DIR="$HOME/.local/share/lidawake"
STATE_DIR="$HOME/.local/state/lidawake"
AGENT_DIR="$HOME/Library/LaunchAgents"
SUDOERS=/etc/sudoers.d/lidawake

die()  { printf '\nuninstall: %s\n' "$*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

[[ $EUID -ne 0 ]] ||
  die "run this as your normal user, not with sudo. It asks for your password when it needs it."

# The app and CLI paths are shared by every install, so make sure they are ours.
app_id=""; cli_id=""
if [[ -f "$APP_DIR/LidAwake.app/Contents/Info.plist" ]]; then
  app_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' \
             "$APP_DIR/LidAwake.app/Contents/Info.plist" 2>/dev/null || true)
fi
if [[ -f "$BIN_DIR/lidawake" ]]; then
  cli_id=$(sed -n 's/^DEFAULTS_DOMAIN=\([^ ]*\).*/\1/p' "$BIN_DIR/lidawake")
fi
for other in "$app_id" "$cli_id"; do
  [[ -z "$other" || "$other" == "$ID" ]] ||
    die "the installed LidAwake uses ID '$other', not '$ID'. To remove it, run:
  LIDAWAKE_ID=$other ./uninstall.sh"
done

step "Turning LidAwake off (sudo may ask for your password)"
if [[ "$(/usr/bin/pmset -g | awk '/SleepDisabled/ {print $2}')" == "1" ]]; then
  # 'lidawake off' also puts Energy Mode back the way it was.
  if [[ ! -x "$BIN_DIR/lidawake" ]] || ! "$BIN_DIR/lidawake" off; then
    sudo /usr/bin/pmset -a disablesleep 0
    echo "Normal sleep restored. Energy Mode may still be Low; check System Settings → Battery."
  fi
else
  echo "Already off."
fi

step "Stopping and removing the LaunchAgents"
for kind in app watcher; do     # 'watcher' only exists on older installs
  launchctl bootout "$GUI/$ID.$kind" 2>/dev/null || true
  rm -f "$AGENT_DIR/$ID.$kind.plist"
done

step "Removing files"
rm -rf "$APP_DIR/LidAwake.app"
rm -f "$BIN_DIR/lidawake" "$BIN_DIR/lidawake-lock" "$SHARE_DIR/sudoers.lidawake"
rmdir "$SHARE_DIR" 2>/dev/null || true
rm -rf "$STATE_DIR"
defaults delete "$ID" 2>/dev/null || true

step "Removing the sudoers rule (sudo may ask for your password)"
if [[ -e "$SUDOERS" ]]; then
  sudo rm -f "$SUDOERS"
fi

step "LidAwake uninstalled"
