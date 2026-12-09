import FlClashCore
import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// The work the tunnel does on its own while it runs, each piece behind its
/// switch on the app's iOS settings page: the node's ping, failover to a
/// working node, picking the fastest one, the exit address and its history,
/// the domains of the day, and the notifications about all that.
///
/// Everything runs on one serial queue and talks to the core the way the app
/// does, through its JSON method calls.
final class TunnelMonitor {
    private let queue = DispatchQueue(label: "flclashx.tunnel.monitor", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var features: FeatureSettings
    private var status: TunnelStatus
    private var tick = 0
    private var failedPings = 0
    private var sessionIp = ""
    private var seenConnections = Set<String>()
    private var summaryDay = ""
    private var summary: [String: Int] = [:]
    private let log: (String) -> Void

    /// The timer's period; the jobs below run every so many ticks.
    private static let tickSeconds = 30
    private static let pingEvery = 2 // 1 min
    private static let autoSelectEvery = 20 // 10 min
    private static let exitEvery = 60 // 30 min
    private static let summaryEvery = 2 // 1 min
    private static let memoryLogEvery = 120 // 1 h
    /// The memory guard's marks, in MB of the extension's ~50 MB: above the
    /// first the heap is handed back, above the second rule set updates wait
    /// until it is under the first again.
    private static let memoryCollectMB = 34.0
    private static let memoryPauseMB = 38.0
    private var updatesPaused = false
    private var aboveCollectMark = false
    /// Failed pings in a row before the node is given up.
    private static let failoverAfter = 2
    /// An auto-select switch needs a node this much faster, and by this much.
    private static let autoSelectRatio = 0.7
    private static let autoSelectMargin = 50

    private static let exitSources = [
        "http://ip-api.com/json/?fields=status,country,countryCode,query",
        "https://ipwho.is/",
        "https://api.ip.sb/geoip",
    ]
    private static let ipv6Sources = [
        "https://api6.ipify.org?format=json",
        "https://ipv6.icanhazip.com",
    ]
    private static let skippedNodes: Set<String> = ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE"]

    init(features: FeatureSettings, log: @escaping (String) -> Void) {
        self.features = features
        self.log = log
        var status = TunnelStatus()
        status.connected = true
        status.connectedSince = Date()
        self.status = status
    }

    func start(ipv6: Bool) {
        FlLog.debug("tunnel", "monitor start: ipv6 \(ipv6), ping \(features.needsPing), failover \(features.failover), "
            + "auto-select \(features.autoSelect), exit \(features.showVpnStatus || features.exitCheck || features.notifyDrop)")
        queue.async { [self] in
            defer { FlLog.debug("tunnel", "monitor start jobs done") }
            status.save()
            reloadWidgets()
            refreshNode()
            if features.ipv6Auto && ipv6 {
                checkIPv6()
            }
            if features.showVpnStatus || features.exitCheck || features.notifyDrop {
                checkExit()
            }
            if features.needsPing {
                checkPing()
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let period = DispatchTimeInterval.seconds(Self.tickSeconds)
        timer.schedule(deadline: .now() + period, repeating: period, leeway: .seconds(5))
        timer.setEventHandler { [weak self] in self?.onTick() }
        timer.resume()
        self.timer = timer
    }

    /// For a process about to exit: no wait for the job on the queue, only
    /// the status the widgets read, written from here.
    func cancel() {
        timer?.cancel()
        timer = nil
        var stopped = TunnelStatus.load()
        stopped.connected = false
        stopped.ping = 0
        stopped.updated = Date()
        stopped.save()
        reloadWidgets()
        FlLog.debug("tunnel", "monitor cancelled")
    }

    func stop() {
        timer?.cancel()
        timer = nil
        FlLog.debug("tunnel", "monitor stop: waiting for the queue")
        queue.sync {
            flushSummary()
            status.connected = false
            status.ping = 0
            status.updated = Date()
            status.save()
            reloadWidgets()
        }
    }

    func update(_ features: FeatureSettings) {
        queue.async { [self] in
            let wasLogging = self.features.keepsSummary
            self.features = features
            if wasLogging && !features.keepsSummary {
                seenConnections.removeAll()
                summary.removeAll()
            }
            if features.noLogs {
                ExitHistory.clear()
                DailySummary.clear()
            }
        }
    }

    // MARK: Schedule

    private func onTick() {
        tick += 1
        FlLog.debug("tunnel", "monitor tick \(tick), \(FlLog.memory)")
        guardMemory()
        if tick % Self.memoryLogEvery == 0 {
            log("memory hourly: \(FlLog.memory), up \(Int(Date().timeIntervalSince(status.connectedSince ?? Date()) / 60)) min"
                + (updatesPaused ? ", rule updates paused" : ""))
        }
        refreshNode()
        if features.needsPing {
            if tick % Self.pingEvery == 0 {
                checkPing()
            }
            if features.autoSelect, tick % Self.autoSelectEvery == 0 {
                autoSelect()
            }
        }
        if (features.exitCheck || features.notifyDrop || features.showVpnStatus), tick % Self.exitEvery == 0 {
            checkExit()
        }
        if features.keepsSummary, tick % Self.summaryEvery == 0 {
            collectSummary()
        }
    }

    // MARK: Memory

    private func guardMemory() {
        guard let used = FlLog.memoryMB else { return }
        if used > Self.memoryCollectMB {
            MobileFreeMemory()
            // Every tick while it stays high, logged once per climb.
            if !aboveCollectMark {
                log(String(format: "memory guard: %.1f MB, heap handed back", used))
            }
        }
        aboveCollectMark = used > Self.memoryCollectMB
        if used > Self.memoryPauseMB, !updatesPaused {
            updatesPaused = true
            MobileSetRuleUpdatesPaused(true)
            log(String(format: "memory guard: %.1f MB, rule set updates paused", used))
        } else if used < Self.memoryCollectMB, updatesPaused {
            updatesPaused = false
            MobileSetRuleUpdatesPaused(false)
            log(String(format: "memory guard: %.1f MB, rule set updates resumed", used))
        }
    }

    // MARK: Node and ping

    private struct Group {
        let name: String
        let now: String
        let candidates: [String]
    }

    /// The group failover and auto-select work on, as the core has it now.
    private func primaryGroup() -> Group? {
        guard let proxies = call("getProxies", nil) as? [String: Any],
              let views = proxies["proxies"] as? [String: Any],
              let order = proxies["all"] as? [String]
        else {
            return nil
        }
        func group(_ name: String) -> Group? {
            guard let view = views[name] as? [String: Any],
                  (view["type"] as? String)?.lowercased() == "selector",
                  let now = view["now"] as? String
            else {
                return nil
            }
            let all = view["all"] as? [String] ?? []
            let candidates = all.filter { member in
                guard !Self.skippedNodes.contains(member.uppercased()),
                      let memberView = views[member] as? [String: Any]
                else {
                    return false
                }
                // Real nodes only: a group in a group has its own pick.
                return memberView["all"] == nil
            }
            return Group(name: name, now: now, candidates: candidates)
        }
        func isGroup(_ name: String) -> Bool {
            (views[name] as? [String: Any])?["all"] != nil
        }
        // A group of groups (Зарубежные сайты: DIRECT + PROXY) has no nodes of
        // its own: follow its pick, or its first group, down to the group
        // whose members are nodes, as the quick nodes card does.
        func descend(_ start: String) -> Group? {
            var name = start
            var seen: Set<String> = []
            while seen.insert(name).inserted {
                guard let view = views[name] as? [String: Any] else { return nil }
                if let found = group(name), !found.candidates.isEmpty {
                    return found
                }
                let now = view["now"] as? String ?? ""
                let members = view["all"] as? [String] ?? []
                if isGroup(now) {
                    name = now
                } else if let first = members.first(where: isGroup) {
                    name = first
                } else {
                    return nil
                }
            }
            return nil
        }
        if !features.primaryGroup.isEmpty, let picked = descend(features.primaryGroup) {
            return picked
        }
        return order.lazy.filter { $0 != "GLOBAL" }.compactMap(descend).first
    }

    private func refreshNode() {
        guard let group = primaryGroup() else { return }
        if status.group != group.name || status.node != group.now {
            status.group = group.name
            status.node = group.now
            status.updated = Date()
            status.save()
            reloadWidgets()
        }
    }

    /// After sleep the node's connection is stale (a QUIC session for
    /// Hysteria²) and the first DNS over it stalls for seconds; one delay test
    /// reopens it before DNS and apps need it.
    func warmUp() {
        queue.async { [weak self] in
            guard let self, let group = self.primaryGroup() else { return }
            let started = Date()
            let value = self.delay(group.now, timeout: 8000)
            let took = Int(Date().timeIntervalSince(started) * 1000)
            self.log("wake warm-up \(group.now): \(value.map { "\($0) ms" } ?? "no answer") in \(took) ms")
        }
    }

    /// Milliseconds, or nil when the node did not answer.
    private func delay(_ node: String, timeout: Int = 5000) -> Int? {
        let result = call("asyncTestDelay", ["proxy-name": node, "test-url": "", "timeout": timeout])
        guard let value = (result as? [String: Any])?["value"] as? Int, value > 0 else {
            return nil
        }
        return value
    }

    private func checkPing() {
        guard let group = primaryGroup() else { return }
        let value = delay(group.now)
        status.ping = value ?? -1
        status.updated = Date()
        status.save()
        let shown = value.map { "\($0) ms" } ?? "failed"
        FlLog.debug("tunnel", "ping \(group.name)/\(group.now): \(shown)")
        if value == nil {
            failedPings += 1
            log("ping \(group.now): failed (\(failedPings))")
            if features.failover, failedPings >= Self.failoverAfter {
                failover(group)
            }
        } else {
            failedPings = 0
        }
    }

    /// Every candidate's delay, tested a few at a time.
    private func delays(_ nodes: [String]) -> [String: Int] {
        var results: [String: Int] = [:]
        let lock = NSLock()
        let limit = DispatchSemaphore(value: 4)
        let group = DispatchGroup()
        for node in nodes {
            limit.wait()
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                defer {
                    limit.signal()
                    group.leave()
                }
                if let value = self.delay(node, timeout: 4000) {
                    lock.lock()
                    results[node] = value
                    lock.unlock()
                }
            }
        }
        group.wait()
        return results
    }

    private func failover(_ group: Group) {
        let others = group.candidates.filter { $0 != group.now }
        guard let fastest = delays(others).min(by: { $0.value < $1.value }) else {
            log("failover: no node answers")
            return
        }
        let best = fastest.key
        let value = fastest.value
        failedPings = 0
        pick(group.name, best, reason: "failover")
        status.ping = value
        status.save()
        if features.notifyDrop {
            Notifier.post(
                id: "flclashx.failover",
                title: L10n.text("Запасная нода", "Backup node"),
                body: L10n.text(
                    "\(group.now) не отвечает, переключено на \(best) (\(value) мс)",
                    "\(group.now) stopped answering, switched to \(best) (\(value) ms)"
                )
            )
        }
    }

    private func autoSelect() {
        guard let group = primaryGroup(), group.candidates.count > 1 else { return }
        let results = delays(group.candidates)
        let ranked = results.sorted { $0.value < $1.value }.map { "\($0.key) \($0.value)" }
        FlLog.debug("tunnel", "auto-select \(group.name): \(ranked.joined(separator: ", "))")
        guard let fastest = results.min(by: { $0.value < $1.value }), fastest.key != group.now else { return }
        let best = fastest.key
        let value = fastest.value
        if let current = results[group.now] {
            let faster = Double(value) < Double(current) * Self.autoSelectRatio
            guard faster, current - value >= Self.autoSelectMargin else { return }
        }
        pick(group.name, best, reason: "auto-select")
        status.ping = value
        status.save()
    }

    private func pick(_ group: String, _ node: String, reason: String) {
        let arguments: [String: Any] = ["group-name": group, "proxy-name": node]
        _ = call("changeProxy", arguments)
        // The next start, from Settings or On Demand, keeps the pick.
        if var journal = TunnelJournal.load() {
            journal.recordPick(arguments)
            try? journal.save()
        }
        log("\(reason): \(group) → \(node)")
        status.node = node
        status.updated = Date()
        status.save()
        reloadWidgets()
    }

    // MARK: Exit address

    private func checkExit() {
        var arguments: [String: Any] = ["urls": Self.exitSources, "timeout": 10000]
        arguments["proxy-name"] = status.group
        guard let result = call("outboundIp", arguments) as? [String: Any],
              (result["error"] as? String ?? "").isEmpty,
              let body = result["body"] as? String,
              let exit = Self.parseExit(body)
        else {
            log("exit check failed")
            return
        }
        FlLog.debug("tunnel", "exit check: \(exit.ip) \(exit.countryCode) via \(status.group)/\(status.node)")
        let previous = sessionIp
        sessionIp = exit.ip
        status.ip = exit.ip
        status.country = exit.country
        status.countryCode = exit.countryCode
        status.updated = Date()
        status.save()
        reloadWidgets()
        if features.keepsExitHistory {
            ExitHistory.append(ExitRecord(
                time: Date(), ip: exit.ip, country: exit.country,
                countryCode: exit.countryCode, node: status.node
            ))
        }
        if features.notifyDrop, !previous.isEmpty, previous != exit.ip {
            Notifier.post(
                id: "flclashx.exit-changed",
                title: L10n.text("IP выхода сменился", "Exit IP changed"),
                body: "\(previous) → \(exit.ip) \(exit.country)"
            )
        }
    }

    static func parseExit(_ body: String) -> (ip: String, country: String, countryCode: String)? {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        let ip = json["query"] as? String ?? json["ip"] as? String ?? ""
        guard !ip.isEmpty else { return nil }
        let country = json["country"] as? String ?? ""
        let code = json["countryCode"] as? String ?? json["country_code"] as? String ?? ""
        return (ip, country, code)
    }

    /// No IPv6 behind the node: the core stops answering AAAA, so apps fall
    /// back to IPv4 instead of waiting for addresses that never connect.
    private func checkIPv6() {
        var arguments: [String: Any] = ["urls": Self.ipv6Sources, "timeout": 8000]
        arguments["proxy-name"] = status.group
        let result = call("outboundIp", arguments) as? [String: Any]
        let reached = result.map { ($0["error"] as? String ?? "").isEmpty && $0["body"] != nil } ?? false
        FlLog.debug("tunnel", "IPv6 check: \(reached ? "reached" : "not reached")")
        if reached {
            return
        }
        _ = call("updateConfig", ["ipv6": false])
        status.ipv6Disabled = true
        status.save()
        log("IPv6 is off: the node does not reach IPv6")
    }

    // MARK: Daily summary

    private func collectSummary() {
        let today = DailySummary.day()
        if summaryDay != today {
            flushSummary()
            summaryDay = today
            summary = DailySummary.load(today)
            seenConnections.removeAll()
        }
        let lines = MobileConnectionHosts().split(separator: "\n")
        var current = Set<String>()
        for line in lines {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let id = String(parts[0])
            current.insert(id)
            if !seenConnections.contains(id) {
                summary[String(parts[1]), default: 0] += 1
            }
        }
        // Only the open ones matter for the next look.
        seenConnections = current
        if tick % 10 == 0 {
            flushSummary()
        }
    }

    private func flushSummary() {
        guard features.keepsSummary, !summaryDay.isEmpty, !summary.isEmpty else { return }
        DailySummary.save(summary, day: summaryDay)
    }

    // MARK: Helpers

    private func call(_ method: String, _ arguments: Any?) -> Any? {
        let started = Date()
        guard let data = CoreBridge.invokeSync(CoreBridge.call(method, arguments), timeout: 30),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            FlLog.info("tunnel", "monitor call \(method): no answer after \(FlLog.since(started))")
            return nil
        }
        FlLog.debug("tunnel", "monitor call \(method): \(FlLog.since(started))")
        return json["result"]
    }

    private func reloadWidgets() {
        #if canImport(WidgetKit)
        if #available(iOS 14.0, *) {
            WidgetCenter.shared.reloadAllTimelines()
        }
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadAllControls()
        }
        #endif
    }
}
