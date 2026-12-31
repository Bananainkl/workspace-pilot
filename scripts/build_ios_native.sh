#!/usr/bin/env bash
set -euo pipefail

# Workspace Pilot iOS / iPadOS 27 Native SwiftUI Archive, Signed IPA Export & TestFlight Upload
# Usage:
#   ./scripts/build_ios_native.sh --ota          Export signed Development/Ad-Hoc IPA for OTA
#   ./scripts/build_ios_native.sh --testflight   Export App Store IPA and upload to TestFlight
#   ./scripts/build_ios_native.sh --all          Run both OTA IPA export and TestFlight upload

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
IOS_DIR="${PROJECT_ROOT}/ios_native"
BUILD_DIR="${IOS_DIR}/build.nosync"
ARCHIVE_PATH="${BUILD_DIR}/WorkspacePilot.xcarchive"
OTA_OUT_DIR="${BUILD_DIR}/outputs-ota"
TF_OUT_DIR="${BUILD_DIR}/outputs-testflight"
DIST_RELEASE_DIR="${PROJECT_ROOT}/dist_release"

SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
case "${SDK_VERSION}" in
  27.2|27.2.*|27.3|27.3.*) ;;
  *) echo "Workspace Pilot 需要 iOS 27.2 或 27.3 SDK，請選用相應的 Xcode。" >&2; exit 1 ;;
esac

# Local App Store Connect credentials may be supplied through this ignored file.
if [ -f "${PROJECT_ROOT}/.appstore_credentials" ]; then
  # shellcheck disable=SC1090
  source "${PROJECT_ROOT}/.appstore_credentials"
fi

TEAM_ID="${DEVELOPMENT_TEAM:-}"
if [ -z "${TEAM_ID}" ]; then
  echo "Set DEVELOPMENT_TEAM to your Apple Developer Team ID before signing." >&2
  exit 2
fi
MODE="${1:---all}"

mkdir -p "${BUILD_DIR}" "${OTA_OUT_DIR}" "${TF_OUT_DIR}" "${DIST_RELEASE_DIR}"

echo "=========================================="
echo "Workspace Pilot iOS / iPadOS 27 Native Build & Sign"
echo "Mode    : ${MODE}"
echo "Team ID : ${TEAM_ID}"
echo "=========================================="

# 1. Refresh build-time relay config & regenerate Xcode project
python3 "${IOS_DIR}/scripts/generate_relay_config.py"
(cd "${IOS_DIR}" && xcodegen generate)

# Build auth flags for xcodebuild when ASC API key is available
AUTH_FLAGS=()
if [ -n "${ASC_KEY_PATH:-}" ] && [ -f "${ASC_KEY_PATH}" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ]; then
  AUTH_FLAGS+=(
    -authenticationKeyPath "${ASC_KEY_PATH}"
    -authenticationKeyID "${ASC_KEY_ID}"
    -authenticationKeyIssuerID "${ASC_ISSUER_ID}"
  )
fi

echo "[1/3] Archiving WorkspacePilot Release (iOS ${SDK_VERSION} SDK)..."
rm -rf "${ARCHIVE_PATH}"
xcodebuild archive \
  -project "${IOS_DIR}/WorkspacePilot.xcodeproj" \
  -scheme WorkspacePilot \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath "${ARCHIVE_PATH}" \
  -derivedDataPath "${BUILD_DIR}/DerivedData" \
  -allowProvisioningUpdates \
  -allowProvisioningDeviceRegistration \
  "${AUTH_FLAGS[@]}" \
  DEVELOPMENT_TEAM="${TEAM_ID}" \
  CODE_SIGN_STYLE=Automatic

if [ "${MODE}" = "--ota" ] || [ "${MODE}" = "--all" ]; then
  echo "[2/3] Exporting signed OTA IPA (ad-hoc / development)..."
  EXPORT_OTA_PLIST="${BUILD_DIR}/ExportOptions-OTA.plist"
  EXPORT_METHOD="release-testing"
  cat <<EOF > "${EXPORT_OTA_PLIST}"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>${EXPORT_METHOD}</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>${TEAM_ID}</string>
	<key>compileBitcode</key>
	<false/>
	<key>thinning</key>
	<string>&lt;none&gt;</string>
</dict>
</plist>
EOF
  rm -rf "${OTA_OUT_DIR}"/*
  if ! xcodebuild -exportArchive \
    -archivePath "${ARCHIVE_PATH}" \
    -exportPath "${OTA_OUT_DIR}" \
    -exportOptionsPlist "${EXPORT_OTA_PLIST}" \
    -allowProvisioningUpdates \
    "${AUTH_FLAGS[@]}"; then
    echo "Ad-hoc export failed, falling back to development export..." >&2
    sed -i '' 's/<string>release-testing<\/string>/<string>development<\/string>/' "${EXPORT_OTA_PLIST}"
    xcodebuild -exportArchive \
      -archivePath "${ARCHIVE_PATH}" \
      -exportPath "${OTA_OUT_DIR}" \
      -exportOptionsPlist "${EXPORT_OTA_PLIST}" \
      -allowProvisioningUpdates \
      "${AUTH_FLAGS[@]}"
  fi
  IPA_FOUND=$(find "${OTA_OUT_DIR}" -maxdepth 1 -name "*.ipa" | head -n 1 || true)
  if [ -n "${IPA_FOUND}" ]; then
    cp -f "${IPA_FOUND}" "${DIST_RELEASE_DIR}/WorkspacePilot.ipa"
    echo "OTA IPA ready: ${DIST_RELEASE_DIR}/WorkspacePilot.ipa ($(stat -f '%z' "${DIST_RELEASE_DIR}/WorkspacePilot.ipa") bytes)"
  fi
fi

if [ "${MODE}" = "--testflight" ] || [ "${MODE}" = "--all" ]; then
  echo "[3/3] Exporting App Store IPA & uploading to TestFlight..."
  EXPORT_TF_PLIST="${BUILD_DIR}/ExportOptions-TestFlight.plist"
  cat <<EOF > "${EXPORT_TF_PLIST}"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>upload</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>${TEAM_ID}</string>
	<key>uploadSymbols</key>
	<true/>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
</dict>
</plist>
EOF
  rm -rf "${TF_OUT_DIR}"/*
  xcodebuild -exportArchive \
    -archivePath "${ARCHIVE_PATH}" \
    -exportPath "${TF_OUT_DIR}" \
    -exportOptionsPlist "${EXPORT_TF_PLIST}" \
    -allowProvisioningUpdates \
    "${AUTH_FLAGS[@]}"
  echo "TestFlight upload step completed."
fi
