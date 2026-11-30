#!/bin/bash
# 把 App 安装到 /Applications（可选）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="人民法院案例库阅读器"
SRC="${ROOT}/dist/${APP_NAME}.app"
DST="/Applications/${APP_NAME}.app"

if [ ! -d "${SRC}" ]; then
  echo "未找到 ${SRC}，请先运行：bash scripts/build.sh release"
  exit 1
fi

pkill -f "CaseReaderCN" 2>/dev/null || true
sleep 0.6
rm -rf "${DST}"
rm -rf "${HOME}/Library/Caches/app.casereader.reader" 2>/dev/null || true
cp -R "${SRC}" "${DST}"
xattr -dr com.apple.quarantine "${DST}" 2>/dev/null || true
echo "已安装：${DST}"
open "${DST}"
