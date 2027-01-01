import Foundation
import NetworkExtension
import os.log
import MioCore
import HevSocks5Tunnel

/// Packet tunnel: TUN packets -> HevSocks5Tunnel (tun2socks)
/// -> MioCore SOCKS5 on 127.0.0.1:10808 -> Mio server.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let logger = Logger(subsystem: MioConfig.tunnelBundleIdentifier, category: "PacketTunnel")
    private let stateLock = NSLock()
    private var lastErrorMessage: String?
    private var isStopping = false
    private var tun2SocksRunning = false

    override func startTunnel(options: [String: NSObject]?) async throws {
        MioSandboxStorage.prepareDirectories()
        clearLastError()
        setStopping(false)

        let providerConfig = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration
        let node: MioNode
        do {
            node = try MioNode.resolve(options: options, providerConfiguration: providerConfig)
        } catch {
            throw recordAndWrapError(error.localizedDescription)
        }

        // 1. Start the Mio client core (local SOCKS5 on 127.0.0.1:10808).
        var startError: NSError?
        let started = MiocoreStart(node.host, Int64(node.port), node.dest, node.publicKey, &startError)
        if !started || startError != nil {
            throw recordAndWrapError("启动 MioCore 失败: \(startError?.localizedDescription ?? "未知错误")")
        }

        // 2. Configure the tunnel interface. All resolved IPv4 addresses of the Mio server
        //    must bypass the tunnel so its own outbound traffic does not loop back in.
        let serverIPs = resolveIPv4Addresses(node.host)
        let remoteAddress = serverIPs.first ?? "127.0.0.1"
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: remoteAddress)
        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.255.255.0"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        if !serverIPs.isEmpty {
            ipv4.excludedRoutes = serverIPs.map {
                NEIPv4Route(destinationAddress: $0, subnetMask: "255.255.255.255")
            }
        }
        settings.ipv4Settings = ipv4

        let dnsSettings = NEDNSSettings(servers: ["1.1.1.1", "8.8.8.8"])
        dnsSettings.matchDomains = [""]
        dnsSettings.matchDomainsNoSearch = true
        settings.dnsSettings = dnsSettings
        settings.mtu = 1280

        do {
            try await setTunnelNetworkSettings(settings)
        } catch {
            MiocoreStop()
            throw recordAndWrapError("配置 TUN 网络失败: \(error.localizedDescription)")
        }

        // 3. Locate the TUN file descriptor and start tun2socks.
        guard let tunFd = resolveTunnelFileDescriptor() else {
            MiocoreStop()
            throw recordAndWrapError("无法获取 TUN 文件描述符")
        }

        startTun2Socks(tunFd: tunFd)
        logger.info("Mio PacketTunnel started for \(node.host, privacy: .public):\(node.port)")
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {
        logger.info("Mio PacketTunnel stopping, reason: \(reason.rawValue)")
        setStopping(true)
        if isTun2SocksRunning() {
            hev_socks5_tunnel_quit()
        }
        MiocoreStop()
        try? await Task.sleep(nanoseconds: 100 * NSEC_PER_MSEC)
    }

    override func handleAppMessage(_ messageData: Data) async -> Data? {
        guard let message = String(data: messageData, encoding: .utf8) else {
            return nil
        }
        switch message {
        case MioConfig.ProviderMessages.lastError:
            let err = currentLastError()
                ?? (try? String(contentsOf: MioSandboxStorage.lastErrorFileURL, encoding: .utf8))
            return err?.data(using: .utf8)
        case MioConfig.ProviderMessages.clearError:
            clearLastError()
            return "ok".data(using: .utf8)
        default:
            return nil
        }
    }

    // MARK: - Private

    private func startTun2Socks(tunFd: Int32) {
        let config = """
        tunnel:
          mtu: 1280
        socks5:
          port: 10808
          address: 127.0.0.1
          udp: 'udp'
        misc:
          task-stack-size: 20480
          log-level: warn
        """

        setTun2SocksRunning(true)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let bytes = Array(config.utf8)
            let result = bytes.withUnsafeBufferPointer { buf -> Int32 in
                guard let base = buf.baseAddress else { return -1 }
                return hev_socks5_tunnel_main_from_str(base, UInt32(bytes.count), tunFd)
            }

            guard let self else { return }
            self.setTun2SocksRunning(false)

            if result != 0 && !self.checkIsStopping() {
                MiocoreStop()
                let err = self.recordAndWrapError("tun2socks 异常退出 (code: \(result))")
                self.cancelTunnelWithError(err)
            }
        }
    }

    private func resolveTunnelFileDescriptor() -> Int32? {
        if let tunFd = packetFlow.value(forKeyPath: "socket.fileDescriptor") as? Int32, tunFd >= 0 {
            return tunFd
        }
        return findUtunFileDescriptor()
    }

    /// Fallback lookup scanning open `AF_SYSTEM` sockets for `utun` in case KVC lookup changes.
    private func findUtunFileDescriptor() -> Int32? {
        let sysprotoControl: Int32 = 2
        let utunOptIfname: Int32 = 2
        var buf = [CChar](repeating: 0, count: Int(IFNAMSIZ))

        for fd: Int32 in 0..<1024 {
            var addr = sockaddr()
            var addrLen = socklen_t(MemoryLayout<sockaddr>.size)
            guard getpeername(fd, &addr, &addrLen) == 0,
                  addr.sa_family == sa_family_t(AF_SYSTEM) else {
                continue
            }
            var len = socklen_t(buf.count)
            if getsockopt(fd, sysprotoControl, utunOptIfname, &buf, &len) == 0 {
                let name = String(cString: buf)
                if name.hasPrefix("utun") {
                    return fd
                }
            }
        }
        return nil
    }

    private func resolveIPv4Addresses(_ host: String) -> [String] {
        var ipv4Addr = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &ipv4Addr) }) == 1 {
            return [host]
        }

        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_INET,
            ai_socktype: SOCK_STREAM,
            ai_protocol: 0,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else {
            return []
        }
        defer { freeaddrinfo(first) }

        var ips: [String] = []
        var seen = Set<String>()
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let info = current {
            if let aiAddr = info.pointee.ai_addr {
                var addr = aiAddr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    $0.pointee.sin_addr
                }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let ip = String(cString: buf)
                    if seen.insert(ip).inserted {
                        ips.append(ip)
                    }
                }
            }
            current = info.pointee.ai_next
        }
        return ips
    }

    private func setStopping(_ value: Bool) {
        stateLock.lock()
        isStopping = value
        stateLock.unlock()
    }

    private func checkIsStopping() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isStopping
    }

    private func setTun2SocksRunning(_ value: Bool) {
        stateLock.lock()
        tun2SocksRunning = value
        stateLock.unlock()
    }

    private func isTun2SocksRunning() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return tun2SocksRunning
    }

    private func currentLastError() -> String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return lastErrorMessage
    }

    private func clearLastError() {
        stateLock.lock()
        lastErrorMessage = nil
        stateLock.unlock()
        try? FileManager.default.removeItem(at: MioSandboxStorage.lastErrorFileURL)
    }

    private func recordAndWrapError(_ message: String) -> NSError {
        logger.error("Mio PacketTunnel error: \(message, privacy: .public)")
        stateLock.lock()
        lastErrorMessage = message
        stateLock.unlock()
        try? message.write(to: MioSandboxStorage.lastErrorFileURL, atomically: true, encoding: .utf8)
        return NSError(
            domain: MioConfig.tunnelBundleIdentifier,
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
