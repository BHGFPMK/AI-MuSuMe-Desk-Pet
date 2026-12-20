#!/usr/bin/env bash
# Packages a release zip: the universal app, the hooks and the license.
#   ./release.sh            -> build/AI-MuSuMe-Desk-Pet-v<version>.zip
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$ROOT_DIR/Resources/Info.plist")"
NAME="AI-MuSuMe-Desk-Pet-v$VERSION"
STAGE="$ROOT_DIR/build/$NAME"

"$ROOT_DIR/build.sh" --universal

rm -rf "$STAGE" "$STAGE.zip"
mkdir -p "$STAGE"
ditto "$ROOT_DIR/build/AI Desk Pet.app" "$STAGE/AI Desk Pet.app"
mkdir -p "$STAGE/hooks"
cp "$ROOT_DIR/hooks/install_hooks.py" "$ROOT_DIR/hooks/update_state.py" "$STAGE/hooks/"
cp "$ROOT_DIR/LICENSE" "$STAGE/"

(cd "$ROOT_DIR/build" && ditto -c -k --keepParent "$NAME" "$NAME.zip")
rm -rf "$STAGE"
echo "==> Release package: $ROOT_DIR/build/$NAME.zip"
