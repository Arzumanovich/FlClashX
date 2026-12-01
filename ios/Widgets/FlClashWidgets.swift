import AppIntents
import SwiftUI
import WidgetKit
#if canImport(ActivityKit)
import ActivityKit
#endif

/// FlClashX's widget extension: the lock screen widget with the exit address
/// and country, the Live Activity (Dynamic Island), and on iOS 18 the Control
/// Center buttons. Everything reads status.json, which the tunnel writes.
@main
struct FlClashWidgets: WidgetBundle {
    @WidgetBundleBuilder
    var body: some Widget {
        StatusWidget()
        FlClashLiveActivity()
        if #available(iOS 18.0, *) {
            VpnControl()
            NodesControl()
        }
    }
}

// MARK: Lock screen widget

struct StatusEntry: TimelineEntry {
    let date: Date
    let status: TunnelStatus
    let showIp: Bool
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        var status = TunnelStatus()
        status.connected = true
        status.ip = "203.0.113.7"
        status.country = "Armenia"
        status.countryCode = "AM"
        return StatusEntry(date: Date(), status: status, showIp: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        // The tunnel asks for a reload whenever the address changes; the
        // fallback refresh only catches a tunnel that died without saying so.
        let next = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date()
        completion(Timeline(entries: [entry()], policy: .after(next)))
    }

    private func entry() -> StatusEntry {
        StatusEntry(date: Date(), status: TunnelStatus.load(), showIp: FeatureSettings.load().showVpnStatus)
    }
}

struct StatusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StatusEntry

    private var title: String {
        guard entry.status.connected else { return L10n.text("VPN выкл", "VPN off") }
        let place = [entry.status.flag, entry.status.countryCode].filter { !$0.isEmpty }.joined(separator: " ")
        return place.isEmpty ? "VPN" : place
    }

    private var address: String {
        guard entry.status.connected, entry.showIp else { return "" }
        return entry.status.ip
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            Text(address.isEmpty ? title : "\(title) \(address)")
        case .accessoryCircular:
            VStack(spacing: 0) {
                Image(systemName: entry.status.connected ? "lock.shield.fill" : "lock.open")
                Text(entry.status.connected ? entry.status.countryCode : "—")
                    .font(.caption2)
            }
        default:
            VStack(alignment: .leading, spacing: 2) {
                Label(title, systemImage: entry.status.connected ? "lock.shield.fill" : "lock.open")
                    .font(.headline)
                if !address.isEmpty {
                    Text(address).font(.caption).monospacedDigit()
                }
                if entry.status.connected, !entry.status.node.isEmpty {
                    Text(entry.status.node).font(.caption2).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct StatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FlClashStatus", provider: StatusProvider()) { entry in
            if #available(iOS 17.0, *) {
                StatusWidgetView(entry: entry).containerBackground(.clear, for: .widget)
            } else {
                StatusWidgetView(entry: entry)
            }
        }
        .configurationDisplayName(L10n.text("FlClashX: IP и страна", "FlClashX: IP and country"))
        .description(L10n.text("Адрес выхода через VPN и страна.", "The exit address through the VPN and its country."))
        .supportedFamilies([.accessoryRectangular, .accessoryInline, .accessoryCircular, .systemSmall])
    }
}

// MARK: Live Activity

struct FlClashLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FlClashActivityAttributes.self) { context in
            LiveActivityView(state: context.state)
                .padding()
                .activityBackgroundTint(Color.black.opacity(0.6))
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(flag(state.countryCode)).font(.title2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(state.connectedSince, style: .timer).monospacedDigit()
                        .frame(maxWidth: 70)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(state.node).font(.headline).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        if !state.ip.isEmpty { Text(state.ip).monospacedDigit() }
                        Spacer()
                        if let ping = pingText(state.ping) { Text(ping) }
                    }
                    .font(.caption)
                }
            } compactLeading: {
                Text(flag(state.countryCode))
            } compactTrailing: {
                Text(state.connectedSince, style: .timer).monospacedDigit().frame(maxWidth: 52)
            } minimal: {
                Text(flag(state.countryCode))
            }
        }
    }
}

struct LiveActivityView: View {
    let state: FlClashActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 12) {
            Text(flag(state.countryCode)).font(.largeTitle)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.node).font(.headline).lineLimit(1)
                Text([state.country, state.ip].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(state.connectedSince, style: .timer).monospacedDigit()
                if let ping = pingText(state.ping) { Text(ping).font(.caption) }
            }
        }
        .foregroundColor(.white)
    }
}

private func flag(_ code: String) -> String {
    var status = TunnelStatus()
    status.countryCode = code
    return status.flag.isEmpty ? "🛡" : status.flag
}

private func pingText(_ ping: Int) -> String? {
    if ping > 0 { return L10n.text("\(ping) мс", "\(ping) ms") }
    if ping < 0 { return L10n.text("нет ответа", "no answer") }
    return nil
}

// MARK: Control Center (iOS 18)

@available(iOS 18.0, *)
struct VpnControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "FlClashVpnToggle", provider: VpnStateProvider()) { isOn in
            ControlWidgetToggle("FlClashX", isOn: isOn, action: ToggleVpnIntent()) { on in
                Label(on ? L10n.text("VPN вкл", "VPN on") : L10n.text("VPN выкл", "VPN off"),
                      systemImage: on ? "lock.shield.fill" : "lock.shield")
            }
        }
        .displayName("FlClashX VPN")
        .description(LocalizedStringResource(stringLiteral: L10n.text("Включает и выключает VPN.", "Turns the VPN on and off.")))
    }
}

@available(iOS 18.0, *)
struct VpnStateProvider: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        TunnelStatus.load().connected
    }
}

/// Control Center has no long press of its own for a control, so picking a
/// node is a second button: it opens the app on its node list.
@available(iOS 18.0, *)
struct NodesControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "FlClashNodes") {
            ControlWidgetButton(action: OpenURLIntent(URL(string: "flclashx://proxies")!)) {
                Label(L10n.text("Ноды", "Nodes"), systemImage: "globe")
            }
        }
        .displayName(LocalizedStringResource(stringLiteral: L10n.text("FlClashX: выбор ноды", "FlClashX: pick a node")))
        .description(LocalizedStringResource(stringLiteral: L10n.text("Открывает список нод.", "Opens the node list.")))
    }
}
