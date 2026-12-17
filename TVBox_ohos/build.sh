#!/bin/bash
# TVBox_ohos 命令行编译（等价于 DevEco Studio 的 Build > Make Module 'entry'）。
#
# 为什么要这个脚本：本工程**没有** hvigorw 包装器（DevEco 生成的工程才带），
# 而 SDK / node / JBR 都在 DevEco 的 app bundle 里。之前几轮「工作区没有 CLI、
# 只能结构校验」的结论是错的 —— 那样判断只是没找到路径；反过来，早前直接跑失败的一次
# （build.log 里 2026-09-12 11:05 的 00303312）是因为工作目录被沙箱改写成
# /sessions/.../mnt/... ，导致 SDK 路径解析不到。用真实工程路径跑就正常。
#
# 用法：
#   ./build.sh              # 编译 HAP（未签名）
#   ./build.sh clean        # 先清理再编译
#   ./build.sh assembleHap  # 直接透传 hvigor 任务名
#
# 产物：entry/build/default/outputs/default/entry-default-unsigned.hap
# 注意：根 build-profile.json5 的 signingConfigs 是空的，产物**未签名**，装不到设备上。
# 要上机需先在 DevEco 里登录并配置自动签名（属 PORT_PARITY_PLAN 的 H3-2）。

set -euo pipefail

DEVECO_APP="${DEVECO_APP:-/Applications/DevEco-Studio.app}"
DEVECO_SDK_HOME="${DEVECO_SDK_HOME:-$DEVECO_APP/Contents/sdk}"
NODE_HOME="${NODE_HOME:-$DEVECO_APP/Contents/tools/node}"
JAVA_HOME="${JAVA_HOME:-$DEVECO_APP/Contents/jbr/Contents/Home}"
export DEVECO_SDK_HOME NODE_HOME JAVA_HOME
export PATH="$JAVA_HOME/bin:$NODE_HOME/bin:$PATH"

HVIGOR_JS="$DEVECO_APP/Contents/tools/hvigor/bin/hvigorw.js"
if [ ! -f "$HVIGOR_JS" ]; then
  echo "找不到 hvigor: $HVIGOR_JS" >&2
  echo "可用 DEVECO_APP 覆盖 DevEco Studio 安装路径。" >&2
  exit 1
fi

cd "$(dirname "$0")"

# 必须用 DevEco bundle 里的 node：成功的构建记录都是它（v24.14.1），
# Homebrew 的 node 版本更新，未经验证。
TASKS="assembleHap"
if [ "${1:-}" = "clean" ]; then
  TASKS="clean assembleHap"
elif [ -n "${1:-}" ]; then
  TASKS="$*"
fi

exec "$NODE_HOME/bin/node" "$HVIGOR_JS" \
  --mode module -p module=entry@default -p product=default -p requiredDeviceType=phone \
  $TASKS --no-daemon --incremental
