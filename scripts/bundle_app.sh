#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
VERSION="$(cat "$ROOT/VERSION")"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "VERSION must contain a numeric major.minor.patch version." >&2
    exit 1
fi
DIST_DIR="$ROOT/dist"
APP_BUNDLE="$DIST_DIR/SnapLite.app"

# macOS associates screen recording permission with the designated requirement.
# Ad-hoc signatures tie that requirement to the hash of a single build.
IDENTITY="${CODE_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    IDENTITIES="$(security find-identity -v -p codesigning | awk '/"Apple Development: / { print $2 }')"
    case "$IDENTITIES" in
        *$'\n'*)
            echo "Multiple Apple Development identities. Set CODE_SIGN_IDENTITY to the desired signing identity." >&2
            exit 1
            ;;
        "")
            if [[ -d "$APP_BUNDLE" ]] && codesign -dv "$APP_BUNDLE" 2>&1 | grep -q '^TeamIdentifier=[A-Z0-9]'; then
                echo "No development certificate. Keeping the signed app. Set CODE_SIGN_IDENTITY explicitly." >&2
                exit 1
            fi
            IDENTITY="-"
            ;;
        *) IDENTITY="$IDENTITIES" ;;
    esac
fi

echo "Building SnapLite ($CONFIG)..."
swift build --package-path "$ROOT" -c "$CONFIG"

BIN_DIR="$(swift build --package-path "$ROOT" -c "$CONFIG" --show-bin-path)"

echo "Packaging $APP_BUNDLE..."
mkdir -p "$DIST_DIR"
STAGE="$(mktemp -d "$DIST_DIR/.bundle.XXXXXX")"
CONTENTS="$STAGE/SnapLite.app/Contents"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"

cp "$BIN_DIR/SnapLite" "$CONTENTS/MacOS/SnapLite"
chmod +x "$CONTENTS/MacOS/SnapLite"
cp "$ROOT/LICENSE" "$ROOT/THIRD_PARTY_NOTICES.md" "$CONTENTS/Resources/"
if [[ "$CONFIG" == release ]]; then
    # The developer's SwiftPM products retain symbols. Only strip the bundled copy.
    xcrun strip -S -x "$CONTENTS/MacOS/SnapLite"
fi

cat > "$CONTENTS/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>SnapLite</string>
    <key>CFBundleIconFile</key>
    <string>SnapLite.icns</string>
    <key>CFBundleIdentifier</key>
    <string>com.snaplite.macos</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SnapLite</string>
    <key>CFBundleDisplayName</key>
    <string>SnapLite</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleVersion</key>
    <string>4</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>SnapLite 需要屏幕录制权限以实现高清截屏、滚动长截图与区域录屏功能。</string>
</dict>
</plist>
EOF
plutil -insert CFBundleShortVersionString -string "$VERSION" "$CONTENTS/Info.plist"

# Icon Composer lets modern macOS apply its mask once. actool also creates
# an .icns for older systems and for the menu's small color preview.
ICON="$ROOT/Resources/SnapLite.icon"
SDK="$(xcrun --sdk macosx --show-sdk-version)"
if [[ "${SDK%%.*}" -ge 26 ]] && xcrun --find actool >/dev/null 2>&1; then
    xcrun actool "$ICON" --compile "$CONTENTS/Resources" --platform macosx \
        --minimum-deployment-target 15.0 --app-icon SnapLite \
        --output-partial-info-plist "$STAGE/icon-info.plist"
    plutil -insert CFBundleIconName -string SnapLite "$CONTENTS/Info.plist"
    test -s "$CONTENTS/Resources/Assets.car"
else
    # Keep builds using Xcode 16 or standalone Command Line Tools usable.
    ICONSET="$STAGE/SnapLite.iconset"
    mkdir -p "$ICONSET"
    for points in 16 32 128 256 512; do
        for scale in 1 2; do
            pixels=$((points * scale))
            suffix=""
            if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
            sips -z "$pixels" "$pixels" "$ICON/Assets/SnapLite.png" \
                --out "$ICONSET/icon_${points}x${points}${suffix}.png" >/dev/null
        done
    done
    iconutil -c icns "$ICONSET" -o "$CONTENTS/Resources/SnapLite.icns"
fi
test -s "$CONTENTS/Resources/SnapLite.icns"

if [[ "$IDENTITY" == "-" ]]; then
    echo "Warning: ad-hoc signing may require new screen recording permission after updates." >&2
fi
if [[ "$IDENTITY" == "Developer ID Application:"* ]]; then
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$STAGE/SnapLite.app"
else
    codesign --force --sign "$IDENTITY" "$STAGE/SnapLite.app"
fi
codesign --verify --strict "$STAGE/SnapLite.app"

# Only replace the previous bundle after the new signature has been verified.
if [[ -d "$APP_BUNDLE" ]]; then
    mv "$APP_BUNDLE" "$STAGE/previous.bundle"
fi
if ! mv "$STAGE/SnapLite.app" "$APP_BUNDLE"; then
    if [[ -d "$STAGE/previous.bundle" ]]; then
        mv "$STAGE/previous.bundle" "$APP_BUNDLE"
    fi
    exit 1
fi
rm -rf "$STAGE"

echo "Done!"
du -sh "$APP_BUNDLE"
ls -lh "$APP_BUNDLE/Contents/MacOS/SnapLite"
