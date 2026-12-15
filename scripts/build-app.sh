#!/bin/bash
# 构建 iOS 应用并装到模拟器(确定性输出,不再 find/猜 DerivedData)
#
# 用法:
#   scripts/build-app.sh            # 构建(Release)+ 安装到 booted 模拟器 + 恢复 defaults + 启动
#   scripts/build-app.sh -b         # 只构建不安装,打印 .app 路径
#
# 关键约定:
#   -derivedDataPath 固定为项目内 .build/,产物永远在
#     .build/Build/Products/Release-iphonesimulator/TVBox.app
#   绝不用 find 从 ~/Library/Developer/Xcode/DerivedData 抓.app——那里有多个过期拷贝,
#   抓到旧 build 会导致装进模拟器的不是最新代码。
set -euo pipefail
cd "$(dirname "$0")/.."

APP=".build/Build/Products/Release-iphonesimulator/TVBox.app"
UDID="${SIM_UDID:-$(xcrun simctl list devices booted | grep -oE '[0-9A-F-]{36}' | head -1 || true)}"

echo "==> xcodebuild (Release, derivedDataPath=.build)"
xcodebuild -workspace TVBox.xcworkspace -scheme TVBox \
  -configuration Release \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build \
  build

echo "==> 产物: $APP ($(stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' "$APP"))"
if [[ "${1:-}" == "-b" ]]; then exit 0; fi

if [[ -z "$UDID" ]]; then
  echo "!! 没有已启动的模拟器" >&2; exit 1
fi
echo "==> 安装到 $UDID"
xcrun simctl install "$UDID" "$APP"

# 重装会清空 UserDefaults,恢复代理地址(默认 192.168.1.19 是远程服务器,模拟器直连可达)
echo "==> 恢复 spider_proxy_url"
xcrun simctl spawn "$UDID" defaults write com.tvbox.ios spider_proxy_url -string "http://192.168.1.19:8090"

echo "==> 启动"
xcrun simctl launch "$UDID" com.tvbox.ios
