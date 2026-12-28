#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/Sidebrief.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

echo "=== Packaging Sidebrief.app Bundle ==="

# 1. Compile in Release mode
echo "--> Building SidebriefApp in Release mode..."
cd "$ROOT_DIR"
swift build -c release --product SidebriefApp

BIN_PATH="$(swift build -c release --show-bin-path)"
EXECUTABLE="$BIN_PATH/SidebriefApp"

if [ ! -f "$EXECUTABLE" ]; then
    echo "Error: Executable not found at $EXECUTABLE"
    exit 1
fi

# 2. Setup App Bundle Structure
echo "--> Creating bundle directory structure at $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR"
mkdir -p "$RESOURCES_DIR"

# 3. Copy Binary & Resources
cp "$EXECUTABLE" "$MACOS_DIR/SidebriefApp"
chmod +x "$MACOS_DIR/SidebriefApp"
# Debug symbols name the folders of the Mac that built the app.
strip -S -x "$MACOS_DIR/SidebriefApp"

if [ -f "$ROOT_DIR/macOS/Resources/AppIcon.icns" ]; then
    echo "--> Installing AppIcon.icns..."
    cp "$ROOT_DIR/macOS/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

# 4. Generate Info.plist
cat << 'EOF' > "$CONTENTS/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIdentifier</key>
    <string>com.sidebrief.macos</string>
    <key>CFBundleName</key>
    <string>Sidebrief</string>
    <key>CFBundleDisplayName</key>
    <string>Sidebrief</string>
    <key>CFBundleExecutable</key>
    <string>SidebriefApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleVersion</key>
    <string>1.1.0</string>
    <key>CFBundleShortVersionString</key>
    <string>1.1.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Sidebrief records your side of a meeting. Recordings are encrypted on this Mac.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Sidebrief can write down what is said with Apple's speech recognition.</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Sidebrief records the Mac's sound so that it can write down what the other people in a call say.</string>
    <key>NSCalendarsUsageDescription</key>
    <string>Sidebrief shows your next meetings so that you can start recording them with one click.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>Sidebrief shows your next meetings so that you can start recording them with one click.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>com.sidebrief.macos</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>sidebrief</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

# 5. Codesign with Persistent Code Signing Identity and Entitlements
if [ -n "${SIDEBRIEF_RELEASE_IDENTITY:-}" ]; then
    # A build for other people. Apple only notarizes a hardened runtime with a secure timestamp.
    echo "--> Signing for release with: '$SIDEBRIEF_RELEASE_IDENTITY'..."
    xattr -cr "$APP_BUNDLE"
    codesign --force --options runtime --timestamp --sign "$SIDEBRIEF_RELEASE_IDENTITY" \
        --entitlements "$ROOT_DIR/Sidebrief.entitlements" "$APP_BUNDLE"
    codesign --verify --strict --verbose=2 "$APP_BUNDLE"
elif command -v codesign &> /dev/null; then
    SIGN_IDENTITY="Sidebrief Development"

    # Check if a valid codesigning identity exists
    if ! security find-identity -p codesigning -v | grep -q "\"$SIGN_IDENTITY\""; then
        # Check if another valid developer identity exists
        DEV_ID=$(security find-identity -p codesigning -v | grep -o '\"[^\"]*\"' | head -n 1 | tr -d '\"' || true)
        if [ -n "$DEV_ID" ]; then
            SIGN_IDENTITY="$DEV_ID"
        else
            echo "--> Creating local persistent 'Sidebrief Development' certificate for stable TCC permissions..."
            CERT_CONF=$(mktemp /tmp/sidebrief_cert_conf.XXXXXX)
            cat << 'EOF_CONF' > "$CERT_CONF"
[ req ]
default_bits        = 2048
default_md          = sha256
distinguished_name  = req_distinguished_name
prompt              = no
x509_extensions     = v3_codesign

[ req_distinguished_name ]
CN = Sidebrief Development

[ v3_codesign ]
keyUsage            = critical, digitalSignature
extendedKeyUsage    = critical, codeSigning
EOF_CONF
            KEY_FILE=$(mktemp /tmp/sidebrief_key.XXXXXX)
            CERT_FILE=$(mktemp /tmp/sidebrief_cert.XXXXXX)
            P12_FILE=$(mktemp /tmp/sidebrief_p12.XXXXXX)
            openssl req -x509 -new -nodes -keyout "$KEY_FILE" -out "$CERT_FILE" -days 3650 -config "$CERT_CONF" 2>/dev/null
            openssl pkcs12 -export -legacy -out "$P12_FILE" -inkey "$KEY_FILE" -in "$CERT_FILE" -passout pass:sidebrief 2>/dev/null
            security import "$P12_FILE" -k ~/Library/Keychains/login.keychain-db -P sidebrief -T /usr/bin/codesign 2>/dev/null || true
            security add-trusted-cert -r trustRoot -p codeSign "$CERT_FILE" 2>/dev/null || true
            rm -f "$CERT_CONF" "$KEY_FILE" "$CERT_FILE" "$P12_FILE"
        fi
    fi

    echo "--> Signing bundle with identity: '$SIGN_IDENTITY' and entitlements..."
    codesign --force --deep --sign "$SIGN_IDENTITY" --entitlements "$ROOT_DIR/Sidebrief.entitlements" "$APP_BUNDLE" || {
        echo "--> Fallback: Signing ad-hoc..."
        codesign --force --deep --sign - --entitlements "$ROOT_DIR/Sidebrief.entitlements" "$APP_BUNDLE"
    }

    # Clear quarantine and provenance attributes
    xattr -cr "$APP_BUNDLE" 2>/dev/null || true

    echo "--> Codesign verified:"
    codesign --verify --verbose "$APP_BUNDLE"
    codesign -d -r- "$APP_BUNDLE"
fi

if [ "${1:-}" != "--install" ]; then
    echo "=== Package complete: $APP_BUNDLE ==="
    exit 0
fi

# 6. Replace the installed copy. The app is asked to quit, never killed.
INSTALLED="/Applications/Sidebrief.app"
if pgrep -x SidebriefApp > /dev/null; then
    osascript -e 'tell application id "com.sidebrief.macos" to quit' || true
    for _ in $(seq 1 30); do pgrep -x SidebriefApp > /dev/null || break; sleep 1; done
    if pgrep -x SidebriefApp > /dev/null; then
        echo "Error: Sidebrief is still running. Quit it, then run this again."
        exit 1
    fi
fi
rm -rf "$INSTALLED"
cp -R "$APP_BUNDLE" "$INSTALLED"
echo "=== Installed: $INSTALLED ==="
