#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="iMonitor"
APP_BUNDLE="${PROJECT_DIR}/${APP_NAME}.app"
DIST_DIR="${PROJECT_DIR}/dist"
VERSION="${1:-1.1.0}"
ARCH="$(uname -m)"

ZIP_PATH="${DIST_DIR}/${APP_NAME}-v${VERSION}-${ARCH}.zip"
DMG_PATH="${DIST_DIR}/${APP_NAME}-v${VERSION}-${ARCH}.dmg"
STAGING_DIR="/tmp/imonitor-dmg-staging"

if [[ ! -d "${APP_BUNDLE}" ]]; then
    echo "App bundle not found; running build.sh first..."
    "${PROJECT_DIR}/build.sh"
fi

mkdir -p "${DIST_DIR}"
rm -f "${ZIP_PATH}" "${DMG_PATH}"

echo "Creating ZIP archive: ${ZIP_PATH}"
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"

echo "Preparing DMG staging directory..."
rm -rf "${STAGING_DIR}"
mkdir -p "${STAGING_DIR}"
ditto "${APP_BUNDLE}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

echo "Creating compressed DMG image: ${DMG_PATH}"
hdiutil create \
    -volname "${APP_NAME}" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "${DMG_PATH}"

rm -rf "${STAGING_DIR}"

echo "Verifying DMG integrity..."
hdiutil verify "${DMG_PATH}"

echo "Release artifacts ready:"
ls -lh "${ZIP_PATH}" "${DMG_PATH}"
shasum -a 256 "${ZIP_PATH}" "${DMG_PATH}"
