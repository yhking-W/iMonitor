#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="iMonitor"
APP_BUNDLE="${SCRIPT_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
MODULE_CACHE="/tmp/imonitor-swift-module-cache"
TMP_BUILD_DIR="/tmp/imonitor-build-tmp"

echo "Cleaning previous bundle..."
rm -rf "${APP_BUNDLE}" "${SCRIPT_DIR}/.build_tmp"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}" "${MODULE_CACHE}" "${TMP_BUILD_DIR}"

export TMPDIR="${TMP_BUILD_DIR}"
export CLANG_MODULE_CACHE_PATH="${MODULE_CACHE}"

echo "Compiling Swift sources..."
swiftc \
    -O \
    -parse-as-library \
    -swift-version 6 \
    -module-cache-path "${MODULE_CACHE}" \
    -framework AppKit \
    -framework QuartzCore \
    -framework ServiceManagement \
    -framework CryptoKit \
    -framework Foundation \
    "${SCRIPT_DIR}/Sources/NetworkMonitor.swift" \
    "${SCRIPT_DIR}/Sources/SystemMonitor.swift" \
    "${SCRIPT_DIR}/Sources/LaunchAtLogin.swift" \
    "${SCRIPT_DIR}/Sources/StatusBarMonitorView.swift" \
    "${SCRIPT_DIR}/Sources/TopProcessesPanel.swift" \
    "${SCRIPT_DIR}/Sources/UpdateManager.swift" \
    "${SCRIPT_DIR}/Sources/UpdatePanel.swift" \
    "${SCRIPT_DIR}/Sources/AboutPanel.swift" \
    "${SCRIPT_DIR}/Sources/PreferencesStore.swift" \
    "${SCRIPT_DIR}/Sources/AppDelegate.swift" \
    "${SCRIPT_DIR}/Sources/iMonitorApp.swift" \
    -o "${MACOS_DIR}/${APP_NAME}"

echo "Generating AppIcon.icns..."
swift -module-cache-path "${MODULE_CACHE}" "${SCRIPT_DIR}/scripts/generate_icon.swift" "${RESOURCES_DIR}/AppIcon.icns"

echo "Copying Info.plist..."
cp "${SCRIPT_DIR}/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"

echo "Signing app bundle (ad-hoc)..."
codesign --force --deep --sign - "${APP_BUNDLE}"

touch "${APP_BUNDLE}"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "${APP_BUNDLE}" >/dev/null 2>&1 || true

echo "Build complete: ${APP_BUNDLE}"
