#!/usr/bin/env bash
set -euo pipefail

usage() {
    echo "Usage: $(basename "$0") [debug|release]" >&2
    exit 1
}

if [[ $# -gt 1 ]]; then
    usage
fi

CONFIGURATION="${1:-debug}"
case "${CONFIGURATION}" in
    debug|release)
        ;;
    *)
        echo "Error: invalid configuration '${CONFIGURATION}' (expected 'debug' or 'release')." >&2
        usage
        ;;
esac

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="InterviewMate"
BUILD_DIR="${ROOT_DIR}/build"
APP_DIR="${BUILD_DIR}/${APP_NAME}.app"
APP_TMP="${APP_DIR}.new.$$"
APP_OLD="${APP_DIR}.old.$$"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
STAGE_DIR="$(mktemp -d "${TMP_BASE}/interviewmate-bundle.XXXXXX")"

cleanup() {
    rm -rf "${STAGE_DIR}" "${APP_TMP}"
}
trap cleanup EXIT INT TERM

STAGE_APP="${STAGE_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${STAGE_APP}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"

cd "${ROOT_DIR}"

SWIFT_FLAGS=(-c "${CONFIGURATION}")
if [[ -n "${SWIFT_ARCH:-}" ]]; then
    case "${SWIFT_ARCH}" in
        arm64|x86_64)
            SWIFT_FLAGS+=(--arch "${SWIFT_ARCH}")
            ;;
        *)
            echo "Error: invalid SWIFT_ARCH '${SWIFT_ARCH}' (expected 'arm64' or 'x86_64')." >&2
            exit 1
            ;;
    esac
fi
if [[ "${SWIFTPM_DISABLE_SANDBOX:-0}" == "1" ]]; then
    SWIFT_FLAGS+=(--disable-sandbox)
fi
if [[ -n "${SWIFT_SCRATCH_PATH:-}" ]]; then
    SWIFT_FLAGS+=(--scratch-path "${SWIFT_SCRATCH_PATH}")
fi

echo "Building ${APP_NAME} (${CONFIGURATION})..."
swift build "${SWIFT_FLAGS[@]}"

BIN_DIR="$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"
EXECUTABLE_SRC="${BIN_DIR}/${APP_NAME}"
if [[ ! -x "${EXECUTABLE_SRC}" ]]; then
    EXECUTABLE_SRC="${BIN_DIR}/InterviewMateApp"
fi

if [[ ! -x "${EXECUTABLE_SRC}" ]]; then
    echo "Error: compiled executable not found in ${BIN_DIR}" >&2
    exit 1
fi

echo "Staging ${APP_NAME}.app in ${STAGE_DIR}..."
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp -X "${EXECUTABLE_SRC}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"
cp -X "${ROOT_DIR}/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"
printf 'APPL????' > "${CONTENTS_DIR}/PkgInfo"

# Copy app icon explicitly if present
if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    cp -X "${ROOT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi

# Copy any additional non-Info.plist / non-AppIcon resources
if [[ -d "${ROOT_DIR}/Resources" ]]; then
    for item in "${ROOT_DIR}/Resources"/*; do
        [[ -e "${item}" ]] || continue
        base="$(basename "${item}")"
        if [[ "${base}" != "Info.plist" && "${base}" != "AppIcon.icns" ]]; then
            cp -RX "${item}" "${RESOURCES_DIR}/"
        fi
    done
fi

# Copy SwiftPM resource bundles if present
for bundle in "${BIN_DIR}"/*.bundle; do
    [[ -e "${bundle}" ]] || continue
    cp -RX "${bundle}" "${RESOURCES_DIR}/"
done

echo "Clearing extended attributes and code signing inside-out (identity: ${CODESIGN_IDENTITY})..."
xattr -cr "${STAGE_APP}"

# Sign nested frameworks, dylibs, and resource bundles inside-out before signing the top-level .app
if [[ -d "${FRAMEWORKS_DIR}" ]]; then
    for nested in "${FRAMEWORKS_DIR}"/*.framework "${FRAMEWORKS_DIR}"/*.dylib; do
        [[ -e "${nested}" ]] || continue
        codesign --force --sign "${CODESIGN_IDENTITY}" "${nested}"
    done
fi

for nested in "${RESOURCES_DIR}"/*.bundle "${RESOURCES_DIR}"/*.framework "${RESOURCES_DIR}"/*.dylib; do
    [[ -e "${nested}" ]] || continue
    codesign --force --sign "${CODESIGN_IDENTITY}" "${nested}"
done

codesign --force --sign "${CODESIGN_IDENTITY}" "${STAGE_APP}"
codesign --verify --deep --strict "${STAGE_APP}"

echo "Installing signed bundle atomically to ${APP_DIR}..."
mkdir -p "${BUILD_DIR}"
rm -rf "${APP_TMP}" "${APP_OLD}"
ditto --norsrc "${STAGE_APP}" "${APP_TMP}"

if [[ -e "${APP_DIR}" ]]; then
    mv "${APP_DIR}" "${APP_OLD}"
    if ! mv "${APP_TMP}" "${APP_DIR}"; then
        mv "${APP_OLD}" "${APP_DIR}" || true
        echo "Error: failed to swap new app bundle into ${APP_DIR}" >&2
        exit 1
    fi
    rm -rf "${APP_OLD}"
else
    mv "${APP_TMP}" "${APP_DIR}"
fi

echo "Bundled successfully: ${APP_DIR}"
