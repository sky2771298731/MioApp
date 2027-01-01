#!/bin/bash
# 在 Mac 上运行：构建 MioCore.xcframework 和 HevSocks5Tunnel.xcframework
# 前置：Xcode、Go（>=1.27.5，mio v2.4.4 要求）、git
# 核心版本：orgmio/mio v2.4.4（Protocol 4.1.9，Ed25519 密钥）
set -e
cd "$(dirname "$0")"
mkdir -p Frameworks

export PATH="$PATH:$(go env GOPATH)/bin"
MIO_VERSION="v2.4.4"

echo "==> 1/3 拉取 mio $MIO_VERSION 源码"
# 旧包留下的 mio-src（空目录或 v1.0.2 源码）必须换掉，否则会编出旧协议核心
if [ ! -f core/mio-src/go.mod ] || ! grep -q '^module github.com/orgmio/mio/v2$' core/mio-src/go.mod \
   || [ "$(git -C core/mio-src describe --tags 2>/dev/null || true)" != "$MIO_VERSION" ]; then
  rm -rf core/mio-src
  git clone --depth 1 --branch "$MIO_VERSION" https://github.com/orgmio/mio core/mio-src
fi

echo "==> 2/3 gomobile 编译 MioCore.xcframework"
if ! command -v gomobile >/dev/null; then
  go install golang.org/x/mobile/cmd/gomobile@latest
  gomobile init
fi
cd core
go mod tidy
go get golang.org/x/mobile/bind
rm -rf ../Frameworks/MioCore.xcframework
gomobile bind -target=ios -iosversion=16.0 -o ../Frameworks/MioCore.xcframework .
cd ..

echo "==> 3/3 构建 HevSocks5Tunnel.xcframework"
if [ ! -d Frameworks/HevSocks5Tunnel.xcframework ]; then
  rm -rf /tmp/hev-socks5-tunnel
  git clone --recursive --depth 1 https://github.com/heiher/hev-socks5-tunnel /tmp/hev-socks5-tunnel
  (cd /tmp/hev-socks5-tunnel && ./build-apple.sh)
  HEV_XCFW=$(find /tmp/hev-socks5-tunnel -maxdepth 3 -type d -name "HevSocks5Tunnel.xcframework" | head -n 1)
  if [ -z "$HEV_XCFW" ]; then
    echo "错误：未找到编译产物 HevSocks5Tunnel.xcframework" >&2
    exit 1
  fi
  cp -R "$HEV_XCFW" Frameworks/
fi

echo "完成（mio $MIO_VERSION）。打开 MioApp.xcodeproj，配置签名后 Run 到真机。"
