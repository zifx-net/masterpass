#!/usr/bin/env bash
# ==============================================================================
# build-and-hash.sh — MasterPass Reproducible Build, Signature Stripping &
#                     Main Mach-O SHA-256 Verification Script
#
# Usage:
#   1) Build reproducibly from source and compute the unsigned Mach-O SHA-256:
#        ./scripts/build-and-hash.sh [--channel release|beta] [--keep-injected] [--out <dir>]
#
#   2) Strip Apple's signature from an existing IPA and compute its Mach-O SHA-256:
#        ./scripts/build-and-hash.sh --verify-ipa /path/to/MasterPass.ipa
#
# Notes:
#   - Apple App Store distribution re-signs the IPA and alters _CodeSignature
#     and signature load commands, changing the raw IPA hash. This script
#     disables unstable build inputs (timestamps, local absolute paths, index
#     stores), strips code signatures and _CodeSignature directories after
#     building, and hashes only the main Mach-O binary for independent verification.
#   - Uses CODE_SIGNING_ALLOWED=NO by default so anyone can reproduce locally
#     without an Apple Developer certificate.
#   - When --channel is omitted, the script auto-detects "beta" if the checked-out
#     exact Git tag contains "-beta" or the current branch is "beta"; otherwise "release".
# ==============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="${REPO_ROOT}/masterpass.xcodeproj"
APP_NAME="masterpass"
PROVENANCE_SWIFT="${REPO_ROOT}/Packages/MasterPassKit/Sources/MPUI/Settings/BuildProvenance.swift"

VERIFY_IPA=""
KEEP_INJECTED=0
CHANNEL=""
OUT_DIR=""

usage() {
  cat <<'EOF'
Usage:
  ./scripts/build-and-hash.sh [--channel release|beta] [--keep-injected] [--out <dir>]
  ./scripts/build-and-hash.sh --verify-ipa <path/to/MasterPass.ipa>

Options:
  --channel <name>    Build channel: "release" (scheme masterpass / Release) or
                      "beta" (scheme masterpass-beta / BetaRelease).
                      Default: auto-detected from exact git tag (-beta) or branch.
  --verify-ipa <ipa>  Skip xcodebuild; extract IPA, strip signature, print Mach-O SHA-256
  --keep-injected     Keep injected HEAD commit/tag in BuildProvenance.swift after build
  --out <dir>         Fixed build output directory (default: /tmp/masterpass-repro-build[-beta])
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --channel)
      CHANNEL="${2:-}"
      shift 2
      ;;
    --verify-ipa)
      VERIFY_IPA="${2:-}"
      shift 2
      ;;
    --keep-injected)
      KEEP_INJECTED=1
      shift
      ;;
    --out)
      OUT_DIR="${2:-}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "❌ Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

# ------------------------------------------------------------------------------
# Helper: Strip signatures from a .app bundle and hash its main Mach-O binary
# ------------------------------------------------------------------------------
strip_and_hash_app() {
  local app_bundle="$1"
  local work_dir
  work_dir="$(mktemp -d /tmp/masterpass-hash.XXXXXX)"
  trap 'rm -rf "${work_dir}"' RETURN

  local copy_app="${work_dir}/$(basename "${app_bundle}")"
  cp -R "${app_bundle}" "${copy_app}"

  # Remove Apple code-signature directory, provisioning profile, and FairPlay metadata
  rm -rf "${copy_app}/_CodeSignature"
  rm -f  "${copy_app}/embedded.mobileprovision"
  rm -rf "${copy_app}/SC_Info"

  local macho="${copy_app}/${APP_NAME}"
  if [[ ! -f "${macho}" ]]; then
    # Fallback: read CFBundleExecutable from Info.plist
    local exec_name
    exec_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "${copy_app}/Info.plist" 2>/dev/null || true)"
    macho="${copy_app}/${exec_name}"
  fi

  if [[ ! -f "${macho}" ]]; then
    echo "❌ Main Mach-O binary not found in: ${copy_app}" >&2
    exit 1
  fi

  # Strip LC_CODE_SIGNATURE from the main binary and any embedded Frameworks
  codesign --remove-signature "${macho}" 2>/dev/null || true
  if [[ -d "${copy_app}/Frameworks" ]]; then
    find "${copy_app}/Frameworks" -type f -perm +111 -exec codesign --remove-signature {} \; 2>/dev/null || true
    find "${copy_app}/Frameworks" -name "_CodeSignature" -type d -exec rm -rf {} + 2>/dev/null || true
  fi

  local hash
  hash="$(shasum -a 256 "${macho}" | awk '{print $1}')"
  local size
  size="$(stat -f '%z' "${macho}")"

  echo "MACH_O_PATH=${macho}"
  echo "MACH_O_BYTES=${size}"
  echo "MACH_O_SHA256=${hash}"
}

# ------------------------------------------------------------------------------
# Mode A: Verify an existing / exported IPA directly
# ------------------------------------------------------------------------------
if [[ -n "${VERIFY_IPA}" ]]; then
  if [[ ! -f "${VERIFY_IPA}" ]]; then
    echo "❌ IPA file not found: ${VERIFY_IPA}" >&2
    exit 1
  fi
  UNZIP_DIR="$(mktemp -d /tmp/masterpass-ipa.XXXXXX)"
  trap 'rm -rf "${UNZIP_DIR}"' EXIT
  unzip -q "${VERIFY_IPA}" -d "${UNZIP_DIR}"
  APP_BUNDLE="$(find "${UNZIP_DIR}/Payload" -maxdepth 1 -name '*.app' -print -quit)"
  if [[ -z "${APP_BUNDLE}" ]]; then
    echo "❌ Payload/*.app not found in IPA" >&2
    exit 1
  fi
  echo "▶ Verifying IPA: ${VERIFY_IPA}"
  strip_and_hash_app "${APP_BUNDLE}"
  exit 0
fi

# ------------------------------------------------------------------------------
# Mode B: Reproducible build from current Git snapshot + strip + SHA-256
# ------------------------------------------------------------------------------
cd "${REPO_ROOT}"

COMMIT_SHORT="$(git rev-parse --short=12 HEAD)"
COMMIT_FULL="$(git rev-parse HEAD)"
EXACT_TAG="$(git describe --tags --exact-match 2>/dev/null || true)"
CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
MACOS_VER="$(sw_vers -productVersion) ($(sw_vers -buildVersion))"
XCODE_VER="$(xcodebuild -version | tr '\n' ' ' | sed 's/ $//')"
SWIFT_VER="$(swift --version | head -n 1)"
IOS_SDK_VER="$(xcrun --sdk iphoneos --show-sdk-version) ($(xcrun --sdk iphoneos --show-sdk-build-version))"

if [[ -z "${CHANNEL}" ]]; then
  if [[ "${EXACT_TAG}" == *"-beta"* || ( -z "${EXACT_TAG}" && "${CURRENT_BRANCH}" == "beta" ) ]]; then
    CHANNEL="beta"
  else
    CHANNEL="release"
  fi
fi

case "${CHANNEL}" in
  release)
    SCHEME="masterpass"
    CONFIGURATION="Release"
    BUNDLE_ID="net.zifx.masterpass"
    OUT_DIR="${OUT_DIR:-/tmp/masterpass-repro-build}"
    ;;
  beta)
    SCHEME="masterpass-beta"
    CONFIGURATION="BetaRelease"
    BUNDLE_ID="net.zifx.masterpass.beta"
    OUT_DIR="${OUT_DIR:-/tmp/masterpass-repro-build-beta}"
    ;;
  *)
    echo "❌ Invalid --channel: ${CHANNEL} (expected 'release' or 'beta')" >&2
    exit 1
    ;;
esac

# Back up BuildProvenance.swift and inject exact HEAD commit & tag
BACKUP_PROVENANCE="$(mktemp /tmp/masterpass-provenance.XXXXXX)"
cp "${PROVENANCE_SWIFT}" "${BACKUP_PROVENANCE}"
cleanup() {
  if [[ "${KEEP_INJECTED}" -ne 1 && -f "${BACKUP_PROVENANCE}" ]]; then
    mv "${BACKUP_PROVENANCE}" "${PROVENANCE_SWIFT}"
  else
    rm -f "${BACKUP_PROVENANCE}"
  fi
}
trap cleanup EXIT

python3 - "${PROVENANCE_SWIFT}" "${COMMIT_SHORT}" "${EXACT_TAG}" <<'PY'
import re, sys
path, commit, tag = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(path, encoding="utf-8").read()
text, n1 = re.subn(r'(static let injectedCommitHash\s*=\s*)"[^"]*"', rf'\g<1>"{commit}"', text)
if tag:
    text, n2 = re.subn(r'(static let injectedGitTag\s*=\s*)"[^"]*"', rf'\g<1>"{tag}"', text)
else:
    n2 = 1
if n1 != 1 or n2 != 1:
    sys.exit(f"Failed to inject BuildProvenance.swift (commit={n1}, tag={n2})")
open(path, "w", encoding="utf-8").write(text)
PY

# Use a clean fixed output directory to avoid incremental cache drift
rm -rf "${OUT_DIR}"
mkdir -p "${OUT_DIR}"
ARCHIVE_PATH="${OUT_DIR}/${APP_NAME}.xcarchive"
DERIVED_DATA="${OUT_DIR}/DerivedData"

# Disable non-deterministic inputs (timestamps, absolute source paths, index store)
export ZERO_AR_DATE=1
export SOURCE_DATE_EPOCH="$(git show -s --format=%ct HEAD)"

BUILD_CMD=(
  xcodebuild archive
  -project "${PROJECT}"
  -scheme "${SCHEME}"
  -configuration "${CONFIGURATION}"
  -destination "generic/platform=iOS"
  -archivePath "${ARCHIVE_PATH}"
  -derivedDataPath "${DERIVED_DATA}"
  -clonedSourcePackagesDirPath "${OUT_DIR}/SourcePackages"
  -skipPackagePluginValidation
  CODE_SIGNING_ALLOWED=NO
  CODE_SIGNING_REQUIRED=NO
  CODE_SIGN_IDENTITY=""
  COMPILER_INDEX_STORE_ENABLE=NO
  SWIFT_COMPILATION_MODE=wholemodule
  DEBUG_INFORMATION_FORMAT=dwarf-with-dsym
  "OTHER_CFLAGS=-ffile-prefix-map=${REPO_ROOT}=. -fdebug-prefix-map=${REPO_ROOT}=."
  "OTHER_SWIFT_FLAGS=-debug-prefix-map ${REPO_ROOT}=."
)

echo "▶ Starting reproducible build..."
echo "  Channel:       ${CHANNEL} (${BUNDLE_ID})"
echo "  Scheme/Config: ${SCHEME} / ${CONFIGURATION}"
echo "  Commit:        ${COMMIT_FULL} (${COMMIT_SHORT})"
echo "  Tag:           ${EXACT_TAG:-<none>}"
echo "  Out:           ${OUT_DIR}"

"${BUILD_CMD[@]}"

APP_BUNDLE="${ARCHIVE_PATH}/Products/Applications/${APP_NAME}.app"
if [[ ! -d "${APP_BUNDLE}" ]]; then
  echo "❌ Expected app bundle not found after build: ${APP_BUNDLE}" >&2
  exit 1
fi

echo ""
echo "=============================================================================="
echo " MasterPass Reproducible Build Verification Summary (GitHub Release)"
echo "=============================================================================="
echo "Channel:     ${CHANNEL} (${BUNDLE_ID})"
echo "Scheme:      ${SCHEME} (${CONFIGURATION})"
echo "Git Tag:     ${EXACT_TAG:-<untagged>}"
echo "Git Commit:  ${COMMIT_FULL} (${COMMIT_SHORT})"
echo "macOS:       ${MACOS_VER}"
echo "Xcode:       ${XCODE_VER}"
echo "Swift:       ${SWIFT_VER}"
echo "iOS SDK:     ${IOS_SDK_VER}"
echo "------------------------------------------------------------------------------"
strip_and_hash_app "${APP_BUNDLE}"
echo "=============================================================================="
