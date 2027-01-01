import Foundation
import NetworkExtension

@MainActor
final class VPNManager: ObservableObject {
    @Published private(set) var status: NEVPNStatus = .disconnected
    @Published private(set) var isBusy: Bool = false
    @Published private(set) var activeNodeName: String?
    @Published private(set) var lastError: String?

    private var manager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?
    private var connectTask: Task<Void, Never>?
    private var userInitiatedDisconnect = false

    init() {
        MioSandboxStorage.prepareDirectories()
        observeVPNStatus()
    }

    deinit {
        if let statusObserver {
            NotificationCenter.default.removeObserver(statusObserver)
        }
    }

    var isConnectedOrConnecting: Bool {
        status == .connected || status == .connecting || status == .reasserting
    }

    var statusText: String {
        if isBusy {
            return "正在启动隧道..."
        }
        switch status {
        case .connected:
            if let name = activeNodeName, !name.isEmpty {
                return "已连接 · \(name)"
            }
            return "已连接"
        case .connecting, .reasserting:
            return "连接中..."
        case .disconnecting:
            return "断开中..."
        default:
            return "未连接"
        }
    }

    func load() {
        Task { await loadTunnelManager() }
    }

    func connect(link: String) {
        lastError = nil
        userInitiatedDisconnect = false
        connectTask?.cancel()
        connectTask = Task {
            await startConnection(link: link)
        }
    }

    func disconnect() {
        userInitiatedDisconnect = true
        connectTask?.cancel()
        connectTask = nil
        isBusy = false
        manager?.connection.stopVPNTunnel()
    }

    // MARK: - Private

    private func startConnection(link: String) async {
        isBusy = true
        defer { isBusy = false }

        do {
            let node = try MioNode.parse(link)
            UserDefaults.standard.set(node.rawLink, forKey: MioConfig.UserDefaultsKeys.mioLink)
            activeNodeName = node.name
            try Task.checkCancellation()

            let tunnelManager = try await ensureTunnelManager()
            let proto = (tunnelManager.protocolConfiguration as? NETunnelProviderProtocol)
                ?? NETunnelProviderProtocol()
            proto.providerBundleIdentifier = MioConfig.tunnelBundleIdentifier
            proto.serverAddress = node.host
            proto.providerConfiguration = node.providerConfiguration

            tunnelManager.protocolConfiguration = proto
            tunnelManager.localizedDescription = "Mio (\(node.name))"
            tunnelManager.isEnabled = true

            try await tunnelManager.saveToPreferences()
            try await tunnelManager.loadFromPreferences()

            try tunnelManager.connection.startVPNTunnel(options: node.tunnelStartOptions)
            self.manager = tunnelManager
            self.lastError = nil
        } catch is CancellationError {
            // User cancelled before tunnel started.
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    private func ensureTunnelManager() async throws -> NETunnelProviderManager {
        let targetBundleID = MioConfig.tunnelBundleIdentifier
        if let manager,
           (manager.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == targetBundleID {
            return manager
        }

        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        var matchedManager: NETunnelProviderManager?
        for existing in managers {
            let existingBundleID = (existing.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
            if existingBundleID == targetBundleID, matchedManager == nil {
                matchedManager = existing
            } else {
                // Remove stale VPN configurations left behind by old Bundle IDs.
                try? await existing.removeFromPreferences()
            }
        }

        if let matchedManager {
            self.manager = matchedManager
            updateStatus(from: matchedManager.connection.status)
            return matchedManager
        }

        let newManager = NETunnelProviderManager()
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = targetBundleID
        proto.serverAddress = "Mio"
        newManager.protocolConfiguration = proto
        newManager.localizedDescription = "Mio"
        newManager.isEnabled = true
        try await newManager.saveToPreferences()
        try await newManager.loadFromPreferences()
        self.manager = newManager
        return newManager
    }

    private func loadTunnelManager() async {
        do {
            let targetBundleID = MioConfig.tunnelBundleIdentifier
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            if let existing = managers.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == targetBundleID
            }) {
                self.manager = existing
                if let cfg = (existing.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration,
                   let name = cfg[MioConfig.ProviderKeys.name] as? String, !name.isEmpty {
                    self.activeNodeName = name
                }
                updateStatus(from: existing.connection.status)
            }
        } catch {
            // Simulator or unprovisioned entitlement may throw NEVPNError; keep UI usable.
        }
    }

    private func observeVPNStatus() {
        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            guard let connection = notification.object as? NEVPNConnection else { return }
            Task { @MainActor in
                if let manager = self.manager, connection !== manager.connection {
                    return
                }
                self.updateStatus(from: connection.status)
            }
        }
    }

    private func updateStatus(from newStatus: NEVPNStatus) {
        self.status = newStatus
        switch newStatus {
        case .connected:
            self.userInitiatedDisconnect = false
            self.lastError = nil
        case .disconnected, .invalid:
            if !userInitiatedDisconnect {
                Task { await fetchTunnelErrorIfAny() }
            }
            userInitiatedDisconnect = false
        default:
            break
        }
    }

    private func fetchTunnelErrorIfAny() async {
        guard let connection = manager?.connection else { return }

        if let session = connection as? NETunnelProviderSession,
           let message = await sendProviderMessage(session: session, message: MioConfig.ProviderMessages.lastError),
           !message.isEmpty {
            self.lastError = message
            _ = await sendProviderMessage(session: session, message: MioConfig.ProviderMessages.clearError)
            return
        }

        if let disconnectError = await fetchDisconnectError(connection: connection) {
            let nsError = disconnectError as NSError
            let isBenignNEVPNError = nsError.domain == NEVPNErrorDomain
                && nsError.code == NEVPNError.configurationDisabled.rawValue
            if !isBenignNEVPNError {
                self.lastError = disconnectError.localizedDescription
            }
        }
    }

    private func sendProviderMessage(
        session: NETunnelProviderSession,
        message: String,
        timeout: TimeInterval = 5.0
    ) async -> String? {
        guard let payload = message.data(using: .utf8) else { return nil }
        let responseData: Data? = await withCheckedContinuation { continuation in
            let box = ProviderMessageContinuationBox(continuation)
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
            timer.schedule(deadline: .now() + max(0.5, timeout))
            timer.setEventHandler {
                box.resume(returning: nil)
            }
            timer.resume()

            do {
                try session.sendProviderMessage(payload) { data in
                    timer.cancel()
                    box.resume(returning: data)
                }
            } catch {
                timer.cancel()
                box.resume(returning: nil)
            }
        }

        guard let responseData,
              let text = String(data: responseData, encoding: .utf8),
              !text.isEmpty else {
            return nil
        }
        return text
    }

    private func fetchDisconnectError(connection: NEVPNConnection) async -> Error? {
        await withCheckedContinuation { continuation in
            connection.fetchLastDisconnectError { error in
                continuation.resume(returning: error)
            }
        }
    }
}

private final class ProviderMessageContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data?, Never>?

    init(_ continuation: CheckedContinuation<Data?, Never>) {
        self.continuation = continuation
    }

    func resume(returning value: Data?) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }
}
