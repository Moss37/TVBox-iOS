#!/bin/bash
# 一键构建带内置 Android 虚拟机（Kernarium）的侧载 .ipa（供 AltStore / SideStore / 自签安装）
#
# 用法:
#   ./scripts/deploy-embedded-vm.sh [--scheme TVBox|TVBoxPad] [--ipa /path/to/Andarium.ipa] [--download-latest]
#
# 输出:
#   .build/export/<Scheme>-EmbeddedVM.ipa

set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCHEME="TVBox"
ANDARIUM_IPA=""
DOWNLOAD_LATEST=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --scheme)
      SCHEME="${2:-TVBox}"
      shift 2
      ;;
    --ipa)
      ANDARIUM_IPA="${2:-}"
      shift 2
      ;;
    --download-latest)
      DOWNLOAD_LATEST=1
      shift
      ;;
    *)
      echo "未知参数: $1" >&2
      exit 1
      ;;
  esac
done

if [[ -n "$ANDARIUM_IPA" ]]; then
  "$ROOT_DIR/scripts/setup-kernarium-runtime.sh" --from-ipa "$ANDARIUM_IPA"
elif [[ "$DOWNLOAD_LATEST" == "1" ]]; then
  "$ROOT_DIR/scripts/setup-kernarium-runtime.sh" --download-latest
fi

if ! ls "$ROOT_DIR/Frameworks/Kernarium"/KRuntime_Android*.framework >/dev/null 2>&1; then
  echo "提示: Frameworks/Kernarium 中尚未检测到 KRuntime_Android*.framework。"
  echo "      将构建无运行时占位版；如需内嵌真机运行时请追加 --download-latest 或 --ipa <Andarium.ipa>。"
fi

echo "==> 构建 $SCHEME (Release, iphoneos, derivedDataPath=.build)"
xcodebuild -workspace "$ROOT_DIR/TVBox.xcworkspace" \
  -scheme "$SCHEME" \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$ROOT_DIR/.build" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build

APP_PATH="$ROOT_DIR/.build/Build/Products/Release-iphoneos/${SCHEME}.app"
[[ -d "$APP_PATH" ]] || { echo "错误: 找不到构建产物 $APP_PATH" >&2; exit 1; }

EXPORT_DIR="$ROOT_DIR/.build/export"
STAGE_DIR="$EXPORT_DIR/Payload"
OUT_IPA="$EXPORT_DIR/${SCHEME}-EmbeddedVM.ipa"

rm -rf "$STAGE_DIR" "$OUT_IPA"
mkdir -p "$STAGE_DIR"
cp -R "$APP_PATH" "$STAGE_DIR/"

(
  cd "$EXPORT_DIR"
  zip -qr "$OUT_IPA" Payload
)
rm -rf "$STAGE_DIR"

echo "==> 侧载 IPA 已生成: $OUT_IPA ($(du -h "$OUT_IPA" | awk '{print $1}'))"
echo "    使用 AltStore 2.2+ / SideStore / Sideloadly 安装到真机即可。"
