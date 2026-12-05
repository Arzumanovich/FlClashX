import CryptoKit
import Foundation

/// What the app and its packet tunnel extension agree on: the App Group they
/// share, where the extension's core keeps its files, the journal the app
/// leaves for the extension to boot from, and the IPC message format.
enum FlClashShared {
    /// The group this process is actually entitled to. A build re-signed under
    /// another team carries that team's group in its signature, not the one
    /// the APP_GROUP_ID build setting put in Info.plist, so the signature is
    /// asked first; the configured name and group.<app bundle id> follow.
    static let appGroup: String = {
        var candidates = AppSignature.applicationGroups()
        if let configured = Bundle.main.object(forInfoDictionaryKey: "FlClashAppGroup") as? String,
           !configured.isEmpty, !configured.hasPrefix("$(") {
            candidates.append(configured)
        }
        if let appIdentifier = containingAppBundleIdentifier {
            candidates.append("group.\(appIdentifier)")
        }
        let fileManager = FileManager.default
        return candidates.first {
            fileManager.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
        } ?? candidates.first ?? ""
    }()

    /// The app's bundle identifier, from the app or from its extension (which
    /// lives in the app's PlugIns folder).
    private static var containingAppBundleIdentifier: String? {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "appex" else {
            return Bundle.main.bundleIdentifier
        }
        let appURL = bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        return Bundle(url: appURL)?.bundleIdentifier
    }

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    /// The extension core's home: its config copy, providers, geo files and
    /// cache. The app core keeps its own home in the app's sandbox, so the two
    /// never contend for the same files (or for cache.db's lock, which iOS
    /// would punish by killing the suspended app).
    static var coreHomeURL: URL? {
        containerURL?.appendingPathComponent("core", isDirectory: true)
    }

    static var journalURL: URL? {
        containerURL?.appendingPathComponent("journal.json")
    }

    /// The digest of the setup the tunnel's running core holds: written by the
    /// extension after its start and by the app after each setup it sends.
    static var tunnelSetupDigestURL: URL? {
        containerURL?.appendingPathComponent("tunnel-setup.digest")
    }

    static func readTunnelSetupDigest() -> String? {
        guard let url = tunnelSetupDigestURL,
              let text = try? String(contentsOf: url, encoding: .utf8)
        else {
            return nil
        }
        let digest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return digest.isEmpty ? nil : digest
    }

    static func writeTunnelSetupDigest(_ digest: String?) {
        guard let url = tunnelSetupDigestURL else { return }
        if let digest {
            try? digest.data(using: .utf8)?.write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static var extensionLogURL: URL? {
        containerURL?.appendingPathComponent("tunnel.log")
    }

    /// The utun address and DNS Android's VpnService uses (mihomo's own TUN
    /// defaults: 198.18.0.0/15 is benchmarking space no LAN uses).
    static let ipv4Address = "198.18.0.1"
    static let ipv4Mask = "255.255.255.252"
    static let ipv4Prefix = 30
    static let ipv4Dns = "198.18.0.2"
    static let ipv6Address = "fdfe:dcba:9876::1"
    static let ipv6Prefix = 126
    static let ipv6Dns = "fdfe:dcba:9876::2"
    static let defaultMtu = 9000

    /// A packet tunnel provider is terminated past roughly 50 MB; the Go heap
    /// gets the bulk of it and collects hard as it nears the cap.
    static let extensionMemoryLimit: Int64 = 32 << 20
}

/// The app → extension messages carried by NETunnelProviderSession.
enum TunnelMessage: UInt8 {
    /// Payload: a core method call as JSON. Reply: the core's response.
    case invoke = 1
    /// No payload. Reply: the queued core events, each as a big-endian
    /// UInt32 length followed by that many bytes.
    case pollEvents = 2
    /// No payload: features.json changed. No reply.
    case featuresChanged = 3

    static func encode(_ kind: TunnelMessage, _ payload: Data = Data()) -> Data {
        var data = Data([kind.rawValue])
        data.append(payload)
        return data
    }

    static func decode(_ data: Data) -> (TunnelMessage, Data)? {
        guard let first = data.first, let kind = TunnelMessage(rawValue: first) else {
            return nil
        }
        return (kind, data.dropFirst())
    }

    static func frame(_ items: [Data]) -> Data {
        var data = Data()
        for item in items {
            var length = UInt32(item.count).bigEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(item)
        }
        return data
    }

    static func unframe(_ data: Data) -> [Data] {
        var items: [Data] = []
        var index = data.startIndex
        while data.endIndex - index >= 4 {
            let length = data[index..<index + 4].reduce(0) { ($0 << 8) | Int($1) }
            index += 4
            guard data.endIndex - index >= length else { break }
            items.append(data[index..<index + length])
            index += length
        }
        return items
    }
}

/// Everything the extension needs to bring its core to the state of the app's:
/// written by the app before each start and on every state change while the
/// tunnel runs, so a start from Settings or On Demand finds it too.
struct TunnelJournal {
    /// initClash's arguments, home-dir already pointing at coreHomeURL.
    var initParams: [String: Any]?
    /// setupConfig's arguments, file paths already copied into the group.
    var setupParams: [String: Any]?
    /// The latest updateConfig arguments.
    var updateParams: [String: Any]?
    /// changeProxy arguments by group, in the order they were made.
    var picks: [[String: Any]] = []
    /// The VpnOptions SharedState carried.
    var vpnOptions: [String: Any]?
    /// setupConfig's arguments as the app's own core took them, for the app
    /// core to replay when it starts while the tunnel runs.
    var appSetupParams: [String: Any]?
    /// SHA-256 of setupParams and the config file they point at.
    var setupDigest: String?

    init() {}

    init(json: [String: Any]) {
        initParams = json["initParams"] as? [String: Any]
        setupParams = json["setupParams"] as? [String: Any]
        updateParams = json["updateParams"] as? [String: Any]
        picks = json["picks"] as? [[String: Any]] ?? []
        vpnOptions = json["vpnOptions"] as? [String: Any]
        appSetupParams = json["appSetupParams"] as? [String: Any]
        setupDigest = json["setupDigest"] as? String
    }

    var json: [String: Any] {
        var json: [String: Any] = ["picks": picks]
        json["initParams"] = initParams
        json["setupParams"] = setupParams
        json["updateParams"] = updateParams
        json["vpnOptions"] = vpnOptions
        json["appSetupParams"] = appSetupParams
        json["setupDigest"] = setupDigest
        return json
    }

    static func load() -> TunnelJournal? {
        guard let url = FlClashShared.journalURL,
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return TunnelJournal(json: json)
    }

    func save() throws {
        guard let url = FlClashShared.journalURL else {
            throw CocoaError(.fileNoSuchFile)
        }
        let data = try JSONSerialization.data(withJSONObject: json)
        try data.write(to: url, options: .atomic)
    }

    /// Same params and same config file bytes give the same digest.
    static func setupDigest(_ params: [String: Any], configFile: URL?) -> String? {
        guard let paramsData = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]) else {
            return nil
        }
        var hasher = SHA256()
        hasher.update(data: paramsData)
        if let configFile {
            guard let contents = try? Data(contentsOf: configFile) else { return nil }
            hasher.update(data: contents)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Picks reset with every setup: setupParams carries the selections it
    /// starts from, and later picks are replayed on top in order.
    mutating func recordPick(_ arguments: [String: Any]) {
        let group = arguments["group-name"] as? String
        picks.removeAll { ($0["group-name"] as? String) == group }
        picks.append(arguments)
    }
}

extension Dictionary where Key == String, Value == Any {
    var jsonString: String? {
        guard let data = try? JSONSerialization.data(withJSONObject: self) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

/// Reads this process's entitlements from its own code signature: the
/// executable's LC_CODE_SIGNATURE superblob carries them as an XML plist. iOS
/// has no public API that returns them, and Info.plist only says what the build
/// meant to be signed with.
enum AppSignature {
    private static let applicationGroupsKey = "com.apple.security.application-groups"

    static func applicationGroups() -> [String] {
        entitlements()?[applicationGroupsKey] as? [String] ?? []
    }

    static func entitlements() -> [String: Any]? {
        // Mapped, not read: the extension's executable carries the Go core
        // and is larger than its whole memory allowance.
        guard let url = Bundle.main.executableURL,
              let data = try? Data(contentsOf: url, options: .alwaysMapped),
              let slice = arm64Slice(data),
              let signature = codeSignature(data, slice: slice),
              let xml = entitlementsBlob(data, superblob: signature)
        else {
            return nil
        }
        return try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any]
    }

    private static let fatMagic: UInt32 = 0xCAFE_BABE
    private static let machMagic64: UInt32 = 0xFEED_FACF
    private static let cpuTypeARM64: UInt32 = 0x0100_000C
    private static let loadCommandCodeSignature: UInt32 = 0x1D
    private static let superblobMagic: UInt32 = 0xFADE_0CC0
    private static let entitlementsMagic: UInt32 = 0xFADE_7171
    private static let entitlementsSlot: UInt32 = 5

    /// The offset of the 64-bit Mach-O image: the file itself, or its arm64
    /// slice in a universal binary.
    private static func arm64Slice(_ data: Data) -> Int? {
        if data.uint32(at: 0, bigEndian: false) == machMagic64 {
            return 0
        }
        guard data.uint32(at: 0, bigEndian: true) == fatMagic,
              let count = data.uint32(at: 4, bigEndian: true)
        else {
            return nil
        }
        for index in 0..<Int(count) {
            let entry = 8 + index * 20
            if data.uint32(at: entry, bigEndian: true) == cpuTypeARM64,
               let offset = data.uint32(at: entry + 8, bigEndian: true) {
                return Int(offset)
            }
        }
        return nil
    }

    /// The absolute file range of the image's code signature superblob.
    private static func codeSignature(_ data: Data, slice: Int) -> Range<Int>? {
        guard data.uint32(at: slice, bigEndian: false) == machMagic64,
              let count = data.uint32(at: slice + 16, bigEndian: false)
        else {
            return nil
        }
        var command = slice + 32
        for _ in 0..<count {
            guard let kind = data.uint32(at: command, bigEndian: false),
                  let size = data.uint32(at: command + 4, bigEndian: false), size >= 8
            else {
                return nil
            }
            if kind == loadCommandCodeSignature,
               let offset = data.uint32(at: command + 8, bigEndian: false),
               let length = data.uint32(at: command + 12, bigEndian: false) {
                let start = slice + Int(offset)
                let end = start + Int(length)
                return end <= data.count ? start..<end : nil
            }
            command += Int(size)
        }
        return nil
    }

    private static func entitlementsBlob(_ data: Data, superblob: Range<Int>) -> Data? {
        let base = superblob.lowerBound
        guard data.uint32(at: base, bigEndian: true) == superblobMagic,
              let count = data.uint32(at: base + 8, bigEndian: true)
        else {
            return nil
        }
        for index in 0..<Int(count) {
            let entry = base + 12 + index * 8
            guard data.uint32(at: entry, bigEndian: true) == entitlementsSlot,
                  let offset = data.uint32(at: entry + 4, bigEndian: true)
            else {
                continue
            }
            let blob = base + Int(offset)
            guard data.uint32(at: blob, bigEndian: true) == entitlementsMagic,
                  let length = data.uint32(at: blob + 4, bigEndian: true), length > 8,
                  blob + Int(length) <= superblob.upperBound
            else {
                return nil
            }
            return data.subdata(in: (blob + 8)..<(blob + Int(length)))
        }
        return nil
    }
}

private extension Data {
    func uint32(at offset: Int, bigEndian: Bool) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        let start = startIndex + offset
        let value = self[start..<start + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        // The bytes were read most significant first.
        return bigEndian ? value : value.byteSwapped
    }
}
