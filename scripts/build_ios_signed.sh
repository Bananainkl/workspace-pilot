#!/usr/bin/env bash
set -euo pipefail

# DSH Go iOS 自动化签名打包脚本
# 支持通过 Apple 开发者证书自动签名、归档与导出 IPA

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_DIR="${PROJECT_ROOT}/app"
IOS_DIR="${APP_DIR}/ios"
BUILD_DIR="${IOS_DIR}/build.nosync"
OUTPUT_DIR="${BUILD_DIR}/outputs"
ARCHIVE_PATH="${BUILD_DIR}/Runner.xcarchive"
EXPORT_OPTIONS="${BUILD_DIR}/ExportOptions.plist"

TEAM_ID="${DEVELOPMENT_TEAM:-}"
CONFIGURATION="${1:-Release}"
if [ -z "${TEAM_ID}" ]; then
  echo "请在环境变量 DEVELOPMENT_TEAM 中设置自己的 Apple Developer Team ID。" >&2
  exit 2
fi

echo "=========================================="
echo "DSH Go iOS 自动化构建与签名"
echo "项目路径: ${IOS_DIR}"
echo "团队 ID : ${TEAM_ID}"
echo "构建配置: ${CONFIGURATION}"
echo "输出目录: ${OUTPUT_DIR}"
echo "=========================================="

mkdir -p "${BUILD_DIR}"
mkdir -p "${OUTPUT_DIR}"

# 1. 运行 Flutter 依赖与编译
cd "${APP_DIR}"
PUB_FLAG=""
if ! flutter pub get; then
  echo "警告: flutter pub get 失败，回退使用 --no-pub。" >&2
  PUB_FLAG="--no-pub"
fi
BUILD_FLAGS=(--config-only --release)
if [ -n "${PUB_FLAG}" ]; then
  BUILD_FLAGS+=("${PUB_FLAG}")
fi
if [ -s "${APP_DIR}/.env.local.json" ]; then
  BUILD_FLAGS+=(--dart-define-from-file=.env.local.json)
fi
flutter build ios "${BUILD_FLAGS[@]}"

# 2. 生成 ExportOptions.plist
cat <<EOF > "${EXPORT_OPTIONS}"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>development</string>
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

echo "[1/2] 正在执行 Xcode Archive 归档与自动签名..."
xcodebuild archive \
  -project "${IOS_DIR}/Runner.xcodeproj" \
  -scheme Runner \
  -configuration "${CONFIGURATION}" \
  -destination "generic/platform=iOS" \
  -archivePath "${ARCHIVE_PATH}" \
  -allowProvisioningUpdates \
  -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="${TEAM_ID}" \
  CODE_SIGN_STYLE=Automatic \
  CODE_SIGNING_ALLOWED=YES \
  CODE_SIGNING_REQUIRED=YES \
  CODE_SIGN_IDENTITY="Apple Development"

echo "[2/2] 正在导出已签名的 IPA 安装包..."
xcodebuild -exportArchive \
  -archivePath "${ARCHIVE_PATH}" \
  -exportPath "${OUTPUT_DIR}" \
  -exportOptionsPlist "${EXPORT_OPTIONS}" \
  -allowProvisioningUpdates

# 统一重命名为 DSH.ipa
if [ -f "${OUTPUT_DIR}/Runner.ipa" ]; then
  cp "${OUTPUT_DIR}/Runner.ipa" "${OUTPUT_DIR}/DSH.ipa"
  echo "=========================================="
  echo "iOS 打包与签名成功！"
  echo "产物路径: ${OUTPUT_DIR}/DSH.ipa"
  echo "=========================================="
else
  echo "打包完成，输出目录: ${OUTPUT_DIR}"
fi
