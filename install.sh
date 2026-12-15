#!/bin/bash
#
# install.sh — build LidAwake and install it for the current user.
# Safe to re-run: it upgrades an existing install with the same ID in place.
#
#   LIDAWAKE_ID     reverse-DNS ID (default: local.lidawake), see build.sh
#   SIGN_IDENTITY   codesign identity (default: ad hoc), see build.sh
#
# Installs:
#   ~/Applications/LidAwake.app                   menu bar app
#   ~/.local/bin/lidawake                         CLI (the app calls it)
#   ~/.local/bin/lidawake-lock                    lock-screen helper
#   ~/Library/LaunchAgents/<ID>.app.plist         starts the app at login
#   /etc/sudoers.d/lidawake                       passwordless sudo for 8 exact
#                                                 pmset command lines
#   ~/.local/share/lidawake/sudoers.lidawake      copy of that rule
#   ~/.local/state/lidawake/                      logs and saved Energy Mode
#
set -euo pipefail
cd "$(dirname "$0")"

export LIDAWAKE_ID="${LIDAWAKE_ID:-local.lidawake}"
ID=$LIDAWAKE_ID
GUI="gui/$(id -u)"

APP_DIR="$HOME/Applications"
BIN_DIR="$HOME/.local/bin"
SHARE_DIR="$HOME/.local/share/lidawake"
STATE_DIR="$HOME/.local/state/lidawake"
AGENT_DIR="$HOME/Library/LaunchAgents"
SUDOERS=/etc/sudoers.d/lidawake

die()  { printf '\ninstall: %s\n' "$*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }
sed_escape() { printf '%s' "$1" | sed 's/[|&\\]/\\&/g'; }

[[ "$(uname -s)" == Darwin ]] || die "LidAwake only runs on macOS."
[[ $EUID -ne 0 ]] ||
  die "run this as your normal user, not with sudo. It asks for your password when it needs it."

# --- don't overwrite an install that uses a different ID -----------------------

# IDs of whatever LidAwake pieces are already installed, one per line.
installed_ids() {
  local plist label
  if [[ -f "$APP_DIR/LidAwake.app/Contents/Info.plist" ]]; then
    /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' \
      "$APP_DIR/LidAwake.app/Contents/Info.plist" 2>/dev/null || true
  fi
  if [[ -f "$BIN_DIR/lidawake" ]]; then
    sed -n 's/^DEFAULTS_DOMAIN=\([^ ]*\).*/\1/p' "$BIN_DIR/lidawake"
  fi
  for plist in "$AGENT_DIR"/*.plist; do
    [[ -f "$plist" ]] || continue
    grep -qE 'LidAwake\.app/Contents/MacOS/LidAwake|\.local/bin/lidawake<' "$plist" || continue
    label=$(/usr/libexec/PlistBuddy -c 'Print :Label' "$plist" 2>/dev/null) || continue
    printf '%s\n' "${label%.*}"     # strip the .app / .watcher suffix
  done
}

other_id=$(installed_ids | grep -vxF "$ID" | head -1 || true)
if [[ -n "$other_id" ]]; then
  die "found an existing LidAwake install with ID '$other_id' (this install would use '$ID').
Installing next to it would give you two menu bar icons fighting over the same
settings. Either:
  upgrade it in place:   LIDAWAKE_ID=$other_id ./install.sh
  or remove it first:    LIDAWAKE_ID=$other_id ./uninstall.sh"
fi

# --- build ----------------------------------------------------------------------

step "Building"
./build.sh

# --- sudoers rule ---------------------------------------------------------------
# Done before touching anything already installed, so a failure here (e.g. a
# non-admin account) leaves a working install as it was.

step "Installing the sudoers rule for pmset (sudo may ask for your password)"
mkdir -p "$SHARE_DIR"
sed "s|@USER@|$(sed_escape "$(id -un)")|g" templates/sudoers.lidawake > "$SHARE_DIR/sudoers.lidawake"
/usr/sbin/visudo -cf "$SHARE_DIR/sudoers.lidawake" >/dev/null ||
  die "the generated sudoers rule failed validation; nothing was installed."
sudo /usr/bin/install -m 0440 -o root -g wheel "$SHARE_DIR/sudoers.lidawake" "$SUDOERS" ||
  die "couldn't install $SUDOERS. LidAwake needs an administrator account for this step."
# The rule only works if /etc/sudoers includes /etc/sudoers.d (stock macOS does).
sudo -n -l /usr/bin/pmset -a disablesleep 1 >/dev/null 2>&1 ||
  printf 'warning: sudo is not picking up %s, so the menu bar toggle will fail.\nCheck that /etc/sudoers contains: #includedir /private/etc/sudoers.d\n' "$SUDOERS" >&2

# --- files ----------------------------------------------------------------------

step "Stopping any running copy"
# Versions before the app did its own watching also ran a separate watcher
# agent (bash in Login Items). Remove it so it can't come back.
for kind in app watcher; do
  launchctl bootout "$GUI/$ID.$kind" 2>/dev/null || true
done
rm -f "$AGENT_DIR/$ID.watcher.plist"

step "Installing files"
mkdir -p "$APP_DIR" "$BIN_DIR" "$STATE_DIR" "$AGENT_DIR"
rm -rf "$APP_DIR/LidAwake.app"
ditto build/LidAwake.app "$APP_DIR/LidAwake.app"
# install(1) unlinks the old file first, so a running binary is never
# overwritten in place (which would break its code signature).
install -m 0755 build/lidawake "$BIN_DIR/lidawake"
install -m 0755 build/lidawake-lock "$BIN_DIR/lidawake-lock"
echo "  $APP_DIR/LidAwake.app"
echo "  $BIN_DIR/lidawake"
echo "  $BIN_DIR/lidawake-lock"

# --- launch agents --------------------------------------------------------------

# launchd can take a moment to let go of a label after bootout.
start_agent() {
  local i
  for i in 1 2 3 4 5 6 7 8 9; do
    launchctl bootstrap "$GUI" "$1" 2>/dev/null && return 0
    sleep 0.5
  done
  launchctl bootstrap "$GUI" "$1"    # last try, with the error visible
}

step "Starting LidAwake"
plist="$AGENT_DIR/$ID.app.plist"
sed -e "s|@ID@|$ID|g" -e "s|@HOME@|$(sed_escape "$HOME")|g" templates/app.plist > "$plist"
plutil -lint -s "$plist"
start_agent "$plist"
echo "  $plist"

# --- done -----------------------------------------------------------------------

step "Installed"
sleep 1    # give the app a moment so status reports it as running
"$BIN_DIR/lidawake" status
case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) printf '\nTo use the lidawake command, add %s to your PATH:\n' "$BIN_DIR"
     printf "  echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zprofile\n" ;;
esac
