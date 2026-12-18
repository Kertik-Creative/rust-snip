#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

APP_BUNDLE="${PROJECT_DIR}/build/Mac Snip.app"
OUT_DIR="${PROJECT_DIR}/build/installers"
PKG_OUT="${OUT_DIR}/Mac Snip Installer.pkg"
SETUP_OUT="${OUT_DIR}/mac-snip-setup"

if [[ ! -d "${APP_BUNDLE}" ]]; then
    "${PROJECT_DIR}/package_app.sh"
fi

if [[ ! -d "${APP_BUNDLE}" ]]; then
    echo "Error: Mac Snip.app not found at ${APP_BUNDLE}" >&2
    exit 1
fi

mkdir -p "${OUT_DIR}"

WORK_DIR="$(mktemp -d)"
cleanup() {
    rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

# 1. Build native macOS .pkg installer
PKG_ROOT="${WORK_DIR}/pkgroot"
PKGS_DIR="${WORK_DIR}/pkgs"
COMPONENTS_PLIST="${WORK_DIR}/components.plist"
mkdir -p "${PKG_ROOT}" "${PKGS_DIR}"

ditto "${APP_BUNDLE}" "${PKG_ROOT}/Mac Snip.app"

pkgbuild --analyze --root "${PKG_ROOT}" "${COMPONENTS_PLIST}" >/dev/null
/usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "${COMPONENTS_PLIST}"

pkgbuild \
    --root "${PKG_ROOT}" \
    --component-plist "${COMPONENTS_PLIST}" \
    --identifier "com.macostools.MacSnip.pkg" \
    --version "0.1.0" \
    --install-location "/Applications" \
    "${PKGS_DIR}/MacSnipComponent.pkg"

rm -f "${PKG_OUT}"
DIST_XML="${WORK_DIR}/distribution.xml"
HOST_ARCH="$(uname -m)"
if grep -q 'hostArchitectures=' "${SCRIPT_DIR}/distribution.xml"; then
    sed "s/hostArchitectures=\"[^\"]*\"/hostArchitectures=\"${HOST_ARCH}\"/" "${SCRIPT_DIR}/distribution.xml" > "${DIST_XML}"
else
    cp "${SCRIPT_DIR}/distribution.xml" "${DIST_XML}"
fi

productbuild \
    --distribution "${DIST_XML}" \
    --resources "${SCRIPT_DIR}" \
    --package-path "${PKGS_DIR}" \
    "${PKG_OUT}"

# 2. Build standalone mac-snip-setup binary with embedded Mac Snip.app payload
APP_ZIP="${WORK_DIR}/MacSnipApp.zip"
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${APP_ZIP}"

swiftc \
    -O \
    -swift-version 5 \
    -framework AppKit \
    -Xlinker -sectcreate \
    -Xlinker __DATA \
    -Xlinker __app_zip \
    -Xlinker "${APP_ZIP}" \
    "${SCRIPT_DIR}/MacSnipSetup.swift" \
    -o "${SETUP_OUT}"

chmod 755 "${SETUP_OUT}"
codesign --force --sign - "${SETUP_OUT}"
codesign --verify --strict "${SETUP_OUT}"

echo "Built .pkg installer: ${PKG_OUT}"
echo "Built standalone setup: ${SETUP_OUT}"
