#!/bin/bash
# 在 Mac 上一条命令生成未签名 IPA：bash build-unsigned-ipa.sh
# 产物：本目录下 MioApp-unsigned.ipa
# 前置：Xcode；首次构建还会自动跑 build-core.sh（需 Go >= 1.27.5、git）
# 注意：未签名 IPA 不能直接安装，安装时必须签名（AltStore/SideStore/自签工具等），
#       且签名时必须保留 NetworkExtension entitlement（packet-tunnel-provider + allow-vpn），
#       否则 PacketTunnel 扩展起不来、VPN 无法连接。
set -euo pipefail
cd "$(dirname "$0")"

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "错误：找不到 xcodebuild，请先安装 Xcode 并运行 xcode-select --install / 打开 Xcode 完成首次设置。" >&2
  exit 1
fi

# 包内不带预编译核心，缺失时先构建 MioCore.xcframework（mio v2.4.4）
if [ ! -d Frameworks/MioCore.xcframework ]; then
  echo "==> 未找到 Frameworks/MioCore.xcframework，先构建核心（build-core.sh）"
  bash build-core.sh
fi

mkdir -p build
LOG="build/xcodebuild-unsigned.log"
DERIVED="build/DerivedData"

# 优先用共享 scheme；不存在时回退到 -target
if [ -f MioApp.xcodeproj/xcshareddata/xcschemes/MioApp.xcscheme ]; then
  SELECTOR=(-scheme MioApp)
else
  echo "提示：未找到共享 scheme，回退到 -target MioApp"
  SELECTOR=(-target MioApp)
fi

echo "==> 免签名编译 Release（iphoneos），日志：$LOG"
if ! xcodebuild \
  -project MioApp.xcodeproj \
  "${SELECTOR[@]}" \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY= \
  PROVISIONING_PROFILE_SPECIFIER= \
  DEVELOPMENT_TEAM= \
  build 2>&1 | tee "$LOG"; then
  echo "错误：xcodebuild 失败，完整日志在 $LOG，把它发回排查。" >&2
  exit 1
fi

APP="$DERIVED/Build/Products/Release-iphoneos/MioApp.app"
if [ ! -d "$APP" ]; then
  APP="$(find "$DERIVED/Build/Products" -maxdepth 2 -name 'MioApp.app' -type d 2>/dev/null | head -n 1)"
fi
if [ -z "${APP:-}" ] || [ ! -d "$APP" ]; then
  echo "错误：没找到编译产物 MioApp.app，日志在 $LOG。" >&2
  exit 1
fi

if [ ! -d "$APP/PlugIns/PacketTunnel.appex" ]; then
  echo "错误：$APP 里没有 PlugIns/PacketTunnel.appex，VPN 扩展没打进去，日志在 $LOG。" >&2
  exit 1
fi

IPA="$PWD/MioApp-unsigned.ipa"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
ditto "$APP" "$STAGE/Payload/MioApp.app"

# Ad-hoc 写入 entitlements（不需要 Apple 证书/描述文件），
# 让签名工具（Sideloadly/SideStore/ESign/Feather 等）和 TrollStore 能识别并保留
# NetworkExtension（packet-tunnel-provider + allow-vpn）权限。
echo "==> Ad-hoc 嵌入 NetworkExtension entitlements"
codesign --force --sign - --timestamp=none --generate-entitlement-der \
  --entitlements PacketTunnel/PacketTunnel.entitlements \
  "$STAGE/Payload/MioApp.app/PlugIns/PacketTunnel.appex"
codesign --force --sign - --timestamp=none --generate-entitlement-der \
  --entitlements MioApp/MioApp.entitlements \
  "$STAGE/Payload/MioApp.app"

rm -f "$IPA"
ditto -c -k --keepParent "$STAGE/Payload" "$IPA"

echo ""
echo "完成：$IPA（$(du -h "$IPA" | cut -f1)）"
echo "这是未签名 IPA，不能直接安装；用 AltStore/SideStore/自签工具签名安装时，"
echo "务必保留 NetworkExtension entitlement（packet-tunnel-provider + allow-vpn），否则 VPN 扩展起不来。"
