import Foundation
import UserNotifications

/// The switches on the app's iOS settings page, shared through the App Group
/// with the packet tunnel and the widgets. Flutter owns them: it sends the
/// whole set over the service channel, the app writes features.json, and the
/// extension reads it at each start and on every change while it runs.
struct FeatureSettings: Codable, Equatable {
    /// Status: the exit address and node through the tunnel, shared with the
    /// widgets and the Live Activity.
    var showVpnStatus = true
    /// NEVPNProtocol.includeAllNetworks: nothing leaves outside the tunnel
    /// while it is on or reconnecting.
    var killSwitch = false
    /// DNS hijacked into the core, DoH/DoT refused, IPv6 claimed by the tunnel.
    var leakProtection = false
    /// IPv6 turned off when the node cannot reach IPv6.
    var ipv6Auto = false
    /// Analytics, crash reporting and ad domains refused.
    var blockTrackers = false
    /// IP, DNS and country checked against the node after connecting.
    var connectCheck = false
    /// A node that stops answering is swapped for the fastest one that does.
    var failover = false
    /// The fastest node of the group is picked on its own.
    var autoSelect = false
    /// A notification when the tunnel drops or the exit address changes.
    var notifyDrop = false
    /// Background: the node's ping. Off, failover and auto-select stop too.
    var pingCheck = true
    /// Background: the exit address, kept as history.
    var exitCheck = false
    /// Background: the domains of the day.
    var dailySummary = false
    /// Live Activity / Dynamic Island while connected.
    var liveActivity = false
    /// Background: the ping shown in the Live Activity.
    var liveActivityPing = true
    var faceIdOnOpen = false
    var faceIdOnChange = false
    var hideSecrets = false
    /// No journal, no exit history, no summary is kept.
    var noLogs = false
    /// The detailed log of the test builds: every step of the tunnel, the
    /// cores' debug lines and the app's calls, shared from the iOS page.
    var verboseLog = true
    /// The group failover and auto-select work on: the dashboard's server
    /// group. Empty: the first selector of the profile.
    var primaryGroup = ""

    init() {}

    init(from decoder: Decoder) throws {
        // Every key optional, so a switch added later reads its default.
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = FeatureSettings()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        showVpnStatus = value(.showVpnStatus, defaults.showVpnStatus)
        killSwitch = value(.killSwitch, defaults.killSwitch)
        leakProtection = value(.leakProtection, defaults.leakProtection)
        ipv6Auto = value(.ipv6Auto, defaults.ipv6Auto)
        blockTrackers = value(.blockTrackers, defaults.blockTrackers)
        connectCheck = value(.connectCheck, defaults.connectCheck)
        failover = value(.failover, defaults.failover)
        autoSelect = value(.autoSelect, defaults.autoSelect)
        notifyDrop = value(.notifyDrop, defaults.notifyDrop)
        pingCheck = value(.pingCheck, defaults.pingCheck)
        exitCheck = value(.exitCheck, defaults.exitCheck)
        dailySummary = value(.dailySummary, defaults.dailySummary)
        liveActivity = value(.liveActivity, defaults.liveActivity)
        liveActivityPing = value(.liveActivityPing, defaults.liveActivityPing)
        faceIdOnOpen = value(.faceIdOnOpen, defaults.faceIdOnOpen)
        faceIdOnChange = value(.faceIdOnChange, defaults.faceIdOnChange)
        hideSecrets = value(.hideSecrets, defaults.hideSecrets)
        noLogs = value(.noLogs, defaults.noLogs)
        verboseLog = value(.verboseLog, defaults.verboseLog)
        primaryGroup = value(.primaryGroup, defaults.primaryGroup)
    }

    /// Ping runs only when its switch and something that uses it are on.
    var needsPing: Bool {
        pingCheck && (failover || autoSelect || (liveActivity && liveActivityPing))
    }

    var keepsExitHistory: Bool { exitCheck && !noLogs }

    var keepsSummary: Bool { dailySummary && !noLogs }

    static var url: URL? {
        FlClashShared.containerURL?.appendingPathComponent("features.json")
    }

    static func load() -> FeatureSettings {
        guard let url, let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(FeatureSettings.self, from: data)
        else {
            return FeatureSettings()
        }
        return settings
    }

    func save() {
        guard let url = Self.url, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
        saveGuard()
    }

    /// The core's rules (core/device_guard.go), read at its next config apply.
    func saveGuard() {
        guard let home = FlClashShared.coreHomeURL else { return }
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let guardRules: [String: Any] = [
            "leak-protection": leakProtection,
            "block-trackers": blockTrackers,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: guardRules) {
            try? data.write(to: home.appendingPathComponent("guard.json"), options: .atomic)
        }
    }
}

/// What the tunnel last knew, for the app, the widgets and the Live Activity.
struct TunnelStatus: Codable, Equatable {
    var connected = false
    var connectedSince: Date?
    var group = ""
    var node = ""
    var ip = ""
    var country = ""
    var countryCode = ""
    /// Milliseconds; 0 unknown, negative failed.
    var ping = 0
    var ipv6Disabled = false
    var updated = Date()

    static var url: URL? {
        FlClashShared.containerURL?.appendingPathComponent("status.json")
    }

    static func load() -> TunnelStatus {
        guard let url, let data = try? Data(contentsOf: url),
              let status = try? JSONDecoder.flclash.decode(TunnelStatus.self, from: data)
        else {
            return TunnelStatus()
        }
        return status
    }

    func save() {
        guard let url = Self.url, let data = try? JSONEncoder.flclash.encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// A flag emoji from the two-letter country code.
    var flag: String {
        let code = countryCode.uppercased()
        guard code.count == 2 else { return "" }
        return code.unicodeScalars.compactMap { UnicodeScalar(127_397 + $0.value) }
            .map { String($0) }.joined()
    }
}

/// The exit checks, newest last.
struct ExitRecord: Codable, Equatable {
    var time: Date
    var ip: String
    var country: String
    var countryCode: String
    var node: String
}

enum ExitHistory {
    static let limit = 500

    static var url: URL? {
        FlClashShared.containerURL?.appendingPathComponent("exit-history.json")
    }

    static func load() -> [ExitRecord] {
        guard let url, let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder.flclash.decode([ExitRecord].self, from: data)
        else {
            return []
        }
        return records
    }

    static func append(_ record: ExitRecord) {
        var records = load()
        records.append(record)
        if records.count > limit {
            records.removeFirst(records.count - limit)
        }
        guard let url, let data = try? JSONEncoder.flclash.encode(records) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func clear() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Connections per domain, one file a day, kept a week.
enum DailySummary {
    static let keptDays = 7

    static var directory: URL? {
        FlClashShared.containerURL?.appendingPathComponent("summary", isDirectory: true)
    }

    static func day(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func url(for day: String) -> URL? {
        directory?.appendingPathComponent("\(day).json")
    }

    static func load(_ day: String) -> [String: Int] {
        guard let url = url(for: day), let data = try? Data(contentsOf: url),
              let counts = try? JSONDecoder().decode([String: Int].self, from: data)
        else {
            return [:]
        }
        return counts
    }

    static func save(_ counts: [String: Int], day: String) {
        guard let directory, let url = url(for: day) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(counts) else { return }
        try? data.write(to: url, options: .atomic)
        prune()
    }

    /// Every day on file, newest first, with its counts.
    static func all() -> [(day: String, counts: [String: Int])] {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        else {
            return []
        }
        return files.filter { $0.hasSuffix(".json") }
            .map { String($0.dropLast(5)) }
            .sorted(by: >)
            .map { (day: $0, counts: load($0)) }
    }

    static func prune() {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        else {
            return
        }
        let keep = Set((0..<keptDays).compactMap {
            Calendar.current.date(byAdding: .day, value: -$0, to: Date()).map { day($0) }
        })
        for file in files where file.hasSuffix(".json") && !keep.contains(String(file.dropLast(5))) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
    }

    static func clear() {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}

enum Notifier {
    static func post(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                NSLog("FlClashX: notification failed: %@", error.localizedDescription)
            }
        }
    }

    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
}

/// Strings shown outside Flutter: notifications, the widgets, the Live
/// Activity. Russian when the system is.
enum L10n {
    static var isRussian: Bool {
        Locale.preferredLanguages.first?.hasPrefix("ru") ?? false
    }

    static func text(_ ru: String, _ en: String) -> String {
        isRussian ? ru : en
    }
}

extension JSONDecoder {
    static var flclash: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}

extension JSONEncoder {
    static var flclash: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }
}
