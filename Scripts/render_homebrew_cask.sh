#!/usr/bin/env bash
set -euo pipefail

# Render a Homebrew Cask definition (`interviewmate.rb`) for a GitHub Release `.zip`.
# Usage:
#   ./Scripts/render_homebrew_cask.sh --version 0.0.4 --sha256 <64-hex> [--repo owner/name] [--output dist/interviewmate.rb]

VERSION=""
SHA256=""
REPO="InterViewMate-agy/InterviewMate"
HOMEPAGE="https://interviewmate-agy.github.io/InterviewMate/"
OUTPUT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      [[ $# -ge 2 ]] || { echo "Error: --version requires a value." >&2; exit 1; }
      VERSION="${2#v}"
      shift 2
      ;;
    --sha256)
      [[ $# -ge 2 ]] || { echo "Error: --sha256 requires a value." >&2; exit 1; }
      SHA256="$2"
      shift 2
      ;;
    --repo)
      [[ $# -ge 2 ]] || { echo "Error: --repo requires a value." >&2; exit 1; }
      REPO="$2"
      shift 2
      ;;
    --homepage)
      [[ $# -ge 2 ]] || { echo "Error: --homepage requires a value." >&2; exit 1; }
      HOMEPAGE="$2"
      shift 2
      ;;
    --output)
      [[ $# -ge 2 ]] || { echo "Error: --output requires a value." >&2; exit 1; }
      OUTPUT="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 --version <X.Y.Z> --sha256 <64-hex> [--repo <owner/repo>] [--homepage <url>] [--output <path>]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

if [[ ! "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.]+)?$ ]]; then
  echo "Error: invalid --version '${VERSION}' (expected semantic version like 0.0.4)." >&2
  exit 1
fi

SHA256_LOWER="$(printf '%s' "${SHA256}" | tr '[:upper:]' '[:lower:]')"
if [[ ! "${SHA256_LOWER}" =~ ^[0-9a-f]{64}$ ]]; then
  echo "Error: invalid --sha256 '${SHA256}' (expected 64 lowercase hex characters)." >&2
  exit 1
fi

if [[ ! "${REPO}" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
  echo "Error: invalid --repo '${REPO}' (expected owner/name)." >&2
  exit 1
fi

HOMEPAGE_RE='^https://[A-Za-z0-9._~:/?#=@+%&-]+$'
if [[ ! "${HOMEPAGE}" =~ ${HOMEPAGE_RE} ]]; then
  echo "Error: invalid --homepage '${HOMEPAGE}' (expected https:// URL)." >&2
  exit 1
fi

render_cask() {
  cat <<EOF
cask "interviewmate" do
  version "${VERSION}"
  sha256 "${SHA256_LOWER}"

  url "https://github.com/${REPO}/releases/download/v#{version}/InterviewMate-v#{version}-macos-arm64.zip",
      verified: "github.com/${REPO}/"
  name "InterviewMate"
  desc "Ambient stealth Gemini 4+ interview copilot for macOS"
  homepage "${HOMEPAGE}"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "InterviewMate.app"

  caveats <<~EOS
    InterviewMate is ad-hoc signed. Clear Gatekeeper quarantine once before launching:
      xattr -dr com.apple.quarantine /Applications/InterviewMate.app
  EOS

  zap trash: [
    "~/Library/Application Support/InterviewMate",
    "~/Library/Preferences/com.interviewmate.app.plist",
  ]
end
EOF
}

if [[ -n "${OUTPUT}" ]]; then
  if [[ -d "${OUTPUT}" ]]; then
    echo "Error: --output '${OUTPUT}' is an existing directory." >&2
    exit 1
  fi
  mkdir -p "$(dirname "${OUTPUT}")"
  render_cask > "${OUTPUT}"
  echo "Rendered Homebrew Cask -> ${OUTPUT}"
else
  render_cask
fi
