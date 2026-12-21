#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat >&2 <<EOF
Usage: $(basename "$0") [debug|release] [--skip-build] [--output <path.pkg>]

Builds a non-relocatable macOS arm64 distribution installer (.pkg) that installs
InterviewMate.app into /Applications/InterviewMate.app.

Environment variables:
  CODESIGN_IDENTITY         App code signing identity (default: "-")
  INSTALLER_SIGN_IDENTITY   Optional Developer ID Installer identity for productbuild
  SWIFT_SCRATCH_PATH        Optional SwiftPM scratch path forwarded to bundle_app.sh
  SWIFTPM_DISABLE_SANDBOX   Set to 1 to pass --disable-sandbox to swift build
EOF
    exit 1
}

CONFIGURATION="release"
CONFIG_SET=0
SKIP_BUILD=0
OUTPUT_PKG=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        debug|release)
            if [[ "${CONFIG_SET}" == "1" ]]; then
                echo "Error: build configuration specified more than once." >&2
                usage
            fi
            CONFIGURATION="$1"
            CONFIG_SET=1
            shift
            ;;
        --skip-build)
            SKIP_BUILD=1
            shift
            ;;
        --output)
            if [[ $# -lt 2 || -z "$2" ]]; then
                echo "Error: --output requires a path argument." >&2
                usage
            fi
            OUTPUT_PKG="$2"
            shift 2
            ;;
        -h|--help)
            usage
            ;;
        *)
            echo "Error: unknown argument '$1'." >&2
            usage
            ;;
    esac
done

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="InterviewMate"
APP_BUNDLE="${ROOT_DIR}/build/${APP_NAME}.app"
INSTALLER_SIGN_IDENTITY="${INSTALLER_SIGN_IDENTITY:-}"

if [[ "${SKIP_BUILD}" == "0" ]]; then
    "${ROOT_DIR}/Scripts/bundle_app.sh" "${CONFIGURATION}"
fi

if [[ ! -d "${APP_BUNDLE}" ]]; then
    echo "Error: app bundle not found at ${APP_BUNDLE}. Run ./Scripts/bundle_app.sh ${CONFIGURATION} first." >&2
    exit 1
fi

INFO_PLIST="${APP_BUNDLE}/Contents/Info.plist"
if [[ ! -f "${INFO_PLIST}" ]]; then
    echo "Error: missing Info.plist inside ${APP_BUNDLE}." >&2
    exit 1
fi

VERSION="$(plutil -extract CFBundleShortVersionString raw "${INFO_PLIST}")"
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "${INFO_PLIST}")"
MIN_MACOS="$(plutil -extract LSMinimumSystemVersion raw "${INFO_PLIST}" 2>/dev/null || true)"
MIN_MACOS="${MIN_MACOS:-14.0}"

if [[ -z "${VERSION}" || -z "${BUNDLE_ID}" ]]; then
    echo "Error: Info.plist is missing CFBundleShortVersionString or CFBundleIdentifier." >&2
    exit 1
fi
if [[ ! "${VERSION}" =~ ^[0-9A-Za-z._-]+$ ]]; then
    echo "Error: unsafe CFBundleShortVersionString '${VERSION}'." >&2
    exit 1
fi
if [[ ! "${BUNDLE_ID}" =~ ^[0-9A-Za-z._-]+$ ]]; then
    echo "Error: unsafe CFBundleIdentifier '${BUNDLE_ID}'." >&2
    exit 1
fi
if [[ ! "${MIN_MACOS}" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
    echo "Error: invalid LSMinimumSystemVersion '${MIN_MACOS}'." >&2
    exit 1
fi

if [[ -z "${OUTPUT_PKG}" ]]; then
    OUTPUT_PKG="${ROOT_DIR}/dist/${APP_NAME}-v${VERSION}-macos-arm64.pkg"
elif [[ "${OUTPUT_PKG}" != /* ]]; then
    OUTPUT_PKG="${PWD}/${OUTPUT_PKG}"
fi

if [[ "${OUTPUT_PKG}" == */ || -d "${OUTPUT_PKG}" ]]; then
    echo "Error: --output must be a .pkg file path, not a directory ('${OUTPUT_PKG}')." >&2
    exit 1
fi

OUTPUT_DIR="$(dirname "${OUTPUT_PKG}")"
TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
WORK_DIR="$(mktemp -d "${TMP_BASE}/interviewmate-pkg.XXXXXX")"
TMP_DEST=""

cleanup() {
    rm -rf "${WORK_DIR}"
    if [[ -n "${TMP_DEST:-}" ]]; then
        rm -f "${TMP_DEST}"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

PAYLOAD_DIR="${WORK_DIR}/payload"
PKG_STAGE_DIR="${WORK_DIR}/stage"
VERIFY_DIR="${WORK_DIR}/verify"
COMPONENT_PLIST="${WORK_DIR}/components.plist"
COMPONENT_PKG_NAME="${APP_NAME}-component.pkg"
COMPONENT_PKG="${PKG_STAGE_DIR}/${COMPONENT_PKG_NAME}"
DIST_XML="${WORK_DIR}/Distribution.xml"
STAGED_OUTPUT_PKG="${WORK_DIR}/product.pkg"

mkdir -p "${PAYLOAD_DIR}" "${PKG_STAGE_DIR}"

echo "Staging clean ${APP_NAME}.app (${VERSION}) payload in ${WORK_DIR}..."
ditto --norsrc "${APP_BUNDLE}" "${PAYLOAD_DIR}/${APP_NAME}.app"
xattr -cr "${PAYLOAD_DIR}/${APP_NAME}.app"
plutil -lint "${PAYLOAD_DIR}/${APP_NAME}.app/Contents/Info.plist" >/dev/null
codesign --verify --deep --strict "${PAYLOAD_DIR}/${APP_NAME}.app"

echo "Generating non-relocatable component plist..."
pkgbuild --analyze --root "${PAYLOAD_DIR}" "${COMPONENT_PLIST}" >/dev/null
plutil -replace 0.BundleIsRelocatable -bool false "${COMPONENT_PLIST}"

echo "Building component package (${BUNDLE_ID}.pkg, v${VERSION})..."
pkgbuild \
    --root "${PAYLOAD_DIR}" \
    --component-plist "${COMPONENT_PLIST}" \
    --identifier "${BUNDLE_ID}.pkg" \
    --version "${VERSION}" \
    --install-location "/Applications" \
    --ownership recommended \
    "${COMPONENT_PKG}"

cat > "${DIST_XML}" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>${APP_NAME} ${VERSION}</title>
    <organization>${BUNDLE_ID}</organization>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <options customize="never" require-scripts="false" hostArchitectures="arm64" rootVolumeOnly="true"/>
    <volume-check>
        <allowed-os-versions>
            <os-version min="${MIN_MACOS}"/>
        </allowed-os-versions>
    </volume-check>
    <choices-outline>
        <line choice="default">
            <line choice="${BUNDLE_ID}.choice"/>
        </line>
    </choices-outline>
    <choice id="default"/>
    <choice id="${BUNDLE_ID}.choice" visible="false">
        <pkg-ref id="${BUNDLE_ID}.pkg"/>
    </choice>
    <pkg-ref id="${BUNDLE_ID}.pkg" version="${VERSION}" onConclusion="none">${COMPONENT_PKG_NAME}</pkg-ref>
</installer-gui-script>
EOF

PRODUCTBUILD_ARGS=(
    --distribution "${DIST_XML}"
    --package-path "${PKG_STAGE_DIR}"
)
if [[ -n "${INSTALLER_SIGN_IDENTITY}" ]]; then
    echo "Building signed distribution installer (identity: ${INSTALLER_SIGN_IDENTITY})..."
    PRODUCTBUILD_ARGS+=(--sign "${INSTALLER_SIGN_IDENTITY}")
else
    echo "Building distribution installer (.pkg)..."
fi

productbuild "${PRODUCTBUILD_ARGS[@]}" "${STAGED_OUTPUT_PKG}"

echo "Verifying expanded installer payload and embedded code signature..."
pkgutil --expand-full "${STAGED_OUTPUT_PKG}" "${VERIFY_DIR}"
EXPANDED_APP="${VERIFY_DIR}/${COMPONENT_PKG_NAME}/Payload/${APP_NAME}.app"
if [[ ! -x "${EXPANDED_APP}/Contents/MacOS/${APP_NAME}" ]]; then
    echo "Error: expanded .pkg is missing ${APP_NAME}.app executable." >&2
    exit 1
fi
if [[ ! -f "${EXPANDED_APP}/Contents/Resources/AppIcon.icns" ]]; then
    echo "Error: expanded .pkg is missing AppIcon.icns." >&2
    exit 1
fi
plutil -lint "${EXPANDED_APP}/Contents/Info.plist" >/dev/null
codesign --verify --deep --strict "${EXPANDED_APP}"

mkdir -p "${OUTPUT_DIR}"
TMP_DEST="${OUTPUT_PKG}.new.$$"
cp -X "${STAGED_OUTPUT_PKG}" "${TMP_DEST}"
mv -f "${TMP_DEST}" "${OUTPUT_PKG}"
TMP_DEST=""

echo "Packaged installer successfully: ${OUTPUT_PKG}"
ls -lh "${OUTPUT_PKG}"
