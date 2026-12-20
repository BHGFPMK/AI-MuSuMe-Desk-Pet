#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="AI Desk Pet"
APP_BUNDLE="$ROOT_DIR/build/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

echo "==> Building $APP_NAME..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR/sprites"

swiftc \
  -swift-version 5 \
  -O \
  -module-cache-path "/tmp/ai-desk-pet-module-cache" \
  -framework AppKit \
  -framework CoreGraphics \
  -framework QuartzCore \
  -framework ApplicationServices \
  "$ROOT_DIR/Sources/Models.swift" \
  "$ROOT_DIR/Sources/WindowTracker.swift" \
  "$ROOT_DIR/Sources/InputBoxTracker.swift" \
  "$ROOT_DIR/Sources/QuotaStore.swift" \
  "$ROOT_DIR/Sources/QuotaBadges.swift" \
  "$ROOT_DIR/Sources/QuotaMenu.swift" \
  "$ROOT_DIR/Sources/RightClickTap.swift" \
  "$ROOT_DIR/Sources/PetPanel.swift" \
  "$ROOT_DIR/Sources/AppDelegate.swift" \
  "$ROOT_DIR/Sources/main.swift" \
  -o "$MACOS_DIR/AIDeskPet"

cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$RES_DIR/AppIcon.icns"
cp "$ROOT_DIR/Resources/sprites/"*.png "$RES_DIR/sprites/"

# Ad-hoc sign with an explicit designated requirement. Without one, an
# ad-hoc signature's requirement is the build's cdhash, so every rebuild looks
# like a new app to macOS and loses its Accessibility permission. Naming the
# bundle identifier instead lets a permission granted once carry over.
codesign --force --deep --sign - \
  -r='designated => identifier "com.bhgfpmk.ai-desk-pet"' \
  "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "==> Built successfully: $APP_BUNDLE"
