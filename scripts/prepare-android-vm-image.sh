#!/bin/bash
# 准备 TVBox 内置 Android 虚拟机所需的 android-release 目录
#
# 用法:
#   ./scripts/prepare-android-vm-image.sh \
#     --release-tar /path/to/lineage24-mainline6.18-4k-*.tar.gz \
#     [--out-dir /path/to/output/android-release]
#
# 说明:
#   1. 解包 Kernarium 官方 Android Release (guest/system.img + guest/partition-layout.json + boot/kernel-command-line.txt)
#   2. 校验必需文件完整性
#   3. 打印导入真机 App 沙盒 (Library/Application Support/SpiderVM/android-release/) 或局域网静态下载指引

set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RELEASE_TAR=""
OUT_DIR="$ROOT_DIR/.build/android-release"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --release-tar)
      RELEASE_TAR="${2:-}"
      shift 2
      ;;
    --out-dir)
      OUT_DIR="${2:-}"
      shift 2
      ;;
    *)
      echo "未知参数: $1" >&2
      exit 1
      ;;
  esac
done

if [[ -z "$RELEASE_TAR" || ! -f "$RELEASE_TAR" ]]; then
  echo "错误: 请通过 --release-tar 指定官方 lineage24-*.tar.gz 路径" >&2
  echo "下载地址: https://github.com/imxieyi/Kernarium/releases" >&2
  exit 1
fi

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

echo "==> 解压 $RELEASE_TAR -> $OUT_DIR ..."
tar -xzf "$RELEASE_TAR" -C "$OUT_DIR"

# 若压缩包内多了一层顶目录，自动扁平化
if [[ ! -f "$OUT_DIR/guest/system.img" ]]; then
  SUB="$(find "$OUT_DIR" -maxdepth 2 -type f -path "*/guest/system.img" | head -1)"
  if [[ -n "$SUB" ]]; then
    REAL_ROOT="$(dirname "$(dirname "$SUB")")"
    TMP_MOVE="${OUT_DIR}.tmp"
    mv "$REAL_ROOT" "$TMP_MOVE"
    rm -rf "$OUT_DIR"
    mv "$TMP_MOVE" "$OUT_DIR"
  fi
fi

for req in "guest/system.img" "guest/partition-layout.json" "boot/kernel-command-line.txt"; do
  if [[ ! -f "$OUT_DIR/$req" ]]; then
    echo "错误: 解压后的目录缺少必需文件: $req" >&2
    exit 1
  fi
done

echo "==> 校验通过！Android Release 目录已就绪:"
ls -lh "$OUT_DIR/guest/system.img" "$OUT_DIR/guest/partition-layout.json" "$OUT_DIR/boot/kernel-command-line.txt"
echo ""
echo "下一步:"
echo "  1. 将整个 $OUT_DIR 目录同步至设备 App 沙盒:"
echo "     Library/Application Support/SpiderVM/android-release/"
echo "  2. 首次启动 Android 后，通过 ADB 安装 tvbox-worker/worker-android APK:"
echo "     adb install -r tvbox-worker/worker-android/app/build/outputs/apk/debug/app-debug.apk"
echo "     adb shell am start-foreground-service -n com.tvbox.worker/.WorkerService"
echo "  3. 在 TVBox 设置 → 内置 Android 虚拟机 中切换为「内置 Android 虚拟机 (Kernarium)」模式。"
