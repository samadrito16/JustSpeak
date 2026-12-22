#!/bin/bash
# Builds JustSpeak.app from the Swift package.
#
# By default this signs with a local self-signed code-signing identity that it creates once in
# ~/Library/Application Support/JustSpeak/Signing. Reusing that identity keeps macOS privacy
# permissions (Microphone, Accessibility, Input Monitoring, ...) across rebuilds.
#
# Signing-related environment variables:
#   JUSTSPEAK_SIGN_IDENTITY   Sign with an existing identity instead of the local one (for example
#                             "Apple Development: you@example.com" or "Developer ID Application: ...").
#   JUSTSPEAK_SIGN_KEYCHAIN   Optional keychain path to search for JUSTSPEAK_SIGN_IDENTITY.
#   JUSTSPEAK_ADHOC_SIGN=1    Force an ad-hoc signature (no certificate; permissions may reset).
#   JUSTSPEAK_SIGNING_DIR     Where to keep the local signing keychain (default above).
#
# Other environment variables:
#   JUSTSPEAK_CONFIG=release  Swift build configuration (default: release).
#   JUSTSPEAK_VERSION         CFBundleShortVersionString (default: 0.1.0).
#   JUSTSPEAK_BUILD           CFBundleVersion (default: 1).
#   JUSTSPEAK_SKIP_BUILD=1    Re-package the already-built executable without running swift build.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CONFIG="${JUSTSPEAK_CONFIG:-release}"
PRODUCT="JustSpeak"
APP_NAME="JustSpeak"
BUNDLE_ID="com.justspeak.app"
VERSION="${JUSTSPEAK_VERSION:-0.1.0}"
BUILD_NUMBER="${JUSTSPEAK_BUILD:-1}"
APP="$ROOT/build/$APP_NAME.app"
CONTENTS="$APP/Contents"
LOCAL_IDENTITY_NAME="JustSpeak Local Signing"
SIGNING_DIR="${JUSTSPEAK_SIGNING_DIR:-$HOME/Library/Application Support/JustSpeak/Signing}"

log() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }

# MARK: - Build

if [[ "${JUSTSPEAK_SKIP_BUILD:-0}" != "1" ]]; then
    log "Building $PRODUCT ($CONFIG)"
    swift build -c "$CONFIG" --product "$PRODUCT"
fi

BIN_DIR=""
if [[ "${JUSTSPEAK_SKIP_BUILD:-0}" == "1" ]]; then
    CAPITALIZED_CONFIG="$(printf '%s' "$CONFIG" | awk '{print toupper(substr($0,1,1)) tolower(substr($0,2))}')"
    for candidate in \
        "$ROOT/.build/out/Products/$CAPITALIZED_CONFIG" \
        "$ROOT/.build/arm64-apple-macosx/$CONFIG" \
        "$ROOT/.build/$CONFIG"; do
        if [[ -x "$candidate/$PRODUCT" ]]; then
            BIN_DIR="$candidate"
            break
        fi
    done
fi
if [[ -z "$BIN_DIR" ]]; then
    BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
fi
EXECUTABLE="$BIN_DIR/$PRODUCT"
if [[ ! -x "$EXECUTABLE" ]]; then
    echo "error: $EXECUTABLE was not found. Run again without JUSTSPEAK_SKIP_BUILD=1." >&2
    exit 1
fi

# MARK: - Assemble bundle

log "Assembling $APP"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$EXECUTABLE" "$CONTENTS/MacOS/$PRODUCT"
chmod 755 "$CONTENTS/MacOS/$PRODUCT"

# SwiftPM resource bundles (for example GRDB_GRDB.bundle) are looked up in Bundle.main.resourceURL.
shopt -s nullglob
for bundle in "$BIN_DIR"/*.bundle; do
    cp -R "$bundle" "$CONTENTS/Resources/$(basename "$bundle")"
done
shopt -u nullglob

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>JustSpeak</string>
    <key>CFBundleExecutable</key>
    <string>JustSpeak</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>JustSpeak</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.productivity</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
    <key>NSMicrophoneUsageDescription</key>
    <string>JustSpeak records your voice only while you hold the dictation key, so it can transcribe what you say.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>JustSpeak adds events to your calendar when you ask for one with a spoken command.</string>
    <key>NSRemindersFullAccessUsageDescription</key>
    <string>JustSpeak adds reminders when you ask for one with a spoken command.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>JustSpeak opens apps and links you ask for by voice, and runs a Shortcut only after you confirm it.</string>
</dict>
</plist>
PLIST
printf 'APPL????' > "$CONTENTS/PkgInfo"
plutil -lint "$CONTENTS/Info.plist" >/dev/null

# MARK: - Sign

# Signs nested resource bundles first, then the app, with one identity.
sign_app() {
    local identity="$1"
    local keychain="${2:-}"
    local args=(--force --timestamp=none)
    if [[ -n "$keychain" ]]; then
        args+=(--keychain "$keychain")
    fi
    args+=(--sign "$identity")

    local bundle
    shopt -s nullglob
    for bundle in "$CONTENTS/Resources"/*.bundle; do
        codesign "${args[@]}" "$bundle"
    done
    shopt -u nullglob
    codesign "${args[@]}" "$APP"
}

# Creates (once) and unlocks a dedicated keychain holding a self-signed code-signing certificate.
# Keeping the private key out of the login keychain avoids keychain-access prompts during builds.
prepare_local_identity() {
    local keychain="$SIGNING_DIR/JustSpeak.signing.keychain-db"
    local password_file="$SIGNING_DIR/keychain-password"

    mkdir -p "$SIGNING_DIR"
    chmod 700 "$SIGNING_DIR"

    if [[ ! -f "$keychain" || ! -f "$password_file" ]]; then
        if [[ -e "$keychain" || -e "$password_file" ]]; then
            warn "Incomplete signing keychain in $SIGNING_DIR; recreating it."
            rm -f "$keychain" "$password_file"
        fi
        log "Creating a local self-signed code-signing identity in $SIGNING_DIR"
        local password
        password="$(openssl rand -hex 24)"
        local tmp
        tmp="$(mktemp -d "${TMPDIR:-/tmp}/justspeak-signing.XXXXXX")"

        if ! (
            umask 077
            security create-keychain -p "$password" "$keychain"
            security set-keychain-settings -lut 21600 "$keychain"
            security unlock-keychain -p "$password" "$keychain"
            openssl req -x509 -newkey rsa:2048 -nodes \
                -keyout "$tmp/key.pem" -out "$tmp/cert.pem" -days 3650 \
                -subj "/CN=$LOCAL_IDENTITY_NAME" \
                -addext "keyUsage=critical,digitalSignature" \
                -addext "extendedKeyUsage=critical,codeSigning" \
                -addext "basicConstraints=critical,CA:false" >/dev/null 2>&1
            security import "$tmp/cert.pem" -k "$keychain" -T /usr/bin/codesign >/dev/null
            security import "$tmp/key.pem" -k "$keychain" -T /usr/bin/codesign -x >/dev/null
            security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
            printf '%s\n' "$password" > "$password_file"
            chmod 600 "$password_file"
        ); then
            rm -rf "$tmp"
            rm -f "$password_file"
            security delete-keychain "$keychain" >/dev/null 2>&1 || true
            return 1
        fi
        rm -rf "$tmp"
        log "Local signing identity ready; it will be reused on future builds."
    fi

    if ! security unlock-keychain -p "$(cat "$password_file")" "$keychain" >/dev/null 2>&1; then
        warn "Could not unlock $keychain."
        return 1
    fi
    LOCAL_KEYCHAIN="$keychain"
}

IDENTITY="${JUSTSPEAK_SIGN_IDENTITY:-}"
SIGN_KEYCHAIN=""
LOCAL_KEYCHAIN=""

if [[ "${JUSTSPEAK_ADHOC_SIGN:-0}" == "1" ]]; then
    IDENTITY=""
    log "Signing ad-hoc (JUSTSPEAK_ADHOC_SIGN=1)"
elif [[ -n "$IDENTITY" ]]; then
    SIGN_KEYCHAIN="${JUSTSPEAK_SIGN_KEYCHAIN:-}"
    log "Signing with identity: $IDENTITY"
else
    if prepare_local_identity; then
        IDENTITY="$LOCAL_IDENTITY_NAME"
        SIGN_KEYCHAIN="$LOCAL_KEYCHAIN"
    else
        warn "Could not prepare the local signing identity; falling back to an ad-hoc signature."
        warn "macOS may ask for permissions again after rebuilds unless JUSTSPEAK_SIGN_IDENTITY is set."
        IDENTITY=""
        SIGN_KEYCHAIN=""
    fi
fi

if [[ -n "$IDENTITY" ]]; then
    if ! sign_app "$IDENTITY" "$SIGN_KEYCHAIN"; then
        warn "Signing with \"$IDENTITY\" failed; falling back to an ad-hoc signature."
        IDENTITY=""
        SIGN_KEYCHAIN=""
    fi
fi
if [[ -z "$IDENTITY" ]]; then
    sign_app "-" ""
fi

log "Verifying signature"
codesign --verify --deep --strict "$APP"

# Do not exit awk early: with pipefail, an early exit sends SIGPIPE to codesign.
SIGNATURE="$(codesign --display --verbose=2 "$APP" 2>&1 | awk -F= '
    /^Authority=/ { if (authority == "") authority = $2 }
    /^Signature=adhoc/ { adhoc = 1 }
    END {
        if (authority != "") print authority
        else if (adhoc) print "ad-hoc"
        else print "unknown"
    }
')"

echo
echo "Built $APP"
echo "  Bundle ID: $BUNDLE_ID"
echo "  Version:   $VERSION ($BUILD_NUMBER)"
echo "  Signature: $SIGNATURE"
echo "  Run:       open \"$APP\""
