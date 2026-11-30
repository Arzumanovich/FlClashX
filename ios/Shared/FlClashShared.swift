import Foundation

/// What the app and its packet tunnel extension agree on: the App Group they
/// share, where the extension's core keeps its files, the journal the app
/// leaves for the extension to boot from, and the IPC message format.
enum FlClashShared {
    /// Set per build from the APP_GROUP_ID build setting (see Info.plist).
    static var appGroup: String {
        Bundle.main.object(forInfoDictionaryKey: "FlClashAppGroup") as? String ?? ""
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
    static let extensionMemoryLimit: Int64 = 40 << 20
}

/// The app → extension messages carried by NETunnelProviderSession.
enum TunnelMessage: UInt8 {
    /// Payload: a core method call as JSON. Reply: the core's response.
    case invoke = 1
    /// No payload. Reply: the queued core events, each as a big-endian
    /// UInt32 length followed by that many bytes.
    case pollEvents = 2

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

    init() {}

    init(json: [String: Any]) {
        initParams = json["initParams"] as? [String: Any]
        setupParams = json["setupParams"] as? [String: Any]
        updateParams = json["updateParams"] as? [String: Any]
        picks = json["picks"] as? [[String: Any]] ?? []
        vpnOptions = json["vpnOptions"] as? [String: Any]
    }

    var json: [String: Any] {
        var json: [String: Any] = ["picks": picks]
        json["initParams"] = initParams
        json["setupParams"] = setupParams
        json["updateParams"] = updateParams
        json["vpnOptions"] = vpnOptions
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
