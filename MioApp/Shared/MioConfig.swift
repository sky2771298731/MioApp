import Foundation

enum MioConfig {
    private static let fallbackAppBundleIdentifier = "com.peng.mioios"
    private static let packetTunnelExtensionPoint = "com.apple.networkextension.packet-tunnel"

    static var appBundleIdentifier: String {
        if Bundle.main.bundleURL.pathExtension == "appex" {
            let tunnelID = tunnelBundleIdentifier
            if let dotIndex = tunnelID.lastIndex(of: ".") {
                return String(tunnelID[..<dotIndex])
            }
            return fallbackAppBundleIdentifier
        }
        return Bundle.main.bundleIdentifier ?? fallbackAppBundleIdentifier
    }

    /// Dynamically discovers the embedded PacketTunnel `.appex` Bundle ID so changing
    /// Bundle IDs in Xcode does not require manual code edits.
    static var tunnelBundleIdentifier: String {
        if Bundle.main.bundleURL.pathExtension == "appex",
           let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
            return bundleID
        }
        if let embeddedID = embeddedPacketTunnelBundleIdentifier(in: .main) {
            return embeddedID
        }
        return "\(appBundleIdentifier).PacketTunnel"
    }

    private static func embeddedPacketTunnelBundleIdentifier(in hostBundle: Bundle) -> String? {
        guard let plugInsURL = hostBundle.builtInPlugInsURL,
              let contents = try? FileManager.default.contentsOfDirectory(
                  at: plugInsURL,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              ) else {
            return nil
        }

        for url in contents where url.pathExtension == "appex" {
            guard let extensionBundle = Bundle(url: url),
                  let nsExtension = extensionBundle.infoDictionary?["NSExtension"] as? [String: Any],
                  let pointID = nsExtension["NSExtensionPointIdentifier"] as? String,
                  pointID == packetTunnelExtensionPoint,
                  let bundleID = extensionBundle.bundleIdentifier,
                  !bundleID.isEmpty else {
                continue
            }
            return bundleID
        }

        return nil
    }

    enum UserDefaultsKeys {
        static let mioLink = "mioLink"
    }

    enum ProviderKeys {
        static let link = "link"
        static let name = "name"
        static let host = "host"
        static let port = "port"
        static let dest = "dest"
        static let publicKey = "publicKey"
    }

    enum ProviderMessages {
        static let lastError = "lastError"
        static let clearError = "clearError"
    }
}

struct MioNode: Equatable, Sendable {
    let rawLink: String
    let name: String
    let host: String
    let port: Int
    let dest: String
    let publicKey: String

    static func parse(_ raw: String) throws -> MioNode {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed),
              comps.scheme?.lowercased() == "mio",
              let host = comps.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty,
              let port = comps.port,
              (1...65535).contains(port) else {
            throw NSError(
                domain: "Mio",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "只支持 mio:// 链接，且需包含有效主机与端口"]
            )
        }

        let query = Dictionary(
            uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        guard let dest = query["dest"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !dest.isEmpty,
              let pub = query["public_key"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !pub.isEmpty else {
            throw NSError(
                domain: "Mio",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "链接缺少 dest 或 public_key"]
            )
        }

        // mio v2.4.4: public_key is a 43-char unpadded base64url Ed25519 key.
        let base64URL = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard pub.count == 43, pub.unicodeScalars.allSatisfy({ base64URL.contains($0) }) else {
            throw NSError(
                domain: "Mio",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "public_key 格式不对，请粘贴 mio v2.4.4 面板重新复制的节点链接（旧链接已失效）"]
            )
        }

        let fragment = comps.fragment?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (fragment?.isEmpty == false) ? fragment! : host
        return MioNode(
            rawLink: trimmed,
            name: resolvedName,
            host: host,
            port: port,
            dest: dest,
            publicKey: pub
        )
    }

    var providerConfiguration: [String: Any] {
        [
            MioConfig.ProviderKeys.link: rawLink,
            MioConfig.ProviderKeys.name: name,
            MioConfig.ProviderKeys.host: host,
            MioConfig.ProviderKeys.port: port,
            MioConfig.ProviderKeys.dest: dest,
            MioConfig.ProviderKeys.publicKey: publicKey
        ]
    }

    var tunnelStartOptions: [String: NSObject] {
        [
            MioConfig.ProviderKeys.link: rawLink as NSString,
            MioConfig.ProviderKeys.name: name as NSString,
            MioConfig.ProviderKeys.host: host as NSString,
            MioConfig.ProviderKeys.port: NSNumber(value: port),
            MioConfig.ProviderKeys.dest: dest as NSString,
            MioConfig.ProviderKeys.publicKey: publicKey as NSString
        ]
    }

    static func resolve(
        options: [String: NSObject]?,
        providerConfiguration: [String: Any]?
    ) throws -> MioNode {
        if let link = options?[MioConfig.ProviderKeys.link] as? String, !link.isEmpty {
            return try parse(link)
        }
        if let node = fromDictionary(options) {
            return node
        }
        if let link = providerConfiguration?[MioConfig.ProviderKeys.link] as? String, !link.isEmpty {
            return try parse(link)
        }
        if let node = fromDictionary(providerConfiguration) {
            return node
        }
        throw NSError(
            domain: MioConfig.tunnelBundleIdentifier,
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "缺少节点配置，请先在主界面点击连接"]
        )
    }

    private static func fromDictionary(_ dict: [String: Any]?) -> MioNode? {
        guard let dict,
              let host = dict[MioConfig.ProviderKeys.host] as? String, !host.isEmpty,
              let dest = dict[MioConfig.ProviderKeys.dest] as? String, !dest.isEmpty,
              let publicKey = dict[MioConfig.ProviderKeys.publicKey] as? String, !publicKey.isEmpty else {
            return nil
        }

        let port: Int?
        if let intPort = dict[MioConfig.ProviderKeys.port] as? Int {
            port = intPort
        } else if let numPort = dict[MioConfig.ProviderKeys.port] as? NSNumber {
            port = numPort.intValue
        } else {
            port = nil
        }

        guard let validPort = port, (1...65535).contains(validPort) else {
            return nil
        }

        let name = (dict[MioConfig.ProviderKeys.name] as? String) ?? host
        let rawLink = (dict[MioConfig.ProviderKeys.link] as? String)
            ?? "mio://\(host):\(validPort)?dest=\(dest)&public_key=\(publicKey)#\(name)"

        return MioNode(
            rawLink: rawLink,
            name: name,
            host: host,
            port: validPort,
            dest: dest,
            publicKey: publicKey
        )
    }
}

enum MioSandboxStorage {
    static var baseDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    static var workingDirectory: URL {
        baseDirectory.appendingPathComponent("Working", isDirectory: true)
    }

    static var lastErrorFileURL: URL {
        workingDirectory.appendingPathComponent("last-tunnel-error.txt")
    }

    static func prepareDirectories() {
        try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
    }
}
