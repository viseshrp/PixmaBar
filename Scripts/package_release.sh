#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

RAW_VERSION="${PIXMABAR_VERSION:-1.0.0}"
TAG="v${RAW_VERSION#v}"
UNIVERSAL="${PIXMABAR_UNIVERSAL:-0}"
ARCH_LABEL="macOS-$(uname -m)"
if [[ "${UNIVERSAL}" == "1" ]]; then
    ARCH_LABEL="macOS-universal"
fi

export PIXMABAR_VERSION="${RAW_VERSION#v}"
export PIXMABAR_BUILD="${PIXMABAR_BUILD:-1}"
export PIXMABAR_CONFIG="${PIXMABAR_CONFIG:-release}"

chmod +x Scripts/package_app.sh
./Scripts/package_app.sh

RELEASE_DIR="dist/release"
STAGE_DMG="dist/dmg-stage"
rm -rf "${RELEASE_DIR}" "${STAGE_DMG}"
mkdir -p "${RELEASE_DIR}" "${STAGE_DMG}"

ZIP_NAME="PixmaBar-${TAG}-${ARCH_LABEL}.zip"
DMG_NAME="PixmaBar-${TAG}-${ARCH_LABEL}.dmg"
CLI_TAR_NAME="pixmabar-cli-${TAG}-${ARCH_LABEL}.tar.gz"

echo "==> Creating ${ZIP_NAME} (preserving macOS signatures & metadata)..."
ditto -c -k --sequesterRsrc --keepParent "dist/PixmaBar.app" "${RELEASE_DIR}/${ZIP_NAME}"

echo "==> Creating ${DMG_NAME} (drag-to-Applications installer)..."
ditto "dist/PixmaBar.app" "${STAGE_DMG}/PixmaBar.app"
ln -s /Applications "${STAGE_DMG}/Applications"
hdiutil create \
    -volname "PixmaBar ${TAG}" \
    -srcfolder "${STAGE_DMG}" \
    -ov \
    -format UDZO \
    "${RELEASE_DIR}/${DMG_NAME}"
rm -rf "${STAGE_DMG}"

echo "==> Creating ${CLI_TAR_NAME}..."
tar -czf "${RELEASE_DIR}/${CLI_TAR_NAME}" -C dist pixmabar

echo "==> Computing SHA256SUMS.txt..."
(
    cd "${RELEASE_DIR}"
    shasum -a 256 "${DMG_NAME}" "${ZIP_NAME}" "${CLI_TAR_NAME}" > SHA256SUMS.txt
    shasum -a 256 -c SHA256SUMS.txt
)

echo "==> Release artifacts ready in ${RELEASE_DIR}:"
ls -lh "${RELEASE_DIR}"
