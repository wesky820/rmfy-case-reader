#!/bin/bash
# 生成 CaseReaderIOS Xcode 工程并构建免签名 iOS / iPadOS 安装包 (.ipa)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "错误：未检测到 xcodegen，请先运行 brew install xcodegen" >&2
  exit 1
fi

echo "==> 1/4 生成 Xcode 工程 (ios/CaseReaderIOS.xcodeproj)"
xcodegen generate --spec ios/project.yml --project ios

echo "==> 2/4 编译校验 (iphonesimulator Release)"
rm -rf "${ROOT}/ios/build-sim"
xcodebuild \
  -project ios/CaseReaderIOS.xcodeproj \
  -scheme CaseReaderCN \
  -sdk iphonesimulator \
  -configuration Release \
  -derivedDataPath ios/build-sim \
  build \
  CODE_SIGNING_ALLOWED=NO

echo "==> 3/4 构建真机产物 (iphoneos Release, unsigned/ad-hoc)"
rm -rf "${ROOT}/ios/build"
xcodebuild \
  -project ios/CaseReaderIOS.xcodeproj \
  -scheme CaseReaderCN \
  -sdk iphoneos \
  -configuration Release \
  -derivedDataPath ios/build \
  build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  AD_HOC_CODE_SIGNING_ALLOWED=YES

APP_BUNDLE="${ROOT}/ios/build/Build/Products/Release-iphoneos/CaseReaderCN.app"
if [ ! -d "${APP_BUNDLE}" ]; then
  echo "错误：未找到构建产物 ${APP_BUNDLE}" >&2
  exit 1
fi

# 校验核心资源（Web 目录与内置案例库种子）已打入 .app 包内
if [ ! -f "${APP_BUNDLE}/Web/reader.html" ]; then
  mkdir -p "${APP_BUNDLE}/Web"
  cp "${ROOT}"/Web/*.html "${ROOT}"/Web/*.css "${ROOT}"/Web/*.js "${APP_BUNDLE}/Web/"
fi
if [ -f "${ROOT}/Resources/seed_cases.sqlite.gz" ] && [ ! -f "${APP_BUNDLE}/seed_cases.sqlite.gz" ]; then
  cp "${ROOT}/Resources/seed_cases.sqlite.gz" "${APP_BUNDLE}/seed_cases.sqlite.gz"
fi

echo "==> 4/4 打包 dist/rmfy-case-reader-iOS.ipa"
STAGE_DIR="${ROOT}/ios/build/ipa-stage"
IPA_OUT="${ROOT}/dist/rmfy-case-reader-iOS.ipa"
rm -rf "${STAGE_DIR}" "${IPA_OUT}"
mkdir -p "${STAGE_DIR}/Payload" "${ROOT}/dist"
cp -R "${APP_BUNDLE}" "${STAGE_DIR}/Payload/CaseReaderCN.app"

# 为 Mach-O 附加 ad-hoc 签名以兼容 TrollStore / SideStore / Sideloadly / AltStore
codesign --force --deep --sign - "${STAGE_DIR}/Payload/CaseReaderCN.app" >/dev/null 2>&1 || true

(
  cd "${STAGE_DIR}"
  zip -qry "${IPA_OUT}" Payload
)

rm -rf "${STAGE_DIR}" "${ROOT}/ios/build-sim"

echo "==> 完成: ${IPA_OUT}"
du -sh "${IPA_OUT}"
