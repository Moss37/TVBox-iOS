#!/bin/bash
# Xcode Build Phase: 若存在 Frameworks/Kernarium/*.framework 且匹配当前 SDK 平台，自动嵌入并签名到 App Bundle。
# 未运行 setup-kernarium-runtime.sh 时静默跳过，保证普通构建零依赖、零报错。
set -euo pipefail

FW_SRC="${SRCROOT}/Frameworks/Kernarium"
FW_DST="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}"

if [[ ! -d "$FW_SRC" ]]; then
  exit 0
fi

shopt -s nullglob
FRAMEWORKS=("$FW_SRC"/*.framework)
if [[ ${#FRAMEWORKS[@]} -eq 0 ]]; then
  exit 0
fi

mkdir -p "$FW_DST"

# 检测当前构建平台（iphoneos vs iphonesimulator）
TARGET_PLATFORM="IOS"
if [[ "${PLATFORM_NAME:-}" == "iphonesimulator" ]]; then
  TARGET_PLATFORM="IOSSIMULATOR"
fi

for fw in "${FRAMEWORKS[@]}"; do
  name="$(basename "$fw")"
  bin="$fw/${name%.framework}"
  if [[ ! -f "$bin" ]]; then
    continue
  fi

  # 校验二进制切片平台是否匹配，避免把真机框架嵌入模拟器或反之导致 dyld 崩溃
  if ! otool -l "$bin" 2>/dev/null | grep -qi "platform ${TARGET_PLATFORM}\|platform 2\|platform 7"; then
    # 进一步用 vtool 精确判定
    if command -v vtool >/dev/null 2>&1; then
      if [[ "$TARGET_PLATFORM" == "IOSSIMULATOR" ]] && ! vtool -show-build "$bin" 2>/dev/null | grep -qi "IOSSIMULATOR"; then
        echo "note: [Kernarium] 跳过 $name（非 Simulator 切片）"
        continue
      fi
      if [[ "$TARGET_PLATFORM" == "IOS" ]] && ! vtool -show-build "$bin" 2>/dev/null | grep -qi "platform IOS$"; then
        echo "note: [Kernarium] 跳过 $name（非 Device 切片）"
        continue
      fi
    fi
  fi

  echo "note: [Kernarium] 嵌入 $name -> $FW_DST"
  rm -rf "$FW_DST/$name"
  cp -R "$fw" "$FW_DST/$name"

  if [[ "${CODE_SIGNING_ALLOWED:-NO}" == "YES" && -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" && "${EXPANDED_CODE_SIGN_IDENTITY}" != "-" ]]; then
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY}" --preserve-metadata=identifier,entitlements --timestamp=none "$FW_DST/$name"
  fi
done
