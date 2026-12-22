#!/bin/bash
# Packages JustSpeak.app into a single compressed drag-and-drop .dmg installer.
#
# Usage:
#   ./Scripts/build-dmg.sh
#   JUSTSPEAK_SKIP_BUILD=1 ./Scripts/build-dmg.sh
#
# Environment variables:
#   JUSTSPEAK_VERSION          Version string in filename and bundle (default: 0.1.0).
#   JUSTSPEAK_SKIP_BUILD=1     Reuse the existing Swift build instead of rebuilding.
#   JUSTSPEAK_SIGN_IDENTITY    Optional signing identity (also signs the .dmg when set).
#   JUSTSPEAK_SIGN_KEYCHAIN    Optional keychain path for JUSTSPEAK_SIGN_IDENTITY.
#   JUSTSPEAK_NOTARY_PROFILE   Optional `xcrun notarytool` keychain profile to notarize & staple.
#   JUSTSPEAK_DMG_PATH         Optional output DMG path (default: build/JustSpeak-<version>.dmg).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="${JUSTSPEAK_VERSION:-0.1.0}"
APP_PATH="$ROOT/build/JustSpeak.app"
DMG_PATH="${JUSTSPEAK_DMG_PATH:-$ROOT/build/JustSpeak-${VERSION}.dmg}"
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/justspeak-dmg.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

log() { printf '==> %s\n' "$*"; }

"$ROOT/Scripts/build-app.sh"

if [[ ! -d "$APP_PATH" ]]; then
    echo "error: $APP_PATH not found after running Scripts/build-app.sh" >&2
    exit 1
fi

log "Staging DMG contents"
cp -R "$APP_PATH" "$STAGING_DIR/JustSpeak.app"
ln -s /Applications "$STAGING_DIR/Applications"

rm -f "$DMG_PATH"
mkdir -p "$(dirname "$DMG_PATH")"

log "Creating $DMG_PATH"
hdiutil create \
    -volname "JustSpeak" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH" >/dev/null

if [[ -n "${JUSTSPEAK_SIGN_IDENTITY:-}" ]]; then
    log "Signing DMG with $JUSTSPEAK_SIGN_IDENTITY"
    sign_args=(--force --timestamp=none)
    if [[ -n "${JUSTSPEAK_SIGN_KEYCHAIN:-}" ]]; then
        sign_args+=(--keychain "$JUSTSPEAK_SIGN_KEYCHAIN")
    fi
    sign_args+=(--sign "$JUSTSPEAK_SIGN_IDENTITY" "$DMG_PATH")
    codesign "${sign_args[@]}"
fi

if [[ -n "${JUSTSPEAK_NOTARY_PROFILE:-}" ]]; then
    log "Submitting DMG for Apple notarization (profile: $JUSTSPEAK_NOTARY_PROFILE)"
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$JUSTSPEAK_NOTARY_PROFILE" --wait
    log "Stapling notarization ticket"
    xcrun stapler staple "$DMG_PATH"
fi

log "Verifying DMG"
hdiutil verify "$DMG_PATH" >/dev/null

DMG_SIZE="$(du -sh "$DMG_PATH" | awk '{print $1}')"
echo
echo "Packaged $DMG_PATH ($DMG_SIZE)"
echo "  Install: Open the DMG and drag JustSpeak.app into Applications."
