#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Mac Wallpaper Changer"
EXEC_NAME="MacWallpaperChanger"
BUILD_DIR="$HOME/Applications"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"

# Check for Apple Command Line Tools
if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
    echo "Apple Command Line Tools are missing."
    echo "Please install them by running:"
    echo "  xcode-select --install"
    exit 1
fi

SDK_PATH="$(xcrun --show-sdk-path 2>/dev/null || true)"
if [ -z "$SDK_PATH" ] || [ ! -d "$SDK_PATH" ]; then
    echo "macOS SDK not found. Please install Apple Command Line Tools by running:"
    echo "  xcode-select --install"
    exit 1
fi

ARCH="$(uname -m)"
TARGET="${ARCH}-apple-macosx13.0"

SWIFT_FILES=()
while IFS= read -r file; do
    SWIFT_FILES+=("$file")
done < <(find "$SCRIPT_DIR/Sources" -maxdepth 1 -name '*.swift' | sort)

if [ "${#SWIFT_FILES[@]}" -eq 0 ]; then
    echo "No Swift source files found in $SCRIPT_DIR/Sources"
    exit 1
fi

# Build and sign in a temporary folder first so a failed build never removes the existing app.
WORK_TMP="$(mktemp -d)"
STAGED_DEST=""
BACKUP_DEST=""
cleanup() {
    rm -rf "$WORK_TMP"
    if [ -n "$STAGED_DEST" ] && [ -e "$STAGED_DEST" ]; then
        rm -rf "$STAGED_DEST"
    fi
}
trap cleanup EXIT

STAGED_APP="$WORK_TMP/$APP_NAME.app"
CONTENTS_DIR="$STAGED_APP/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
BINARY_PATH="$MACOS_DIR/$EXEC_NAME"

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

echo "Building $APP_NAME for $TARGET..."

swiftc \
    -swift-version 5 \
    -parse-as-library \
    -O \
    -sdk "$SDK_PATH" \
    -target "$TARGET" \
    -framework SwiftUI \
    -framework AppKit \
    -framework UniformTypeIdentifiers \
    -framework ImageIO \
    -framework Security \
    "${SWIFT_FILES[@]}" \
    -o "$BINARY_PATH"

cp "$SCRIPT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"
printf "APPL????" > "$CONTENTS_DIR/PkgInfo"

# Generate AppIcon.icns using only macOS / Apple Command Line Tools
ICON_SCRIPT="$SCRIPT_DIR/Scripts/GenerateAppIcon.swift"
if [ -f "$ICON_SCRIPT" ]; then
    echo "Generating AppIcon.icns..."
    swiftc \
        -swift-version 5 \
        -parse-as-library \
        -O \
        -sdk "$SDK_PATH" \
        -target "$TARGET" \
        -framework CoreGraphics \
        -framework ImageIO \
        -framework UniformTypeIdentifiers \
        "$ICON_SCRIPT" \
        -o "$WORK_TMP/generate-icon"

    if command -v iconutil >/dev/null 2>&1; then
        "$WORK_TMP/generate-icon" --iconset "$WORK_TMP/AppIcon.iconset"
        if ! iconutil -c icns "$WORK_TMP/AppIcon.iconset" -o "$RESOURCES_DIR/AppIcon.icns"; then
            "$WORK_TMP/generate-icon" --icns "$RESOURCES_DIR/AppIcon.icns"
        fi
    else
        "$WORK_TMP/generate-icon" --icns "$RESOURCES_DIR/AppIcon.icns"
    fi
fi

# Clear any extended attributes and ad-hoc sign inside the temporary folder
xattr -cr "$STAGED_APP" >/dev/null 2>&1 || true
codesign --force --deep --sign - "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"

echo "Build and ad-hoc signing succeeded. Installing to $APP_BUNDLE..."

# Replace only Mac Wallpaper Changer.app after build and signing succeed
mkdir -p "$BUILD_DIR"

pkill -x "$EXEC_NAME" >/dev/null 2>&1 || true
for _ in 1 2 3 4 5 6 7 8 9 10; do
    if ! pgrep -x "$EXEC_NAME" >/dev/null 2>&1; then
        break
    fi
    sleep 0.1
done

STAGED_DEST="$BUILD_DIR/.${APP_NAME}.staging.$$.app"
BACKUP_DEST="$BUILD_DIR/.${APP_NAME}.backup.$$.app"

ditto "$STAGED_APP" "$STAGED_DEST"

if [ -e "$APP_BUNDLE" ]; then
    mv "$APP_BUNDLE" "$BACKUP_DEST"
fi

if mv "$STAGED_DEST" "$APP_BUNDLE"; then
    STAGED_DEST=""
    if [ -e "$BACKUP_DEST" ]; then
        rm -rf "$BACKUP_DEST"
        BACKUP_DEST=""
    fi
else
    if [ -e "$BACKUP_DEST" ] && [ ! -e "$APP_BUNDLE" ]; then
        mv "$BACKUP_DEST" "$APP_BUNDLE" || true
    fi
    echo "Failed to install new app bundle; existing app was kept."
    exit 1
fi

touch "$APP_BUNDLE"

echo "Opening $APP_NAME..."
open "$APP_BUNDLE"
