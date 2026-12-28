#!/usr/bin/env bash
# Build local, unnotarized release candidates from one clean Git revision.
# Nothing in this script publishes to GitHub or contacts Apple's notary service.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
if [[ ! -d .git && ! -f .git ]]; then
    echo "Run from a Git checkout. To build from a source ZIP, use ./scripts/bundle_app.sh release." >&2
    exit 1
fi
if [[ -n "$(git status --porcelain --untracked-files=normal)" ]]; then
    echo "The working tree has changes. Review and commit the intended files before packaging." >&2
    exit 1
fi
REV="$(git rev-parse --verify HEAD)"
VERSION="$(git show "$REV:VERSION")"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Invalid VERSION" >&2
    exit 1
fi

NAME="SnapLite-$VERSION"
DEST="$ROOT/dist/releases/$VERSION"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/SnapLite-package.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
export COPYFILE_DISABLE=1
SOURCE="$NAME-source.zip"
git archive --format=zip --prefix="$NAME/" --output="$STAGE/$SOURCE" "$REV"
cd "$STAGE"
unzip -tq "$SOURCE"
unzip -q "$SOURCE"
test -x "$NAME/scripts/bundle_app.sh"
test -f "$NAME/LICENSE"
test -f "$NAME/.github/workflows/ci.yml"

# A fresh build of the exported sources also verifies that no files from the
# developer's checkout, signing keychain or build cache are required.
CODE_SIGN_IDENTITY=- "$NAME/scripts/bundle_app.sh" release
APP="$NAME/dist/SnapLite.app"
INFO="$APP/Contents/Info.plist"
test "$(plutil -extract CFBundleShortVersionString raw -o - "$INFO")" = "$VERSION"
test "$(plutil -extract CFBundleIdentifier raw -o - "$INFO")" = com.snaplite.macos
test -s "$APP/Contents/Resources/SnapLite.icns"
cmp "$NAME/LICENSE" "$APP/Contents/Resources/LICENSE"
cmp "$NAME/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/THIRD_PARTY_NOTICES.md"
ARCH="$(lipo -archs "$APP/Contents/MacOS/SnapLite" | tr ' ' '-')"
BINARY="$NAME-macOS-$ARCH-preview.zip"
ditto -c -k --norsrc --noextattr --noqtn --keepParent "$APP" "$BINARY"
unzip -tq "$BINARY"
ditto -x -k "$BINARY" verify
codesign --verify --deep --strict verify/SnapLite.app
codesign -dv verify/SnapLite.app 2>&1 | grep '^Signature=adhoc$'
test -x verify/SnapLite.app/Contents/MacOS/SnapLite
shasum -a 256 "$SOURCE" "$BINARY" > SHA256SUMS
shasum -a 256 -c SHA256SUMS
mkdir -p "$DEST"
mv "$SOURCE" "$BINARY" SHA256SUMS "$DEST/"
echo "Local preview only (ad hoc, not notarized): $DEST"
