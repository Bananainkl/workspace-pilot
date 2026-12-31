#!/usr/bin/env bash
set -euo pipefail

# Workspace Pilot OTA 自動化構建與發佈腳本（透過 .server_credentials 或環境變數設定 SSH_HOST、REMOTE_DIR 與可選 OTA_PUBLIC_URL）
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_DIR="${PROJECT_ROOT}/app"
IOS_OUTPUT_DIR="${APP_DIR}/ios/build.nosync/outputs"
ANDROID_OUTPUT_DIR="${APP_DIR}/build/app/outputs/flutter-apk"
DIST_DIR="${PROJECT_ROOT}/dist"
DIST_RELEASE_DIR="${PROJECT_ROOT}/dist_release"
CRED_FILE="${PROJECT_ROOT}/.server_credentials"

if [ -f "${CRED_FILE}" ]; then
  # shellcheck disable=SC1090
  source "${CRED_FILE}"
fi

SSH_HOST="${SSH_HOST:-}"
REMOTE_DIR="${REMOTE_DIR:-}"
OTA_PUBLIC_URL="${OTA_PUBLIC_URL:-}"

PUBSPEC_VERSION="$(sed -nE 's/^version:[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+\+[0-9]+).*/\1/p' "${APP_DIR}/pubspec.yaml" | head -n 1)"
BUILD_NAME="${PUBSPEC_VERSION%%+*}"
BUILD_NUM="${PUBSPEC_VERSION##*+}"

mkdir -p "${DIST_DIR}" "${DIST_RELEASE_DIR}"

echo "=========================================="
echo "Workspace Pilot ${PUBSPEC_VERSION} OTA 自動化構建與發佈"
echo "目標主機: ${SSH_HOST:-<unset>} -> ${REMOTE_DIR:-<unset>}"
echo "=========================================="

TARGET="${1:-Android}"

# 1. 構建 Android APK
if [ "${TARGET}" = "Android" ] || [ "${TARGET}" = "All" ]; then
  echo "[1/3] 執行 Android Release APK 構建 (${BUILD_NAME}+${BUILD_NUM})..."
  (cd "${PROJECT_ROOT}" && bash tooling/build-apk.sh --build-name "${BUILD_NAME}" -n "${BUILD_NUM}" --no-companion --no-star -- --dart-define="WORKSPACE_PILOT_APP_VERSION=${PUBSPEC_VERSION}")
  if [ -f "${ANDROID_OUTPUT_DIR}/app-arm64-release.apk" ]; then
    cp -f "${ANDROID_OUTPUT_DIR}/app-arm64-release.apk" "${DIST_DIR}/WorkspacePilot.apk"
    cp -f "${ANDROID_OUTPUT_DIR}/app-arm64-release.apk" "${DIST_RELEASE_DIR}/WorkspacePilot.apk"
    echo "Android APK 就緒: ${DIST_RELEASE_DIR}/WorkspacePilot.apk ($(stat -f '%z' "${DIST_RELEASE_DIR}/WorkspacePilot.apk" 2>/dev/null || wc -c <"${DIST_RELEASE_DIR}/WorkspacePilot.apk") bytes)"
  fi
fi

# 2. 構建 iOS IPA（若簽名設定未就緒則不中止 Android 發佈）
if [ "${TARGET}" = "iOS" ] || [ "${TARGET}" = "All" ]; then
  echo "[2/3] 執行 iOS Release IPA 構建與簽名..."
  "${SCRIPT_DIR}/build_ios_signed.sh" Release || true
  if [ -f "${IOS_OUTPUT_DIR}/WorkspacePilot.ipa" ]; then
    cp -f "${IOS_OUTPUT_DIR}/WorkspacePilot.ipa" "${DIST_DIR}/WorkspacePilot.ipa"
    cp -f "${IOS_OUTPUT_DIR}/WorkspacePilot.ipa" "${DIST_RELEASE_DIR}/WorkspacePilot.ipa"
    echo "iOS IPA 就緒: ${DIST_RELEASE_DIR}/WorkspacePilot.ipa"
  elif [ -f "${IOS_OUTPUT_DIR}/dsh_app.ipa" ]; then
    cp -f "${IOS_OUTPUT_DIR}/dsh_app.ipa" "${DIST_DIR}/WorkspacePilot.ipa"
    cp -f "${IOS_OUTPUT_DIR}/dsh_app.ipa" "${DIST_RELEASE_DIR}/WorkspacePilot.ipa"
    echo "iOS IPA 就緒: ${DIST_RELEASE_DIR}/WorkspacePilot.ipa"
  fi
fi

# 3. 發佈至伺服器並執行單版本原子覆蓋（.tmp -> mv）與磁碟防爆清理
# TARGET=Upload 時直接使用 dist_release/ 現成已驗收產物發佈
if [ -f "${DIST_RELEASE_DIR}/WorkspacePilot.apk" ] || [ -f "${DIST_RELEASE_DIR}/WorkspacePilot.ipa" ]; then
  if [ -z "${SSH_HOST}" ] || [ -z "${REMOTE_DIR}" ]; then
    echo "ERROR: Set SSH_HOST and REMOTE_DIR via environment variables or .server_credentials before uploading." >&2
    exit 2
  fi
  echo "[3/3] 上載軟件包至 ${SSH_HOST}:${REMOTE_DIR}（同檔案系統原子覆蓋）..."
  SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=15)

  ssh "${SSH_OPTS[@]}" "${SSH_HOST}" "mkdir -p '${REMOTE_DIR}' && chmod 755 '${REMOTE_DIR}'"

  upload_atomic() {
    local local_file="$1"
    local remote_name="$2"
    if [ -f "${local_file}" ]; then
      local tmp_name=".${remote_name}.tmp.$$"
      scp "${SSH_OPTS[@]}" "${local_file}" "${SSH_HOST}:${REMOTE_DIR}/${tmp_name}"
      ssh "${SSH_OPTS[@]}" "${SSH_HOST}" \
        "chmod 644 '${REMOTE_DIR}/${tmp_name}' && mv -f '${REMOTE_DIR}/${tmp_name}' '${REMOTE_DIR}/${remote_name}'"
    fi
  }

  upload_atomic "${DIST_RELEASE_DIR}/WorkspacePilot.apk" "WorkspacePilot.apk"
  if [ -f "${DIST_RELEASE_DIR}/WorkspacePilot.ipa" ]; then
    upload_atomic "${DIST_RELEASE_DIR}/WorkspacePilot.ipa" "WorkspacePilot.ipa"
  fi
  upload_atomic "${DIST_RELEASE_DIR}/index.html" "index.html"
  upload_atomic "${DIST_RELEASE_DIR}/manifest.plist" "manifest.plist"
  for asset in favicon.png icon192.png icon512.png icon1024.png; do
    upload_atomic "${DIST_RELEASE_DIR}/${asset}" "${asset}"
  done

  ssh "${SSH_OPTS[@]}" "${SSH_HOST}" \
    "find '${REMOTE_DIR}' -maxdepth 2 -type f \\( -name '*.tmp*' -o -name '*.old' -o -name '*.bak' -o -name '*~' \\) -delete; echo '--- 遠端最新清單 ---'; ls -lh '${REMOTE_DIR}'; echo '--- 遠端 SHA-256 ---'; if command -v shasum >/dev/null 2>&1; then shasum -a 256 '${REMOTE_DIR}/WorkspacePilot.apk' '${REMOTE_DIR}/WorkspacePilot.ipa' 2>/dev/null || true; elif command -v sha256sum >/dev/null 2>&1; then sha256sum '${REMOTE_DIR}/WorkspacePilot.apk' '${REMOTE_DIR}/WorkspacePilot.ipa' 2>/dev/null || true; fi; echo '--- 伺服器磁碟空間 ---'; df -h '${REMOTE_DIR}'"
  echo "=========================================="
  if [ -n "${OTA_PUBLIC_URL}" ]; then
    echo "發佈流程完成！網址：${OTA_PUBLIC_URL}"
  else
    echo "發佈流程完成！目標：${SSH_HOST}:${REMOTE_DIR}"
  fi
  echo "=========================================="
else
  echo "ERROR: No WorkspacePilot.apk or WorkspacePilot.ipa found in ${DIST_RELEASE_DIR}." >&2
  exit 1
fi
