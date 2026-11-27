#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

CONFIG="${PIXMABAR_CONFIG:-release}"
SIGNING="${PIXMABAR_SIGNING:-adhoc}"
SIGNING_IDENTITY="${PIXMABAR_SIGNING_IDENTITY:-}"
RAW_VERSION="${PIXMABAR_VERSION:-1.0.0}"
VERSION="${RAW_VERSION#v}"
BUILD_NUMBER="${PIXMABAR_BUILD:-1}"
UNIVERSAL="${PIXMABAR_UNIVERSAL:-0}"
APP_NAME="PixmaBar"
APP_BUNDLE="dist/${APP_NAME}.app"

mkdir -p dist

if [[ "${UNIVERSAL}" == "1" ]]; then
    echo "==> Building ${APP_NAME} (${CONFIG}, universal arm64+x86_64, v${VERSION} build ${BUILD_NUMBER})..."
    swift build -c "${CONFIG}" --triple arm64-apple-macosx --product PixmaBar
    swift build -c "${CONFIG}" --triple arm64-apple-macosx --product PixmaBarCLI
    swift build -c "${CONFIG}" --triple x86_64-apple-macosx --product PixmaBar
    swift build -c "${CONFIG}" --triple x86_64-apple-macosx --product PixmaBarCLI

    ARM_BIN_DIR="$(swift build -c "${CONFIG}" --triple arm64-apple-macosx --show-bin-path)"
    X64_BIN_DIR="$(swift build -c "${CONFIG}" --triple x86_64-apple-macosx --show-bin-path)"

    BIN_PATH="dist/.PixmaBar-universal"
    CLI_PATH="dist/.PixmaBarCLI-universal"
    lipo -create "${ARM_BIN_DIR}/PixmaBar" "${X64_BIN_DIR}/PixmaBar" -output "${BIN_PATH}"
    lipo -create "${ARM_BIN_DIR}/PixmaBarCLI" "${X64_BIN_DIR}/PixmaBarCLI" -output "${CLI_PATH}"
else
    echo "==> Building ${APP_NAME} (${CONFIG}, native $(uname -m), v${VERSION} build ${BUILD_NUMBER})..."
    swift build -c "${CONFIG}" --product PixmaBar
    swift build -c "${CONFIG}" --product PixmaBarCLI

    BIN_DIR="$(swift build -c "${CONFIG}" --show-bin-path)"
    BIN_PATH="${BIN_DIR}/PixmaBar"
    CLI_PATH="${BIN_DIR}/PixmaBarCLI"
fi

# Guard against case-insensitive APFS binary collision: verify GUI binary links AppKit
if ! otool -L "${BIN_PATH}" | grep -q "AppKit.framework"; then
    echo "ERROR: ${BIN_PATH} does not link AppKit — refusing to package!" >&2
    exit 1
fi

if [[ "${UNIVERSAL}" == "1" ]]; then
    echo "==> Verifying universal slices (arm64 + x86_64)..."
    lipo -info "${BIN_PATH}" | grep -q "arm64" && lipo -info "${BIN_PATH}" | grep -q "x86_64"
    lipo -info "${CLI_PATH}" | grep -q "arm64" && lipo -info "${CLI_PATH}" | grep -q "x86_64"
fi

echo "==> Generating macOS .icns icon..."
swift Scripts/generate_icon.swift dist/AppIcon.iconset
iconutil -c icns dist/AppIcon.iconset -o dist/AppIcon.icns
rm -rf dist/AppIcon.iconset

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "${CLI_PATH}" "dist/pixmabar"
rm -f dist/.PixmaBar-universal dist/.PixmaBarCLI-universal
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}" "dist/pixmabar"
cp "dist/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

cat > "${APP_BUNDLE}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>PixmaBar</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.pixmabar.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>PixmaBar</string>
    <key>CFBundleDisplayName</key>
    <string>PixmaBar</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>PixmaBar discovers and communicates with your Canon MX490 printer and scanner on the local network via Bonjour, IPP, WSD, and BJNP.</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_ipp._tcp</string>
        <string>_ipps._tcp</string>
        <string>_printer._tcp</string>
        <string>_scanner._tcp</string>
        <string>_canon-bjnp1._tcp</string>
        <string>_privet._tcp</string>
        <string>_http._tcp</string>
    </array>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
</dict>
</plist>
PLIST

plutil -lint "${APP_BUNDLE}/Contents/Info.plist"

if [[ -n "${SIGNING_IDENTITY}" ]]; then
    echo "==> Signing with identity: ${SIGNING_IDENTITY}..."
    codesign --force --deep --options runtime --timestamp --sign "${SIGNING_IDENTITY}" "${APP_BUNDLE}"
    codesign --force --options runtime --timestamp --sign "${SIGNING_IDENTITY}" "dist/pixmabar"
elif [[ "${SIGNING}" == "adhoc" ]]; then
    echo "==> Applying ad-hoc code signature..."
    codesign --force --deep --sign - "${APP_BUNDLE}"
    codesign --force --sign - "dist/pixmabar"
fi

echo "==> Verifying code signature..."
codesign --verify --deep --strict "${APP_BUNDLE}"
codesign --verify --strict "dist/pixmabar"

echo "==> Packaged ${APP_BUNDLE} and dist/pixmabar successfully!"
