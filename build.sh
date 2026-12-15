#!/bin/bash
#
# build.sh — compile LidAwake into ./build and code-sign it. Installs nothing.
#
#   LIDAWAKE_ID     reverse-DNS ID for the app bundle, its defaults domain and
#                   the LaunchAgent labels (default: local.lidawake)
#   SIGN_IDENTITY   codesign identity; "-" (the default) signs ad hoc
#
set -euo pipefail
cd "$(dirname "$0")"

ID="${LIDAWAKE_ID:-local.lidawake}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
MIN_MACOS=13.0
TARGET="$(uname -m)-apple-macos$MIN_MACOS"

die() { printf 'build: %s\n' "$*" >&2; exit 1; }

[[ "$ID" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] ||
  die "LIDAWAKE_ID '$ID' must be reverse-DNS style, e.g. com.example.lidawake"
command -v swiftc >/dev/null ||
  die "swiftc not found. Install the Xcode Command Line Tools: xcode-select --install"

APP=build/LidAwake.app
rm -rf build
mkdir -p "$APP/Contents/MacOS"

echo "Compiling LidAwake.app ($TARGET)…"
sed "s|@ID@|$ID|g" templates/Info.plist > "$APP/Contents/Info.plist"
swiftc -O -target "$TARGET" -o "$APP/Contents/MacOS/LidAwake" src/LidAwake.swift

echo "Compiling lidawake-lock…"
swiftc -O -target "$TARGET" -o build/lidawake-lock src/lidawake-lock.swift

# The CLI and the app share preferences through the app's defaults domain.
sed "s|^DEFAULTS_DOMAIN=[^ ]*|DEFAULTS_DOMAIN=$ID|" src/lidawake > build/lidawake
chmod 755 build/lidawake

echo "Signing ($([[ "$SIGN_IDENTITY" == "-" ]] && echo "ad hoc" || echo "$SIGN_IDENTITY"))…"
codesign --force --sign "$SIGN_IDENTITY" --identifier "$ID.lock" build/lidawake-lock
codesign --force --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict "$APP"
codesign --verify --strict build/lidawake-lock

echo "Built into $(pwd)/build"
