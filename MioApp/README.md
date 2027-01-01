# Mio iOS 客户端（Xcode 工程）

类似小火箭的最小 iOS 客户端：粘贴 `mio://` 链接，点连接，全局流量走 Mio 节点。

**核心版本：orgmio/mio v2.4.4（Protocol 4.1.9，Ed25519 密钥）。** 旧协议（v1.0.2）的节点链接已失效，须在升级后的面板里重新复制链接粘贴；手机里之前保存的旧链接也要替换。包内不再预填默认节点，也不再自带预编译的 MioCore.xcframework（旧核心已移除，防止误用旧协议），构建前必须先跑 `build-core.sh` 生成新核心。

## 架构

```
iOS 全局流量
  → PacketTunnel 扩展（NEPacketTunnelProvider，虚拟网卡 TUN）
  → HevSocks5Tunnel（tun2socks，把 IP 包转成 SOCKS5）
  → MioCore（Go 写的 Mio 客户端，gomobile 编译，本地 SOCKS5 127.0.0.1:10808）
  → Mio 服务端（v2.4.4 节点，TCP/QUIC 自动切换）
```

- `MioApp/`：SwiftUI 界面 + VPN 配置管理（自动识别内置扩展 Bundle ID、清理过期配置、读取扩展错误）
- `PacketTunnel/`：隧道扩展，启动 MioCore + tun2socks，全域 DNS `1.1.1.1`/`8.8.8.8`，MTU 1280，Mio 服务器所有 IPv4 自动排除在隧道外防回环
- `Shared/`：主 App 与扩展共享的配置、节点解析与沙盒错误存储（不依赖 App Groups）
- `core/miocore.go`：Mio 客户端的 gomobile 封装（Start/Stop）
- `build-core.sh`：在 Mac 上一键构建两个 xcframework

## 权限要求（与 ProxyApp 一致）

1. **付费 Apple Developer 账号**（免费个人账号不支持 NetworkExtension）。
2. 主 App 与 `PacketTunnel` 两个 App ID 只需开启：
   - **Network Extensions**（`packet-tunnel-provider`）
   - **Personal VPN**（`allow-vpn`）
   - **无需配置 App Groups**。
3. **只能真机运行**，iOS 模拟器不支持 TUN 虚拟网卡。

## 构建步骤（在你的 Mac 上）

前置：Xcode、Go >= 1.27.5（mio v2.4.4 源码要求）、git。

```bash
# 在本目录（仓库的 MioApp/）执行
bash build-core.sh        # 生成 Frameworks/MioCore.xcframework 和 HevSocks5Tunnel.xcframework
open MioApp.xcodeproj
```

然后在 Xcode 里：

1. 在两个 target（`MioApp`、`PacketTunnel`）的 **Signing & Capabilities** 里选择你的 Team（或切换 Manual 并选对应描述文件）
2. 将两个 target 的 Bundle ID 改成你账号下对应的 ID（例如 `com.yourname.mioios` 和 `com.yourname.mioios.PacketTunnel`）
   - **无需再手动修改 Swift 代码**，`MioConfig.tunnelBundleIdentifier` 会自动扫描内置 `.appex` 获取扩展 Bundle ID
3. 连接 iPhone，选择真机目标后 Run

## 未签名 IPA（一条命令）

不想开 Xcode 界面时，在 Mac 上一条命令生成未签名 IPA：

```bash
# 在本目录（仓库的 MioApp/）执行
bash build-unsigned-ipa.sh
```

- 脚本会自动检查 `xcodebuild`；`Frameworks/MioCore.xcframework` 不存在时先跑 `build-core.sh` 构建核心，然后免签名编译 Release 并打包，产物为同目录下的 **`MioApp-unsigned.ipa`**（含 `PacketTunnel.appex`）。构建日志在 `build/xcodebuild-unsigned.log`，失败时把日志发回排查。
- **未签名 IPA 不能直接安装**，须用 AltStore / SideStore / 自签工具签名后安装。签名时**必须保留 NetworkExtension entitlement**（`packet-tunnel-provider` + `allow-vpn`），主 App 和 `PacketTunnel` 扩展都要带，否则 VPN 扩展起不来、点连接没反应。免费个人账号不支持 NetworkExtension，签名账号仍需付费 Apple Developer。

## 说明

- 扩展内存上限约 50MB，Go runtime + QUIC 够用，避免往扩展里塞大资源。
- 断开时扩展会停 tun2socks 和 MioCore；系统杀扩展时流量自动恢复直连。
- 若启动或运行期报错，主界面会自动拉取扩展侧的真实错误信息并支持长按复制。
