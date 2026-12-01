import AppIntents
import Foundation
import NetworkExtension

/// Turns the tunnel on or off from the Control Center button. A Live Activity
/// intent runs in the app's process (started in the background if need be),
/// which owns the VPN configuration; the widget extension cannot touch it.
/// Compiled into both the app and the widget extension.
@available(iOS 17.0, *)
struct ToggleVpnIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "FlClashX VPN"
    static var description = IntentDescription("Turns the FlClashX VPN on or off.")

    @Parameter(title: "On")
    var value: Bool

    init() {}

    func perform() async throws -> some IntentResult {
        try await VpnSwitch.set(value)
        return .result()
    }
}

@available(iOS 16.0, *)
enum VpnSwitchError: Error, CustomLocalizedStringResourceConvertible {
    case noConfiguration

    var localizedStringResource: LocalizedStringResource {
        "Open FlClashX and connect once first."
    }
}

@available(iOS 16.0, *)
enum VpnSwitch {
    /// The tunnel starts from the journal the app left, the way a start from
    /// the Settings app does.
    static func set(_ on: Bool) async throws {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        let ours = managers.first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?
                .providerBundleIdentifier?.hasSuffix(".PacketTunnel") == true
        }
        guard let manager = ours ?? managers.first else {
            throw VpnSwitchError.noConfiguration
        }
        if on {
            if !manager.isEnabled {
                manager.isEnabled = true
                try await manager.saveToPreferences()
                try await manager.loadFromPreferences()
            }
            try manager.connection.startVPNTunnel()
        } else {
            manager.connection.stopVPNTunnel()
        }
    }
}
