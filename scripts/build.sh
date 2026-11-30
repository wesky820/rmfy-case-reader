#!/bin/bash
# 构建「人民法院案例库阅读器」.app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"

APP_NAME="人民法院案例库阅读器"
BUNDLE="${ROOT}/dist/${APP_NAME}.app"
CONFIG="${1:-release}"

echo "==> 编译 ${CONFIG}"
swift build -c "${CONFIG}"

BIN="$(swift build -c "${CONFIG}" --show-bin-path)/CaseReaderCN"
[ -f "${BIN}" ] || { echo "编译产物不存在: ${BIN}"; exit 1; }

echo "==> 组装 app bundle"
rm -rf "${BUNDLE}"
mkdir -p "${BUNDLE}/Contents/MacOS" "${BUNDLE}/Contents/Resources/Web"
cp "${BIN}" "${BUNDLE}/Contents/MacOS/CaseReaderCN"
cp "${ROOT}/Resources/Info.plist" "${BUNDLE}/Contents/Info.plist"
mkdir -p "${BUNDLE}/Contents/Resources/zh-Hans.lproj"
cat > "${BUNDLE}/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" <<'EOF'
"CFBundleName" = "人民法院案例库阅读器";
"CFBundleDisplayName" = "人民法院案例库阅读器";
"CFBundleGetInfoString" = "人民法院案例库阅读器 0.1";
EOF
printf '\xef\xbb\xbf' > /tmp/bom.txt 2>/dev/null || true
cp "${ROOT}"/Web/*.html "${ROOT}"/Web/*.css "${ROOT}"/Web/*.js "${BUNDLE}/Contents/Resources/Web/"
if [ -f "${ROOT}/Resources/seed_cases.sqlite.gz" ]; then
  cp "${ROOT}/Resources/seed_cases.sqlite.gz" "${BUNDLE}/Contents/Resources/seed_cases.sqlite.gz"
fi

echo "==> 签名 (ad-hoc)"
codesign --force --deep --sign - "${BUNDLE}" >/dev/null 2>&1 || echo "(跳过签名)"

echo "==> 完成: ${BUNDLE}"
du -sh "${BUNDLE}"
