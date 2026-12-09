import FlClashCore
import Flutter
import NetworkExtension
import UIKit

/// Answers the `com.follow.clashx/service` and `/core` channels lib/plugins
/// service.dart talks to, the contract Android's ServicePlugin answers.
///
/// Two cores run: the app's own (parsing, validation, offline work, home in
/// the app sandbox) and the packet tunnel extension's (the running config).
/// While the tunnel is connected, runtime calls go to the extension and state
/// changes go to both; the journal in the App Group lets the extension rebuild
/// the app core's state whenever it starts.
final class CorePlugin: NSObject {
    private static var instance: CorePlugin?

    static func register(with registry: FlutterPluginRegistry) {
        guard instance == nil,
              let registrar = registry.registrar(forPlugin: "FlClashCorePlugin")
        else {
            return
        }
        // Before the journal loads: a new build starts from its own setup.
        StaleData.cleanIfNewBuild()
        instance = CorePlugin(messenger: registrar.messenger())
    }

    private static let packageName = "com.follow.clashx"

    /// Calls that read the app's own files or touch only the app core.
    private static let appCoreMethods: Set<String> = [
        "initClash", "getIsInit", "shutdown", "validateConfig", "decryptConfig",
        "validateProxies", "validateFilters", "convertProxies", "encodeShareLinks",
        "decodeShareLinks", "getConfig", "getProfileBase", "getProfileOutbounds",
        "buildProfile", "dumpRuleSet", "compileRuleSet", "clearEffect",
    ]
    /// State both cores must agree on.
    private static let mirroredMethods: Set<String> = [
        "setupConfig", "updateConfig", "changeProxy", "startLog", "stopLog", "setHostActive",
    ]
    /// The extension opens its listeners with the tunnel, and the app core
    /// must never bind the extension's ports.
    private static let listenerMethods: Set<String> = ["startListener", "stopListener"]
    /// Calls that go out to the network. While the tunnel comes up they wait:
    /// the app core would dial the server and the new tunnel would swallow
    /// the connection (REALITY authentication failed, EOF on rule sets).
    private static let networkMethods: Set<String> = [
        "asyncTestDelay", "outboundIp", "serviceCheck", "updateGeoData", "updateExternalProvider",
        "watchRoute",
    ]

    private let serviceChannel: FlutterMethodChannel
    private let coreChannel: FlutterMethodChannel

    private var manager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?
    private var lastStatus: NEVPNStatus = .invalid
    private var journal = TunnelJournal.load() ?? TunnelJournal()
    private var appHomeDir: String?
    private var commandRevision = 0
    private var pollTimer: Timer?
    private var polling = false
    private var logging = false
    private var hostActive: Any?
    private var features = FeatureSettings.load()
    private var activityTimer: Timer?
    /// The app core answered initClash.
    private var appCoreReady = false
    /// The app core holds a config: Flutter's setup, or the journal replayed.
    private var appCoreConfigured = false
    /// A start of ours is under way.
    private var tunnelStarting = false
    /// Network calls held while the tunnel comes up.
    private var heldCalls: [() -> Void] = []

    /// Coming up or going down: either way, which core will answer is not
    /// settled yet, and a call sent now fails within milliseconds.
    private var tunnelComingUp: Bool {
        if tunnelStarting { return true }
        let status = manager?.connection.status ?? .invalid
        return status == .connecting || status == .reasserting || status == .disconnecting
    }
    /// Whether the tunnel's core answered runtime calls at the last status.
    private var tunnelAnswering = false

    private var tunnelSession: NETunnelProviderSession? {
        guard let session = manager?.connection as? NETunnelProviderSession,
              session.status == .connected
        else {
            return nil
        }
        return session
    }

    private init(messenger: FlutterBinaryMessenger) {
        serviceChannel = FlutterMethodChannel(
            name: "\(Self.packageName)/service",
            binaryMessenger: messenger
        )
        coreChannel = FlutterMethodChannel(
            name: "\(Self.packageName)/core",
            binaryMessenger: messenger
        )
        super.init()
        serviceChannel.setMethodCallHandler { [weak self] call, result in
            self?.handleService(call, result)
        }
        coreChannel.setMethodCallHandler { [weak self] call, result in
            self?.handleCore(call, result)
        }
        CoreBridge.setEventListener { [weak self] data in
            DispatchQueue.main.async {
                // The extension's events describe the running config; the app
                // core's mirrored setups would only repeat them.
                guard let self, self.tunnelSession == nil else { return }
                self.sendEvent(data)
            }
        }
    }

    // MARK: Service channel

    private func handleService(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        if !Self.quietServiceMethods.contains(call.method) {
            appDebug("service \(call.method)")
        }
        switch call.method {
        case "init":
            loadManager { [weak self] in
                self?.refreshStatus()
                result("")
            }
        case "syncState":
            syncState(call.arguments as? String)
            result("")
        case "start":
            commandRevision = call.arguments as? Int ?? commandRevision
            start { result($0) }
        case "stop":
            commandRevision = call.arguments as? Int ?? commandRevision
            stop { result($0) }
        case "restart":
            commandRevision = call.arguments as? Int ?? commandRevision
            stop { [weak self] _ in
                guard let self else { return result(false) }
                self.start { result($0) }
            }
        case "shutdown":
            result(true)
        case "getIosFeatures":
            result(Self.jsonText(FeatureSettings.load()))
        case "setIosFeatures":
            setFeatures(call.arguments as? String)
            result("")
        case "authenticate":
            Authenticator.authenticate(reason: call.arguments as? String ?? "FlClashX") { result($0) }
        case "getIosStatus":
            result(Self.jsonText(TunnelStatus.load()))
        case "getExitHistory":
            result(Self.jsonText(ExitHistory.load()))
        case "getDailySummary":
            let days = DailySummary.all().map { ["day": $0.day, "counts": $0.counts] as [String: Any] }
            let data = try? JSONSerialization.data(withJSONObject: days)
            result(data.flatMap { String(data: $0, encoding: .utf8) } ?? "[]")
        case "clearIosHistory":
            ExitHistory.clear()
            DailySummary.clear()
            result("")
        case "iosLog":
            if let line = call.arguments as? String {
                FlLog.debug("app", "flutter: \(line)")
            }
            result("")
        case "shareIosLogs":
            shareLogs { result($0) }
        case "shareFile":
            guard let path = call.arguments as? String, FileManager.default.fileExists(atPath: path) else {
                return result(false)
            }
            presentShareSheet(URL(fileURLWithPath: path)) { result($0) }
        case "getIosCapabilities":
            // Live Activities need the widget extension, which only builds
            // with its own App ID and profile.
            result(Self.jsonText(["liveActivities": Self.supportsLiveActivities]))
        case "takeFreshBuild":
            // Once per new build: Flutter drops its applied md5 and runs a
            // full setup instead of trusting the deleted files.
            result(StaleData.takeFreshBuild())
        case "resetCoreCache":
            resetCoreCache { result($0) }
        case "getRunTime":
            if let date = manager?.connection.connectedDate, manager?.connection.status == .connected {
                result(Int(date.timeIntervalSince1970 * 1000))
            } else {
                result(0)
            }
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    /// "Reset core cache" in Diagnostics: only with the tunnel down, its core
    /// would keep the deleted files open.
    private func resetCoreCache(_ completion: @escaping (Bool) -> Void) {
        loadManager { [weak self] in
            guard let self else { return completion(false) }
            let status = self.manager?.connection.status ?? .invalid
            guard status == .disconnected || status == .invalid else {
                self.appLog("reset core cache: refused, tunnel status \(status.rawValue)")
                return completion(false)
            }
            StaleData.clean(reason: "reset from Diagnostics")
            // Only the core's files go: the launch params stay, or the next
            // start has no profile to bring up until the app restarts. The
            // files the setup reads are copied into the group again.
            var kept = self.journal
            if let appSetup = kept.appSetupParams {
                let tunnelParams = self.groupSetupParams(appSetup)
                kept.setupParams = tunnelParams
                kept.setupDigest = TunnelJournal.setupDigest(
                    tunnelParams, configFile: Self.configFile(of: tunnelParams)
                )
            } else {
                kept.setupDigest = nil
            }
            self.journal = kept
            self.saveJournal()
            self.appLog("reset core cache: launch params kept (init \(kept.initParams != nil), "
                + "setup \(kept.setupParams != nil), picks \(kept.picks.count))")
            completion(true)
        }
    }

    // MARK: Test log

    /// Polled every second or so; the log would hold little else.
    private static let quietServiceMethods: Set<String> = ["getRunTime", "getIosStatus", "iosLog"]
    private static let quietCoreMethods: Set<String> = [
        "getTraffic", "getTotalTraffic", "getConnections", "getConnectionCount", "getMemoryStats",
        "getIsInit", "getRunTime", "getProxies", "asyncTestDelay", "message",
    ]

    private func appLog(_ message: String) {
        FlLog.info("app", message)
    }

    private func appDebug(_ message: @autoclosure () -> String) {
        FlLog.debug("app", message())
    }

    private func startCoreFileLog() {
        if FlLog.isDetailed, let url = FlLog.url("app-core.log") {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            _ = MobileStartFileLog(url.path)
        } else {
            MobileStopFileLog()
        }
    }

    /// Flutter's own day files in the app home share no folder with the rest;
    /// together with the App Group's logs (FlLog.totalLimit) the logs stay
    /// under 10 MB, the oldest file going first.
    private static let flutterLogLimit: UInt64 = 4 << 20

    private func trimLogs() {
        FlLog.trim()
        guard let appHomeDir else { return }
        let folder = URL(fileURLWithPath: appHomeDir).appendingPathComponent("logs", isDirectory: true)
        DispatchQueue.global(qos: .utility).async {
            // Today's newest file is the one Flutter writes to.
            let newest = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey]
            ))?.filter { $0.pathExtension == "log" }.max {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return a < b
            }
            let freed = FlLog.trimFolder(folder, limit: Self.flutterLogLimit) { file in
                file == newest ? .keep : .delete
            }
            if freed > 0 {
                FlLog.info("app", "flutter logs: \(freed) bytes of old files removed")
            }
        }
    }

    private static func describe(_ status: NEVPNStatus) -> String {
        switch status {
        case .invalid: return "invalid"
        case .disconnected: return "disconnected"
        case .connecting: return "connecting"
        case .connected: return "connected"
        case .reasserting: return "reasserting"
        case .disconnecting: return "disconnecting"
        @unknown default: return "unknown \(status.rawValue)"
        }
    }

    /// Everything the test log holds, with a note on the device and the
    /// tunnel's files, zipped and handed to the share sheet.
    private func shareLogs(_ completion: @escaping (Bool) -> Void) {
        FlLog.flush()
        let manager = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        let folder = manager.temporaryDirectory.appendingPathComponent("FlClashX-logs-\(stamp)", isDirectory: true)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        if let directory = FlLog.directory,
           let files = try? manager.contentsOfDirectory(atPath: directory.path) {
            for file in files {
                try? manager.copyItem(
                    at: directory.appendingPathComponent(file),
                    to: folder.appendingPathComponent(file)
                )
            }
        }
        // The app's own log (Flutter's), today's and yesterday's files.
        if let appHomeDir {
            let logs = URL(fileURLWithPath: appHomeDir).appendingPathComponent("logs", isDirectory: true)
            let recent = (try? manager.contentsOfDirectory(at: logs, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in recent where file.pathExtension == "log" {
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, Date().timeIntervalSince(modified) < 2 * 86_400 {
                    try? manager.copyItem(at: file, to: folder.appendingPathComponent("flutter-\(file.lastPathComponent)"))
                }
            }
        }
        for name in ["features.json", "status.json"] {
            if let source = FlClashShared.containerURL?.appendingPathComponent(name) {
                try? manager.copyItem(at: source, to: folder.appendingPathComponent(name))
            }
        }
        let report = diagnostics()
        try? report.data(using: .utf8)?.write(to: folder.appendingPathComponent("diagnostics.txt"))
        appLog("log shared: \(folder.lastPathComponent)")

        var zipURL: URL?
        var coordinatorError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinatorError) { zipped in
            let target = manager.temporaryDirectory.appendingPathComponent("FlClashX-logs-\(stamp).zip")
            try? manager.removeItem(at: target)
            if (try? manager.copyItem(at: zipped, to: target)) != nil {
                zipURL = target
            }
        }
        presentShareSheet(zipURL ?? folder, completion)
    }

    private func presentShareSheet(_ item: URL, _ completion: @escaping (Bool) -> Void) {
        DispatchQueue.main.async {
            let root = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }.first { $0.isKeyWindow }?.rootViewController
            guard var controller = root else {
                completion(false)
                return
            }
            while let presented = controller.presentedViewController { controller = presented }
            let sheet = UIActivityViewController(activityItems: [item], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = controller.view
            sheet.popoverPresentationController?.sourceRect = CGRect(
                x: controller.view.bounds.midX, y: controller.view.bounds.midY, width: 0, height: 0
            )
            controller.present(sheet, animated: true)
            completion(true)
        }
    }

    private func diagnostics() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        var lines = [
            "FlClashX \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))",
            "iOS \(UIDevice.current.systemVersion), \(UIDevice.current.model)",
            "time \(Date())",
            "app group \(FlClashShared.appGroup), available \(FlClashShared.containerURL != nil)",
            "vpn status \(Self.describe(manager?.connection.status ?? .invalid)), "
                + "configured \(manager != nil), enabled \(manager?.isEnabled ?? false)",
            "kill switch in configuration \((manager?.protocolConfiguration as? NETunnelProviderProtocol)?.includeAllNetworks ?? false)",
            "journal: init \(journal.initParams != nil), setup \(journal.setupParams != nil), "
                + "update \(journal.updateParams != nil), picks \(journal.picks.count)",
            "",
            "core home in the group:",
        ]
        if let home = FlClashShared.coreHomeURL,
           let paths = try? FileManager.default.subpathsOfDirectory(atPath: home.path) {
            for path in paths.sorted() {
                let attributes = try? FileManager.default.attributesOfItem(atPath: home.appendingPathComponent(path).path)
                guard attributes?[.type] as? FileAttributeType != .typeDirectory else { continue }
                let size = (attributes?[.size] as? NSNumber)?.intValue ?? -1
                let date = (attributes?[.modificationDate] as? Date).map { "\($0)" } ?? ""
                lines.append("  \(path) \(size) \(date)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: iOS features

    private static func jsonText<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder.flclash.encode(value) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func setFeatures(_ arguments: String?) {
        guard let data = arguments?.data(using: .utf8),
              let next = try? JSONDecoder().decode(FeatureSettings.self, from: data)
        else {
            return
        }
        let previous = features
        features = next
        next.save()
        FlLog.refresh()
        appLog("features changed: \(Self.featureDiff(previous, next))")
        startCoreFileLog()
        if next.notifyDrop && !previous.notifyDrop {
            Notifier.requestAuthorization()
        }
        if next.noLogs {
            ExitHistory.clear()
            DailySummary.clear()
            MobileStopFileLog()
            FlLog.clear()
            if let url = FlClashShared.extensionLogURL {
                try? FileManager.default.removeItem(at: url)
            }
        }
        if let session = tunnelSession {
            try? session.sendProviderMessage(TunnelMessage.encode(.featuresChanged)) { _ in }
        }
        // The kill switch lives in the VPN configuration; the tunnel picks it
        // up at its next start, which Flutter asks for.
        if next.killSwitch != previous.killSwitch, let manager,
           let configuration = manager.protocolConfiguration {
            applyKillSwitch(configuration)
            manager.saveToPreferences { error in
                if let error {
                    NSLog("FlClashX: saving the kill switch failed: %@", error.localizedDescription)
                }
            }
        }
        syncLiveActivity()
    }

    private static func featureDiff(_ previous: FeatureSettings, _ next: FeatureSettings) -> String {
        func pairs(_ value: FeatureSettings) -> [String: String] {
            guard let data = try? JSONEncoder().encode(value),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                return [:]
            }
            return json.mapValues { "\($0)" }
        }
        let before = pairs(previous)
        let after = pairs(next)
        let changed = after.keys.sorted().filter { before[$0] != after[$0] }.map { "\($0)=\(after[$0] ?? "")" }
        return changed.isEmpty ? "none" : changed.joined(separator: ", ")
    }

    private func applyKillSwitch(_ configuration: NEVPNProtocol) {
        configuration.includeAllNetworks = features.killSwitch
        // AirDrop, AirPlay and the printer stay reachable with it on.
        configuration.excludeLocalNetworks = true
    }

    private static let supportsLiveActivities =
        Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool ?? false

    private func syncLiveActivity() {
        guard Self.supportsLiveActivities else { return }
        let connected = manager?.connection.status == .connected
        appDebug("live activity sync: connected \(connected), enabled \(features.liveActivity)")
        LiveActivityController.sync(connected: connected, features: features)
        if connected && features.liveActivity {
            guard activityTimer == nil else { return }
            activityTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
                guard let self else { return }
                LiveActivityController.sync(
                    connected: self.manager?.connection.status == .connected,
                    features: self.features
                )
            }
        } else {
            activityTimer?.invalidate()
            activityTimer = nil
        }
    }

    private func syncState(_ arguments: String?) {
        guard let data = arguments?.data(using: .utf8),
              let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return
        }
        if let vpnOptions = state["vpnOptions"] as? [String: Any] {
            journal.vpnOptions = vpnOptions
            saveJournal()
        }
    }

    // MARK: Tunnel lifecycle

    private var packetTunnelBundle: Bundle? {
        guard let directory = Bundle.main.builtInPlugInsURL,
              let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return nil }
        return urls.filter { $0.pathExtension == "appex" }.compactMap { Bundle(url: $0) }.first {
            let extensionInfo = $0.object(forInfoDictionaryKey: "NSExtension") as? [String: Any]
            return extensionInfo?["NSExtensionPointIdentifier"] as? String == "com.apple.networkextension.packet-tunnel"
        }
    }

    private var providerBundleIdentifier: String {
        packetTunnelBundle?.bundleIdentifier ?? ((Bundle.main.bundleIdentifier ?? Self.packageName) + ".PacketTunnel")
    }

    private func showStartFailure(_ message: String) {
        appLog("start failure: \(message)")
        DispatchQueue.main.async {
            let root = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }.first { $0.isKeyWindow }?.rootViewController
            guard var controller = root else { return }
            while let presented = controller.presentedViewController { controller = presented }
            let alert = UIAlertController(title: "VPN diagnostics", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            controller.present(alert, animated: true)
        }
    }

    private func describeError(_ error: Error?) -> String {
        guard let error else { return "No system error returned" }
        let nsError = error as NSError
        return "\(nsError.domain) (\(nsError.code)): \(nsError.localizedDescription)"
    }

    private func loadManager(_ completion: @escaping () -> Void) {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    NSLog("FlClashX: loading the VPN configuration failed: %@", error.localizedDescription)
                }
                let identifier = self.providerBundleIdentifier
                let existing = managers?.first {
                    ($0.protocolConfiguration as? NETunnelProviderProtocol)?
                        .providerBundleIdentifier == identifier
                }
                if let existing {
                    self.adopt(existing)
                }
                completion()
            }
        }
    }

    private func adopt(_ manager: NETunnelProviderManager) {
        self.manager = manager
        if let statusObserver {
            NotificationCenter.default.removeObserver(statusObserver)
        }
        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: manager.connection,
            queue: .main
        ) { [weak self] _ in
            self?.refreshStatus()
        }
    }

    /// Creates or re-enables the configuration; the first save is what shows
    /// the system's "Add VPN Configuration" prompt.
    private func prepareManager(_ completion: @escaping (NETunnelProviderManager?, Error?) -> Void) {
        loadManager { [weak self] in
            guard let self else { return }
            let manager = self.manager ?? NETunnelProviderManager()
            let configuration = (manager.protocolConfiguration as? NETunnelProviderProtocol)
                ?? NETunnelProviderProtocol()
            let needsSave = self.manager == nil || !manager.isEnabled
                || configuration.providerBundleIdentifier != self.providerBundleIdentifier
                || configuration.includeAllNetworks != self.features.killSwitch
            guard needsSave else {
                completion(manager, nil)
                return
            }
            configuration.providerBundleIdentifier = self.providerBundleIdentifier
            configuration.serverAddress = "FlClashX"
            self.applyKillSwitch(configuration)
            manager.protocolConfiguration = configuration
            manager.localizedDescription = "FlClashX"
            manager.isEnabled = true
            manager.saveToPreferences { error in
                if let error {
                    DispatchQueue.main.async { completion(nil, error) }
                    return
                }
                // A configuration just saved has to be reloaded before it starts.
                manager.loadFromPreferences { error in
                    DispatchQueue.main.async {
                        if error == nil {
                            self.adopt(manager)
                        }
                        completion(error == nil ? manager : nil, error)
                    }
                }
            }
        }
    }

    private func start(_ done: @escaping (Bool) -> Void) {
        let started = Date()
        appLog("vpn start requested: status \(Self.describe(manager?.connection.status ?? .invalid)), "
            + "kill switch \(features.killSwitch)")
        let completion: (Bool) -> Void = { [weak self] ok in
            self?.appLog("vpn start \(ok ? "done" : "failed") in \(FlLog.since(started)), "
                + "status \(Self.describe(self?.manager?.connection.status ?? .invalid))")
            self?.tunnelStarting = false
            self?.releaseHeldCalls()
            done(ok)
        }
        if manager?.connection.status == .connected {
            completion(true)
            return
        }
        tunnelStarting = true
        guard packetTunnelBundle?.bundleIdentifier != nil else {
            showStartFailure("PacketTunnel extension missing or invalid.")
            completion(false)
            return
        }
        guard FlClashShared.containerURL != nil else {
            let signed = AppSignature.applicationGroups()
            showStartFailure(
                "App Group unavailable: \(FlClashShared.appGroup). "
                    + "Signed with: \(signed.isEmpty ? "no App Groups" : signed.joined(separator: ", ")). "
                    + "Check signing and App Groups entitlement."
            )
            completion(false)
            return
        }
        guard journal.initParams != nil, journal.setupParams != nil else {
            showStartFailure("No applied profile to start the tunnel with.")
            completion(false)
            return
        }
        do {
            try journal.save()
        } catch {
            showStartFailure("Saving tunnel journal failed: \(describeError(error))")
            completion(false)
            return
        }
        prepareManager { [weak self] manager, error in
            guard let self else { completion(false); return }
            guard let manager else {
                self.showStartFailure("VPN configuration refused: \(self.describeError(error))")
                completion(false)
                return
            }
            self.appDebug("configuration ready in \(FlLog.since(started)), starting the tunnel")
            do {
                try manager.connection.startVPNTunnel()
            } catch {
                self.showStartFailure("Starting tunnel failed: \(self.describeError(error))")
                completion(false)
                return
            }
            self.waitForStatus(manager, until: [.connected, .disconnected, .invalid], timeout: 60) {
                let status = $0
                if status != .connected {
                    let context = "VPN status: \(status.rawValue); provider: \(self.providerBundleIdentifier)"
                    if #available(iOS 16.0, *) {
                        manager.connection.fetchLastDisconnectError { error in
                            self.showStartFailure("\(context)\n\(self.describeError(error))")
                        }
                    } else {
                        self.showStartFailure(context)
                    }
                }
                completion(status == .connected)
            }
        }
    }

    private func stop(_ completion: @escaping (Bool) -> Void) {
        appLog("vpn stop requested: status \(Self.describe(manager?.connection.status ?? .invalid))")
        guard let manager, manager.connection.status != .disconnected,
              manager.connection.status != .invalid
        else {
            completion(true)
            return
        }
        let started = Date()
        manager.connection.stopVPNTunnel()
        waitForStatus(manager, until: [.disconnected, .invalid], timeout: 20) { [weak self] status in
            self?.appLog("vpn stop: \(Self.describe(status)) after \(FlLog.since(started))")
            completion(true)
        }
    }

    private func waitForStatus(
        _ manager: NETunnelProviderManager,
        until statuses: Set<NEVPNStatus>,
        timeout: TimeInterval,
        _ completion: @escaping (NEVPNStatus) -> Void
    ) {
        var observer: NSObjectProtocol?
        var finished = false
        let finish = { (status: NEVPNStatus) in
            guard !finished else { return }
            finished = true
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
            completion(status)
        }
        observer = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: manager.connection,
            queue: .main
        ) { _ in
            let status = manager.connection.status
            if statuses.contains(status) {
                finish(status)
            }
        }
        // No check of the status as it stands: right after startVPNTunnel it
        // still reads disconnected. Its changes arrive on this (main) queue,
        // so none can slip in before the observer.
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            finish(manager.connection.status)
        }
    }

    private func refreshStatus() {
        let status = manager?.connection.status ?? .invalid
        let previous = lastStatus
        lastStatus = status
        if status != previous {
            appLog("vpn status: \(Self.describe(previous)) → \(Self.describe(status))")
            if status == .disconnected || status == .invalid, #available(iOS 16.0, *) {
                manager?.connection.fetchLastDisconnectError { [weak self] error in
                    guard let error else { return }
                    self?.appLog("last disconnect error: \(self?.describeError(error) ?? "")")
                }
            }
        }
        if status == .connected || status == .disconnected || status == .invalid {
            releaseHeldCalls()
        }
        if status == .connected, previous != .connected {
            resyncTunnel()
            startPolling()
            replayJournalIntoAppCore()
        } else if status != .connected {
            stopPolling()
        }
        if status != previous, status == .connected || status == .disconnected || status == .invalid {
            syncLiveActivity()
        }
        // The core that answers changed: Flutter reads the route again from
        // it before it judges any answer (another core, other counters).
        if status == .connected || status == .disconnected || status == .invalid {
            let answering = status == .connected
            if answering != tunnelAnswering {
                tunnelAnswering = answering
                appLog("core switched to the \(answering ? "tunnel's" : "app's")")
                serviceChannel.invokeMethod("coreSwitched", arguments: answering)
            }
        }
        let wasRunning = previous == .connected || previous == .connecting || previous == .reasserting
        if wasRunning, status == .disconnected || status == .invalid {
            serviceChannel.invokeMethod("stopped", arguments: commandRevision)
        }
    }

    /// Log streaming and host activity are per-core switches the journal does
    /// not carry; a fresh extension core hears the app's current ones.
    private func resyncTunnel() {
        if logging {
            sendToTunnel(CoreBridge.call("startLog", nil)) { _ in }
        }
        if let hostActive {
            sendToTunnel(CoreBridge.call("setHostActive", hostActive)) { _ in }
        }
    }

    // MARK: Core channel

    private func handleCore(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        guard call.method == "invokeMethod",
              let text = call.arguments as? String,
              let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = json["method"] as? String
        else {
            result(FlutterMethodNotImplemented)
            return
        }
        let started = Date()
        let logged = FlLog.isDetailed && !Self.quietCoreMethods.contains(method)
        if logged {
            appDebug("core \(method)\(tunnelSession == nil ? "" : " (tunnel up)")")
        }
        let reply: (Data?) -> Void = { [weak self] data in
            if logged {
                let answer = data.map { "\($0.count) bytes" } ?? "no answer"
                self?.appDebug("core \(method): \(answer) in \(FlLog.since(started))")
            }
            DispatchQueue.main.async {
                result(data.map { FlutterStandardTypedData(bytes: $0) })
            }
        }
        let arguments = json["arguments"]

        if Self.listenerMethods.contains(method) {
            reply(Self.response(id: json["id"], result: true))
            return
        }
        if method == "initClash", let params = arguments as? [String: Any] {
            recordInit(params)
            appCoreReady = false
            appCoreConfigured = false
            CoreBridge.invoke(text) { [weak self] data in
                reply(data)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.appCoreReady = true
                    self.replayJournalIntoAppCore()
                }
            }
            return
        }
        if Self.appCoreMethods.contains(method) {
            CoreBridge.invoke(text) { reply($0) }
            return
        }
        if method == "setupConfig" {
            appCoreConfigured = true
            setupConfig(text, arguments, json: json, reply)
            return
        }
        if Self.mirroredMethods.contains(method) {
            let tunnelCall = record(method, arguments, json: json) ?? text
            if tunnelSession == nil {
                CoreBridge.invoke(text) { reply($0) }
                return
            }
            CoreBridge.invoke(text) { _ in }
            sendToTunnel(tunnelCall, fallback: text, reply)
            return
        }
        if Self.networkMethods.contains(method), tunnelComingUp {
            holdCall { [weak self] in
                guard let self else { return reply(nil) }
                if self.tunnelSession == nil {
                    CoreBridge.invoke(text) { reply($0) }
                } else {
                    self.sendToTunnel(text, fallback: text, reply)
                }
            }
            return
        }
        if tunnelSession == nil {
            CoreBridge.invoke(text) { reply($0) }
        } else {
            sendToTunnel(text, fallback: text, reply)
        }
    }

    /// Runs once the tunnel is up or down, 30 s at the latest.
    private func holdCall(_ call: @escaping () -> Void) {
        var done = false
        let once = {
            guard !done else { return }
            done = true
            call()
        }
        heldCalls.append(once)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: once)
    }

    private func releaseHeldCalls() {
        guard !tunnelComingUp, !heldCalls.isEmpty else { return }
        let calls = heldCalls
        heldCalls = []
        appDebug("released \(calls.count) network calls held while the tunnel came up or went down")
        calls.forEach { $0() }
    }

    private func recordInit(_ params: [String: Any]) {
        appHomeDir = params["home-dir"] as? String
        trimLogs()
        startCoreFileLog()
        appLog("core init, \(FlLog.memory)")
        var tunnelParams = params
        if let home = FlClashShared.coreHomeURL {
            try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            tunnelParams["home-dir"] = home.path
        }
        journal.initParams = tunnelParams
        saveJournal()
    }

    /// Records a state change for the extension; returns the call to send it,
    /// when that differs from the app core's.
    private func record(_ method: String, _ arguments: Any?, json: [String: Any]) -> String? {
        // The tunnel records its own picks (failover, auto-select) on disk.
        if let onDisk = TunnelJournal.load() {
            journal.picks = onDisk.picks
        }
        switch method {
        case "updateConfig":
            journal.updateParams = arguments as? [String: Any]
            saveJournal()
        case "changeProxy":
            if let params = arguments as? [String: Any] {
                journal.recordPick(params)
                saveJournal()
            }
        case "startLog":
            logging = true
        case "stopLog":
            logging = false
        case "setHostActive":
            hostActive = arguments
        default:
            break
        }
        return nil
    }

    /// A setup goes to the app core and, while the tunnel runs, to the
    /// extension's, unless the extension already holds this very setup: a
    /// second load of the same config is the peak that killed the tunnel on
    /// starts with auto-connect, right after its own start had loaded it.
    private func setupConfig(_ text: String, _ arguments: Any?, json: [String: Any], _ reply: @escaping (Data?) -> Void) {
        if let onDisk = TunnelJournal.load() {
            journal.picks = onDisk.picks
        }
        guard let params = arguments as? [String: Any] else {
            CoreBridge.invoke(text) { reply($0) }
            return
        }
        let tunnelParams = groupSetupParams(params)
        let digest = TunnelJournal.setupDigest(tunnelParams, configFile: Self.configFile(of: tunnelParams))
        let running = FlClashShared.readTunnelSetupDigest()
        let session = tunnelSession
        let unchanged = session != nil && digest != nil && digest == running
        journal.setupParams = tunnelParams
        journal.appSetupParams = params
        journal.setupDigest = digest
        if !unchanged {
            journal.picks = []
        }
        saveJournal()
        if session == nil {
            CoreBridge.invoke(text) { reply($0) }
            return
        }
        if unchanged {
            appLog("setupConfig: the tunnel already runs this config, sent to the app core only")
            CoreBridge.invoke(text) { reply($0) }
            return
        }
        appLog("setupConfig: a new config for the tunnel")
        CoreBridge.invoke(text) { _ in }
        var tunnelCall = json
        tunnelCall["arguments"] = tunnelParams
        // Whatever the extension held is replaced now, or unknown if it fails.
        FlClashShared.writeTunnelSetupDigest(nil)
        sendToTunnel(tunnelCall.jsonString ?? text) { data in
            guard let data else {
                // No answer from the extension: the app core answers, as
                // before, and the next setup goes to the tunnel again.
                CoreBridge.invoke(text) { reply($0) }
                return
            }
            if CoreBridge.errorMessage(data) == nil {
                FlClashShared.writeTunnelSetupDigest(digest)
            }
            reply(data)
        }
    }

    /// The config file a setup reads: the profile base, or the config.yaml
    /// the core's home holds.
    private static func configFile(of params: [String: Any]) -> URL? {
        if let base = params["base"] as? [String: Any], let path = base["path"] as? String {
            return URL(fileURLWithPath: path)
        }
        return FlClashShared.coreHomeURL?.appendingPathComponent("config.yaml")
    }

    /// The app opened while the tunnel runs: Flutter skips its setup (the
    /// saved digest says the config is applied), so the app core would stay
    /// empty and answer for the tunnel once it stops. It takes the journal's
    /// state instead: setup, update, then the picks.
    private func replayJournalIntoAppCore() {
        guard appCoreReady, !appCoreConfigured,
              manager?.connection.status == .connected,
              let setupParams = journal.appSetupParams ?? journal.setupParams
        else {
            return
        }
        appCoreConfigured = true
        if let onDisk = TunnelJournal.load() {
            journal.picks = onDisk.picks
        }
        let updateParams = journal.updateParams
        let picks = journal.picks
        let started = Date()
        appLog("app core: replaying the tunnel's journal (update \(updateParams != nil), picks \(picks.count))")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let response = CoreBridge.invokeSync(CoreBridge.call("setupConfig", setupParams), timeout: 90)
            if let message = CoreBridge.errorMessage(response) {
                self?.appLog("app core replay: setup failed: \(message)")
                DispatchQueue.main.async { self?.appCoreConfigured = false }
                return
            }
            if let updateParams {
                _ = CoreBridge.invokeSync(CoreBridge.call("updateConfig", updateParams), timeout: 30)
            }
            for pick in picks {
                _ = CoreBridge.invokeSync(CoreBridge.call("changeProxy", pick), timeout: 10)
            }
            self?.appLog("app core replay: done in \(FlLog.since(started)), \(FlLog.memory)")
        }
    }

    /// The extension cannot read the app's sandbox, so the files a setup reads
    /// are copied into the group and the setup is pointed at the copies.
    private func groupSetupParams(_ params: [String: Any]) -> [String: Any] {
        guard let home = FlClashShared.coreHomeURL else { return params }
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let mirrorStart = Date()
        mirrorHomeToGroup(home)
        appDebug("files mirrored to the group in \(FlLog.since(mirrorStart))")
        var tunnelParams = params
        if var base = params["base"] as? [String: Any], let path = base["path"] as? String {
            let copy = home.appendingPathComponent("profile-base.yaml")
            if Self.copyFile(from: path, to: copy) {
                base["path"] = copy.path
                tunnelParams["base"] = base
            }
        } else if let appHomeDir {
            let source = (appHomeDir as NSString).appendingPathComponent("config.yaml")
            _ = Self.copyFile(from: source, to: home.appendingPathComponent("config.yaml"))
        }
        return tunnelParams
    }

    /// On iOS the config names provider files, the profiles that serve as
    /// providers and the rule sets of the resources page by paths relative to
    /// the core's home, and the geo databases sit in the home itself. The
    /// tunnel's core has its own home in the group and cannot read the app's,
    /// so what the app already has is mirrored there; whatever is missing the
    /// tunnel downloads itself.
    private func mirrorHomeToGroup(_ home: URL) {
        guard let appHomeDir else { return }
        let source = URL(fileURLWithPath: appHomeDir, isDirectory: true)
        for name in ["GEOIP.metadb", "ASN.mmdb", "GEOIP.dat", "GEOSITE.dat"] {
            Self.mirrorFile(source.appendingPathComponent(name), to: home.appendingPathComponent(name))
        }
        for directory in ["profiles", "providers"] {
            Self.mirrorTree(
                source.appendingPathComponent(directory, isDirectory: true),
                to: home.appendingPathComponent(directory, isDirectory: true)
            )
        }
    }

    private static func mirrorTree(_ source: URL, to destination: URL) {
        let manager = FileManager.default
        guard let subpaths = try? manager.subpathsOfDirectory(atPath: source.path) else { return }
        for subpath in subpaths {
            let file = source.appendingPathComponent(subpath)
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: file.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue
            else {
                continue
            }
            mirrorFile(file, to: destination.appendingPathComponent(subpath))
        }
    }

    /// Copies unless the group already has this file or a newer one (the
    /// tunnel's own download).
    private static func mirrorFile(_ source: URL, to destination: URL) {
        let key: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let sourceDate = try? source.resourceValues(forKeys: key).contentModificationDate else {
            return
        }
        if let destinationDate = try? destination.resourceValues(forKeys: key).contentModificationDate,
           destinationDate >= sourceDate {
            return
        }
        let manager = FileManager.default
        do {
            try manager.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if manager.fileExists(atPath: destination.path) {
                try manager.removeItem(at: destination)
            }
            try manager.copyItem(at: source, to: destination)
        } catch {
            NSLog("FlClashX: mirroring %@ for the tunnel failed: %@", source.lastPathComponent, error.localizedDescription)
        }
    }

    private static func copyFile(from source: String, to destination: URL) -> Bool {
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: source))
            try data.write(to: destination, options: .atomic)
            return true
        } catch {
            NSLog("FlClashX: copying %@ for the tunnel failed: %@", source, error.localizedDescription)
            return false
        }
    }

    private func saveJournal() {
        do {
            try journal.save()
        } catch {
            NSLog("FlClashX: saving the tunnel journal failed: %@", error.localizedDescription)
        }
    }

    // MARK: Tunnel IPC

    private func sendToTunnel(_ call: String, fallback: String? = nil, _ reply: @escaping (Data?) -> Void) {
        guard let session = tunnelSession, let payload = call.data(using: .utf8) else {
            if let fallback {
                CoreBridge.invoke(fallback) { reply($0) }
            } else {
                reply(nil)
            }
            return
        }
        // A call sent as the app goes to the background would freeze with it
        // and answer only when the app comes back, hours later.
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "core call") {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        let finish: (Data?) -> Void = { data in
            reply(data)
            DispatchQueue.main.async {
                if task != .invalid {
                    UIApplication.shared.endBackgroundTask(task)
                    task = .invalid
                }
            }
        }
        do {
            try session.sendProviderMessage(TunnelMessage.encode(.invoke, payload)) { response in
                if let response {
                    finish(response)
                } else if let fallback {
                    CoreBridge.invoke(fallback) { finish($0) }
                } else {
                    finish(nil)
                }
            }
        } catch {
            if let fallback {
                CoreBridge.invoke(fallback) { finish($0) }
            } else {
                finish(nil)
            }
        }
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.pollEvents()
        }
        pollEvents()
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        polling = false
    }

    private func pollEvents() {
        guard !polling, let session = tunnelSession else { return }
        polling = true
        do {
            try session.sendProviderMessage(TunnelMessage.encode(.pollEvents)) { [weak self] response in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.polling = false
                    guard let response else { return }
                    for event in TunnelMessage.unframe(response) {
                        self.sendEvent(event)
                    }
                }
            }
        } catch {
            polling = false
        }
    }

    private func sendEvent(_ data: Data) {
        serviceChannel.invokeMethod("event", arguments: FlutterStandardTypedData(bytes: data))
    }

    private static func response(id: Any?, result: Any) -> Data? {
        var response: [String: Any] = ["result": result]
        response["id"] = id
        return try? JSONSerialization.data(withJSONObject: response)
    }
}

/// Files a previous build left that the new one must not trust: the tunnel's
/// journal and setup digest, the extension core's config, cache and the rule
/// sets it downloaded or compacted. Subscriptions, profiles, node picks and
/// settings live in Flutter's database and stay; so do the GEO databases and
/// the profile copies in the core home.
enum StaleData {
    private static let buildKey = "flclashx.lastBuild"
    private static var freshBuild = false

    static var currentBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    static func cleanIfNewBuild() {
        guard let defaults = UserDefaults(suiteName: FlClashShared.appGroup) else { return }
        let build = currentBuild
        let previous = defaults.string(forKey: buildKey)
        guard previous != build else { return }
        clean(reason: "build \(previous ?? "none") -> \(build)")
        defaults.set(build, forKey: buildKey)
        freshBuild = true
    }

    /// True once after a new build's first launch.
    static func takeFreshBuild() -> Bool {
        defer { freshBuild = false }
        return freshBuild
    }

    static func clean(reason: String) {
        let fileManager = FileManager.default
        var targets: [URL?] = [FlClashShared.journalURL, FlClashShared.tunnelSetupDigestURL]
        if let home = FlClashShared.coreHomeURL {
            targets += [
                home.appendingPathComponent("config.yaml"),
                home.appendingPathComponent("cache.db"),
                home.appendingPathComponent("providers", isDirectory: true),
                home.appendingPathComponent("profiles", isDirectory: true)
                    .appendingPathComponent("providers", isDirectory: true),
            ]
        }
        var removed: [String] = []
        for case let url? in targets where fileManager.fileExists(atPath: url.path) {
            if (try? fileManager.removeItem(at: url)) != nil {
                removed.append(url.lastPathComponent)
            }
        }
        FlLog.info("app", "stale data (\(reason)): removed \(removed.isEmpty ? "nothing" : removed.joined(separator: ", "))")
    }
}
