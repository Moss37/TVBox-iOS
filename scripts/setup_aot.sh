#!/usr/bin/env bash
set -euo pipefail

# 下载并安装内置 Android 虚拟机所需的 ART-only UmlArm64Aot.framework（minos 15.0）。
# 用法：
#   ./scripts/setup_aot.sh
#   ./scripts/setup_aot.sh https://example.com/UmlArm64Aot.framework.tar.gz

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET_DIR="${REPO_ROOT}/Frameworks/Kernarium"
TARGET_FW="${TARGET_DIR}/UmlArm64Aot.framework"
DEFAULT_URL="https://github.com/Moss37/TVBox-iOS/releases/latest/download/UmlArm64Aot.framework.tar.gz"
DOWNLOAD_URL="${1:-${AOT_ARCHIVE_URL:-${DEFAULT_URL}}}"
EXPECTED_SHA256="b8a6af5ab8be0ca0fd476ddedfeece8bc103345c595020e7f4aaf0ce5b8b297f"

if [ -f "${TARGET_FW}/UmlArm64Aot" ] && [ "${FORCE_DOWNLOAD:-0}" != "1" ]; then
    echo "[setup_aot] 已存在 ${TARGET_FW}，跳过下载（如需强制重下请设置 FORCE_DOWNLOAD=1）。"
    exit 0
fi

TMP_ARCHIVE="$(mktemp /tmp/UmlArm64Aot.XXXXXX.tar.gz)"
trap 'rm -f "${TMP_ARCHIVE}"' EXIT

echo "[setup_aot] 正在下载 UmlArm64Aot.framework.tar.gz..."
echo "            URL: ${DOWNLOAD_URL}"
curl -fL --progress-bar "${DOWNLOAD_URL}" -o "${TMP_ARCHIVE}"

ACTUAL_SHA256="$(shasum -a 256 "${TMP_ARCHIVE}" | awk '{print $1}')"
if [ "${SKIP_SHA256:-0}" != "1" ] && [ "${ACTUAL_SHA256}" != "${EXPECTED_SHA256}" ]; then
    echo "[setup_aot] 校验警告：SHA256 不一致" >&2
    echo "            期望: ${EXPECTED_SHA256}" >&2
    echo "            实际: ${ACTUAL_SHA256}" >&2
    echo "            若已更新 Release 包，请传 SKIP_SHA256=1 或更新本脚本中的 EXPECTED_SHA256。" >&2
    exit 1
fi

mkdir -p "${TARGET_DIR}"
rm -rf "${TARGET_FW}"
tar -C "${TARGET_DIR}" -xzf "${TMP_ARCHIVE}"

if [ ! -f "${TARGET_FW}/UmlArm64Aot" ]; then
    echo "[setup_aot] 解压后未找到 ${TARGET_FW}/UmlArm64Aot" >&2
    exit 1
fi

echo "[setup_aot] 安装完成：${TARGET_FW}"
