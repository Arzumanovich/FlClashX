import FlClashCore
import Network
import NetworkExtension

/// Runs the Go core for the tunnel. The app leaves a journal of its core's
/// state in the App Group; the extension replays it (the same quickSetup the
/// Android service runs), hands the core the utun descriptor, and from then on
/// answers the app's core calls over NETunnelProviderSession messages.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let eventQueue = DispatchQueue(label: "flclashx.tunnel.events")
    private var events: [Data] = []
    private var lastPoll = Date.distantPast
    private var listening = false
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String?
    private var features = FeatureSettings.load()
    private var monitor: TunnelMonitor?

    /// Event batches kept for a poll; the oldest go first once it is full.
    private static let maxQueuedEvents = 256
    /// Without a poll this long the app is gone, and so is the listener.
    private static let pollTimeout: TimeInterval = 15
    /// Starts this process has seen: a second one runs on the core the first
    /// one left behind.
    private static var starts = 0
    private static let launched = Date()
    /// The app polls these every second or so; the log would hold little else.
    private static let quietMethods: Set<String> = [
        "getTraffic", "getTotalTraffic", "getConnections", "getConnectionCount", "getMemoryStats",
        "getIsInit", "getProxies", "asyncTestDelay", "message",
    ]

    override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let started = Date()
        Self.starts += 1
        FlLog.refresh()
        FlLog.trim()
        startFileLog()
        log("start requested: start #\(Self.starts) of process \(ProcessInfo.processInfo.processIdentifier), "
            + "up \(Int(Date().timeIntervalSince(Self.launched))) s, \(FlLog.memory), "
            + "on demand \(options?["is-on-demand"] != nil), options \(options?.keys.sorted() ?? [])")
        debug("core home: \(homeListing())")
        MobileSetMemoryLimit(FlClashShared.extensionMemoryLimit)
        MobileSetCompactRules(true)
        guard let journal = TunnelJournal.load(),
              let initParams = journal.initParams,
              let setupParams = journal.setupParams
        else {
            log("start failed: no journal")
            failStart(TunnelError.message("Open FlClashX and pick a profile first."), completionHandler)
            return
        }
        debug("journal: setup keys \(setupParams.keys.sorted()), update \(journal.updateParams != nil), "
            + "picks \(journal.picks.count), vpn options \(journal.vpnOptions?.keys.sorted() ?? [])")
        features = FeatureSettings.load()
        debug("features: \(featureSummary())")
        // Written again here: a start from Settings or On Demand runs no app.
        features.saveGuard()
        let vpn = VpnSettings(journal.vpnOptions ?? [:], features: features)
        debug("vpn: stack \(vpn.stack), ipv6 \(vpn.ipv6), address \(vpn.coreAddress), dns \(vpn.coreDns)")
        setTunnelNetworkSettings(vpn.networkSettings()) { [weak self] error in
            guard let self else { return }
            if let error {
                self.log("network settings failed after \(FlLog.since(started)): \(error.localizedDescription)")
                self.failStart(error, completionHandler)
                return
            }
            self.debug("network settings applied in \(FlLog.since(started))")
            DispatchQueue.global(qos: .userInitiated).async {
                let error = self.bringUpCore(
                    journal: journal,
                    initParams: initParams,
                    setupParams: setupParams,
                    vpn: vpn
                )
                if let error {
                    self.log("start failed after \(FlLog.since(started)): \(error.localizedDescription), \(FlLog.memory)")
                    self.failStart(error, completionHandler)
                    return
                }
                self.log("start done in \(FlLog.since(started)), \(FlLog.memory)")
                FlLog.flush()
                completionHandler(nil)
            }
        }
    }

    private func bringUpCore(
        journal: TunnelJournal,
        initParams: [String: Any],
        setupParams: [String: Any],
        vpn: VpnSettings
    ) -> Error? {
        if let home = FlClashShared.coreHomeURL {
            try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        }
        var step = Date()
        // Until this core holds the journal's setup, nothing it runs is known.
        FlClashShared.writeTunnelSetupDigest(nil)
        log("quickSetup: start, \(FlLog.memory)")
        guard let setupMessage = quickSetup(initParams, setupParams) else {
            log("quickSetup: no answer in \(FlLog.since(step))")
            return TunnelError.message("The core did not answer its setup.")
        }
        if !setupMessage.isEmpty {
            log("setup failed in \(FlLog.since(step)): \(setupMessage)")
            return TunnelError.message(setupMessage)
        }
        log("quickSetup: done in \(FlLog.since(step)), \(FlLog.memory)")
        FlClashShared.writeTunnelSetupDigest(journal.setupDigest)
        if let updateParams = journal.updateParams {
            step = Date()
            let response = CoreBridge.invokeSync(CoreBridge.call("updateConfig", updateParams))
            if let message = CoreBridge.errorMessage(response) {
                log("updateConfig: \(message)")
            }
            log("updateConfig: \(response == nil ? "no answer" : "done") in \(FlLog.since(step)), \(FlLog.memory)")
        }
        applyLogLevel()
        for pick in journal.picks {
            step = Date()
            let response = CoreBridge.invokeSync(CoreBridge.call("changeProxy", pick))
            debug("changeProxy \(pick): \(response == nil ? "no answer" : "done") in \(FlLog.since(step))")
        }
        guard let fd = tunnelFileDescriptor() else {
            log("no tunnel descriptor")
            return TunnelError.message("No tunnel descriptor found.")
        }
        step = Date()
        guard MobileStartIOSTun(fd, vpn.stack, vpn.coreAddress, vpn.coreDns, vpn.coreOptions) else {
            log("startTun rejected in \(FlLog.since(step))")
            return TunnelError.message("The core rejected the tunnel.")
        }
        debug("startTun: done in \(FlLog.since(step)), \(FlLog.memory)")
        startPathMonitor()
        log("tunnel up (fd \(fd), stack \(vpn.stack))")
        let monitor = TunnelMonitor(features: features) { [weak self] in self?.log($0) }
        monitor.start(ipv6: vpn.ipv6)
        self.monitor = monitor
        return nil
    }

    private func quickSetup(_ initParams: [String: Any], _ setupParams: [String: Any]) -> String? {
        guard let initJson = initParams.jsonString, let setupJson = setupParams.jsonString else {
            return "The saved core state is unreadable."
        }
        let semaphore = DispatchSemaphore(value: 0)
        var message: String?
        MobileQuickSetup(initJson, setupJson, CoreResultHandler { data in
            message = String(data: data, encoding: .utf8) ?? ""
            semaphore.signal()
        })
        return semaphore.wait(timeout: .now() + 90) == .success ? message : nil
    }

    override func stopTunnel(
        with reason: NEProviderStopReason,
        completionHandler: @escaping () -> Void
    ) {
        let started = Date()
        log("stop: reason \(reason.rawValue) (\(Self.describe(reason))), \(FlLog.memory)")
        // Nothing here waits on the core or the monitor's queue: the process
        // ends right after, and the next start gets a fresh one, as the system
        // would give it after a crash. A core left half-stopped in a reused
        // process is what kept every later start from coming up.
        monitor?.cancel()
        monitor = nil
        notifyStop(reason)
        pathMonitor?.cancel()
        pathMonitor = nil
        log("stop: done in \(FlLog.since(started)), the process exits")
        FlLog.flush()
        completionHandler()
        exit(0)
    }

    /// A start that failed leaves a core in an unknown state; the process
    /// goes with it once the system has the error.
    private func failStart(_ error: Error, _ completionHandler: @escaping (Error?) -> Void) {
        FlLog.flush()
        completionHandler(error)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
            exit(EXIT_FAILURE)
        }
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        guard let (kind, payload) = TunnelMessage.decode(messageData) else {
            completionHandler?(nil)
            return
        }
        switch kind {
        case .invoke:
            guard let call = String(data: payload, encoding: .utf8) else {
                completionHandler?(nil)
                return
            }
            let method = Self.methodName(call)
            if Self.memoryLoggedMethods.contains(method) {
                // The calls that load configs or rule sets: the peaks that
                // bring the extension near its memory limit.
                let started = Date()
                log("app call \(method): start, \(FlLog.memory)")
                CoreBridge.invoke(call) { [weak self] data in
                    let error = CoreBridge.errorMessage(data).map { ", error: \($0)" } ?? ""
                    self?.log("app call \(method): done in \(FlLog.since(started)), \(FlLog.memory)\(error)")
                    completionHandler?(data)
                }
            } else if FlLog.isDetailed, !Self.quietMethods.contains(method) {
                let started = Date()
                debug("app call \(method)")
                CoreBridge.invoke(call) { [weak self] data in
                    self?.debug("app call \(method): \(data.count) bytes in \(FlLog.since(started))")
                    completionHandler?(data)
                }
            } else {
                CoreBridge.invoke(call) { completionHandler?($0) }
            }
        case .pollEvents:
            completionHandler?(drainEvents())
        case .featuresChanged:
            features = FeatureSettings.load()
            FlLog.refresh()
            debug("features changed: \(featureSummary())")
            startFileLog()
            applyLogLevel()
            monitor?.update(features)
            completionHandler?(nil)
        }
    }

    private static let memoryLoggedMethods: Set<String> = [
        "setupConfig", "updateConfig", "updateExternalProvider", "sideLoadExternalProvider",
        "updateGeoData",
    ]

    override func sleep(completionHandler: @escaping () -> Void) {
        debug("sleep, \(FlLog.memory)")
        // The phone sleeps hundreds of times a day: a free moment to hand
        // the heap's spare pages back.
        MobileFreeMemory()
        completionHandler()
    }

    override func wake() {
        debug("wake, \(FlLog.memory)")
        MobileResetNetwork()
        monitor?.warmUp()
    }

    // MARK: Events

    /// The core encodes events only while someone listens, so the listener is
    /// held only while the app keeps polling.
    private func drainEvents() -> Data {
        eventQueue.sync {
            lastPoll = Date()
            if !listening {
                listening = true
                CoreBridge.setEventListener { [weak self] data in
                    self?.enqueue(data)
                }
            }
            let drained = events
            events.removeAll(keepingCapacity: true)
            return TunnelMessage.frame(drained)
        }
    }

    private func enqueue(_ data: Data) {
        eventQueue.async { [weak self] in
            guard let self else { return }
            if Date().timeIntervalSince(self.lastPoll) > Self.pollTimeout {
                self.listening = false
                self.events.removeAll()
                CoreBridge.setEventListener(nil)
                return
            }
            self.events.append(data)
            if self.events.count > Self.maxQueuedEvents {
                self.events.removeFirst(self.events.count - Self.maxQueuedEvents)
            }
        }
    }

    // MARK: Network changes

    /// Android resets the core's connections when the default network changes;
    /// a path change here is the same moment.
    private func startPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let signature = path.availableInterfaces
                .filter { path.usesInterfaceType($0.type) }
                .map(\.name)
                .joined(separator: ",") + "|\(path.status)"
            if self.lastPathSignature == nil {
                self.lastPathSignature = signature
                return
            }
            guard signature != self.lastPathSignature else { return }
            self.lastPathSignature = signature
            if path.status == .satisfied {
                self.log("network changed: \(signature)")
                MobileResetNetwork()
            } else {
                self.debug("network lost: \(signature)")
            }
        }
        monitor.start(queue: DispatchQueue(label: "flclashx.tunnel.path"))
        pathMonitor = monitor
    }

    // MARK: Notifications

    /// The user's own stop, or a configuration they changed, says nothing;
    /// the rest is the tunnel dropping under them.
    private func notifyStop(_ reason: NEProviderStopReason) {
        guard features.notifyDrop else { return }
        let quiet: Set<NEProviderStopReason> = [
            .userInitiated, .providerDisabled, .configurationDisabled, .configurationRemoved,
            .superceded, .userLogout, .userSwitch, .appUpdate, .sleep,
        ]
        guard !quiet.contains(reason) else { return }
        let body = features.killSwitch
            ? L10n.text("Kill switch держит трафик, пока VPN не поднимется.", "The kill switch holds traffic until the VPN is back.")
            : L10n.text("Трафик идёт без VPN. Причина: \(reason.rawValue).", "Traffic is going out without the VPN. Reason: \(reason.rawValue).")
        Notifier.post(id: "flclashx.drop", title: L10n.text("VPN отключился", "VPN disconnected"), body: body)
    }

    // MARK: Helpers

    private func tunnelFileDescriptor() -> Int32? {
        if let fd = packetFlow.value(forKeyPath: "socket.fileDescriptor") as? Int32, fd > 0 {
            return fd
        }
        let fd = MobileGetTunnelFileDescriptor()
        return fd > 0 ? fd : nil
    }

    private func log(_ message: String) {
        FlLog.info("tunnel", message)
    }

    private func debug(_ message: @autoclosure () -> String) {
        FlLog.debug("tunnel", message())
    }

    /// The core's own log at every level, and the Go runtime's last words,
    /// while the detailed log is on.
    private func startFileLog() {
        if FlLog.isDetailed, let url = FlLog.url("tunnel-core.log") {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            if !MobileStartFileLog(url.path) {
                log("core file log failed to open")
            }
        } else {
            MobileStopFileLog()
        }
    }

    /// The core logs at error level unless the detailed log is on: every
    /// debug line is formatted and handed around, connection by connection.
    private func applyLogLevel() {
        let level = FlLog.isDetailed ? "debug" : "error"
        _ = CoreBridge.invokeSync(CoreBridge.call("updateConfig", ["log-level": level]), timeout: 10)
        debug("core log level \(level)")
    }

    private func featureSummary() -> String {
        guard let data = try? JSONEncoder().encode(features),
              let text = String(data: data, encoding: .utf8)
        else {
            return "?"
        }
        return text
    }

    /// The files the core's home holds, with their sizes, for a start that
    /// fails on what an earlier session left.
    private func homeListing() -> String {
        guard let home = FlClashShared.coreHomeURL,
              let paths = try? FileManager.default.subpathsOfDirectory(atPath: home.path)
        else {
            return "none"
        }
        return paths.sorted().compactMap { path -> String? in
            let attributes = try? FileManager.default.attributesOfItem(
                atPath: home.appendingPathComponent(path).path
            )
            guard attributes?[.type] as? FileAttributeType != .typeDirectory else { return nil }
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? -1
            return "\(path) \(size)"
        }.joined(separator: "; ")
    }

    private static func methodName(_ call: String) -> String {
        guard let data = call.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = json["method"] as? String
        else {
            return "?"
        }
        return method
    }

    private static func describe(_ reason: NEProviderStopReason) -> String {
        switch reason {
        case .none: return "none"
        case .userInitiated: return "user"
        case .providerFailed: return "provider failed"
        case .noNetworkAvailable: return "no network"
        case .unrecoverableNetworkChange: return "network change"
        case .providerDisabled: return "provider disabled"
        case .authenticationCanceled: return "auth canceled"
        case .configurationFailed: return "configuration failed"
        case .idleTimeout: return "idle timeout"
        case .configurationDisabled: return "configuration disabled"
        case .configurationRemoved: return "configuration removed"
        case .superceded: return "superseded"
        case .userLogout: return "user logout"
        case .userSwitch: return "user switch"
        case .connectionFailed: return "connection failed"
        case .sleep: return "sleep"
        case .appUpdate: return "app update"
        @unknown default: return "unknown"
        }
    }
}

enum TunnelError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case let .message(message): return message
        }
    }
}

/// The VpnOptions Flutter saves, read the way android/service's VpnOptions.kt
/// reads them.
struct VpnSettings {
    let ipv6: Bool
    let dnsHijacking: Bool
    let systemProxy: Bool
    let port: Int
    let bypassDomain: [String]
    let stack: String
    let routeAddress: [String]
    let excludesAllRoutes: Bool
    let mtu: Int
    let congestionController: String
    /// Leak protection: every DNS query goes to the core, and IPv6 is claimed
    /// by the tunnel even when it is off, so it is dropped rather than leaked.
    let leakProtection: Bool

    init(_ json: [String: Any], features: FeatureSettings = FeatureSettings()) {
        leakProtection = features.leakProtection
        ipv6 = json["ipv6"] as? Bool ?? false
        dnsHijacking = (json["dnsHijacking"] as? Bool ?? false) || features.leakProtection
        systemProxy = json["systemProxy"] as? Bool ?? false
        port = json["port"] as? Int ?? 0
        bypassDomain = json["bypassDomain"] as? [String] ?? []
        // Passed through as is: the core picks its own default for an empty
        // or unknown stack, as it does for Android.
        stack = json["stack"] as? String ?? ""
        routeAddress = json["routeAddress"] as? [String] ?? []
        excludesAllRoutes = json["excludesAllRoutes"] as? Bool ?? false
        let mtu = json["mtu"] as? Int ?? 0
        self.mtu = mtu > 0 ? min(max(mtu, 1280), 65535) : FlClashShared.defaultMtu
        congestionController = json["congestionController"] as? String ?? ""
    }

    var coreAddress: String {
        var address = "\(FlClashShared.ipv4Address)/\(FlClashShared.ipv4Prefix)"
        if ipv6 {
            address += ",\(FlClashShared.ipv6Address)/\(FlClashShared.ipv6Prefix)"
        }
        return address
    }

    var coreDns: String {
        if dnsHijacking {
            return "0.0.0.0"
        }
        return ipv6 ? "\(FlClashShared.ipv4Dns),\(FlClashShared.ipv6Dns)" : FlClashShared.ipv4Dns
    }

    var coreOptions: String {
        ["mtu": mtu, "congestion-controller": congestionController].jsonString ?? "{}"
    }

    /// An empty list routes the whole family, unless Flutter's exclusions left
    /// nothing, as on Android.
    private var usesDefaultRoutes: Bool {
        routeAddress.isEmpty && !excludesAllRoutes
    }

    func networkSettings() -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        settings.mtu = NSNumber(value: mtu)

        let ipv4 = NEIPv4Settings(
            addresses: [FlClashShared.ipv4Address],
            subnetMasks: [FlClashShared.ipv4Mask]
        )
        ipv4.includedRoutes = usesDefaultRoutes ? [NEIPv4Route.default()] : routes4()
        settings.ipv4Settings = ipv4

        if ipv6 {
            let ipv6Settings = NEIPv6Settings(
                addresses: [FlClashShared.ipv6Address],
                networkPrefixLengths: [NSNumber(value: FlClashShared.ipv6Prefix)]
            )
            ipv6Settings.includedRoutes = usesDefaultRoutes ? [NEIPv6Route.default()] : routes6()
            settings.ipv6Settings = ipv6Settings
        } else if leakProtection {
            // The core has no IPv6 address and drops what arrives.
            let ipv6Settings = NEIPv6Settings(
                addresses: [FlClashShared.ipv6Address],
                networkPrefixLengths: [NSNumber(value: FlClashShared.ipv6Prefix)]
            )
            ipv6Settings.includedRoutes = [NEIPv6Route.default()]
            settings.ipv6Settings = ipv6Settings
        }

        let dns = NEDNSSettings(
            servers: ipv6 ? [FlClashShared.ipv4Dns, FlClashShared.ipv6Dns] : [FlClashShared.ipv4Dns]
        )
        dns.matchDomains = [""]
        settings.dnsSettings = dns

        if systemProxy && port > 0 {
            let proxy = NEProxySettings()
            let server = NEProxyServer(address: "127.0.0.1", port: port)
            proxy.httpEnabled = true
            proxy.httpServer = server
            proxy.httpsEnabled = true
            proxy.httpsServer = server
            proxy.exceptionList = bypassDomain
            proxy.matchDomains = [""]
            settings.proxySettings = proxy
        }
        return settings
    }

    private func routes4() -> [NEIPv4Route] {
        routeAddress.compactMap { cidr in
            guard let (address, prefix) = Self.split(cidr), !address.contains(":"), prefix <= 32 else {
                return nil
            }
            return NEIPv4Route(destinationAddress: address, subnetMask: Self.mask4(prefix))
        }
    }

    private func routes6() -> [NEIPv6Route] {
        routeAddress.compactMap { cidr in
            guard let (address, prefix) = Self.split(cidr), address.contains(":"), prefix <= 128 else {
                return nil
            }
            return NEIPv6Route(destinationAddress: address, networkPrefixLength: NSNumber(value: prefix))
        }
    }

    private static func split(_ cidr: String) -> (String, Int)? {
        let parts = cidr.split(separator: "/")
        guard parts.count == 2, let prefix = Int(parts[1]), prefix >= 0 else { return nil }
        return (String(parts[0]), prefix)
    }

    private static func mask4(_ prefix: Int) -> String {
        let mask: UInt32 = prefix == 0 ? 0 : ~UInt32(0) << (32 - prefix)
        return [24, 16, 8, 0].map { String((mask >> $0) & 0xFF) }.joined(separator: ".")
    }
}
