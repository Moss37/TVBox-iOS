#!/bin/bash
# 准备 Kernarium Android 运行时 Framework (KRuntime_Android_6_18_4K.framework 等)
#
# 用法:
#   1) 从官方 Release 自动下载最新 Andarium IPA 并提取运行库（支持断点续传）:
#      ./scripts/setup-kernarium-runtime.sh --download-latest
#
#   2) 从本地已下载的官方 Release IPA 极速提取:
#      ./scripts/setup-kernarium-runtime.sh --from-ipa /path/to/Andarium-1.3-20.ipa
#
#   3) 从 ThirdParty/Kernarium 源码本地构建:
#      ./scripts/setup-kernarium-runtime.sh --from-source --sdk device
#      ./scripts/setup-kernarium-runtime.sh --from-source --sdk simulator
#
# 输出目录:
#   Frameworks/Kernarium/   (已在 .gitignore 中忽略，不污染主仓库)

set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$ROOT_DIR/Frameworks/Kernarium"
KERNARIUM_DIR="$ROOT_DIR/ThirdParty/Kernarium"

usage() {
  sed -n '2,13p' "$0"
  exit 1
}

MODE=""
IPA_PATH=""
SDK="device"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --download-latest)
      MODE="download"
      shift
      ;;
    --from-ipa)
      MODE="ipa"
      IPA_PATH="${2:-}"
      shift 2
      ;;
    --from-source)
      MODE="source"
      shift
      ;;
    --sdk)
      SDK="${2:-device}"
      shift 2
      ;;
    -h|--help)
      usage
      ;;
    *)
      echo "未知参数: $1" >&2
      usage
      ;;
  esac
done

[[ -n "$MODE" ]] || usage
mkdir -p "$OUT_DIR"

if [[ "$MODE" == "download" ]]; then
  CACHE_DIR="$ROOT_DIR/.build/kernarium-cache"
  mkdir -p "$CACHE_DIR"
  echo "==> 查询 imxieyi/Kernarium 最新 Release IPA 链接..."
  IPA_URL="$(curl -fsSL 'https://api.github.com/repos/imxieyi/Kernarium/releases/latest' | python3 -c "import sys, json
r = json.load(sys.stdin)
for a in r.get('assets', []):
    if a['name'].endswith('.ipa'):
        print(a['browser_download_url'])
        break
")"
  [[ -n "$IPA_URL" ]] || { echo "错误: 未能从 GitHub Release 获取 Andarium IPA 链接" >&2; exit 1; }
  IPA_PATH="$CACHE_DIR/$(basename "$IPA_URL")"
  echo "==> 下载 $IPA_URL -> $IPA_PATH (支持断点续传)..."
  curl -fL -C - -o "$IPA_PATH" "$IPA_URL"
  MODE="ipa"
fi

if [[ "$MODE" == "ipa" ]]; then
  [[ -f "$IPA_PATH" ]] || { echo "错误: 找不到 IPA 文件: $IPA_PATH" >&2; exit 1; }
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT

  echo "==> 解压 $IPA_PATH 中的 Frameworks/ ..."
  unzip -q "$IPA_PATH" "Payload/*.app/Frameworks/*" -d "$TMP_DIR"
  FW_SRC="$(find "$TMP_DIR/Payload" -maxdepth 2 -type d -name "Frameworks" | head -1)"
  [[ -d "$FW_SRC" ]] || { echo "错误: IPA 内未找到 Frameworks 目录" >&2; exit 1; }

  rm -rf "$OUT_DIR"/*
  cp -R "$FW_SRC/"* "$OUT_DIR/"
  echo "==> 已提取运行库至: $OUT_DIR"
  ls -la "$OUT_DIR"

  if ! ls "$OUT_DIR"/KRuntime_Android*.framework >/dev/null 2>&1; then
    echo "警告: 未在提取结果中发现 KRuntime_Android*.framework，请确认 IPA 版本为 Andarium 1.3+" >&2
    exit 1
  fi
  echo "==> 完成！请将 $OUT_DIR/*.framework 添加到 Xcode Target (TVBox / TVBoxPad) 的 Embed & Sign Frameworks。"
  exit 0
fi

if [[ "$MODE" == "source" ]]; then
  if [[ ! -d "$KERNARIUM_DIR" ]]; then
    echo "==> 克隆 imxieyi/Kernarium 到 $KERNARIUM_DIR ..."
    mkdir -p "$(dirname "$KERNARIUM_DIR")"
    git clone --depth 1 https://github.com/imxieyi/Kernarium.git "$KERNARIUM_DIR"
  fi
  echo "==> 调用 Kernarium 官方打包脚本 (--runtimes android --sdk $SDK) ..."
  (
    cd "$KERNARIUM_DIR"
    ./dependencies/prepare.sh
    ./Kernarium/scripts/package-ios-frameworks.sh --runtimes android --sdk "$SDK"
  )
  echo "==> 请将 $KERNARIUM_DIR/.build 下产出的 KRuntime_Android_*.framework 拷贝至 $OUT_DIR 并嵌入 Xcode Target。"
fi
