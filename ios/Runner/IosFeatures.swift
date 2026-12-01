import Foundation
import LocalAuthentication
#if canImport(ActivityKit)
import ActivityKit
#endif

/// Face ID (or the passcode when Face ID is unavailable) for the app's lock
/// and for revealing subscription links and keys.
enum Authenticator {
    static func authenticate(reason: String, _ completion: @escaping (Bool) -> Void) {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode on the device: nothing to check against.
            DispatchQueue.main.async { completion(true) }
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
            DispatchQueue.main.async { completion(success) }
        }
    }
}

/// The Live Activity / Dynamic Island: started by the app when the tunnel
/// connects, kept up from status.json while the app runs, ended with the
/// tunnel. The connection time counts on its own; the ping changes only when
/// the app updates it.
enum LiveActivityController {
    static func sync(connected: Bool, features: FeatureSettings) {
        guard #available(iOS 16.1, *) else { return }
        #if canImport(ActivityKit)
        LiveActivityRunner.sync(connected: connected && features.liveActivity, features: features)
        #endif
    }
}

#if canImport(ActivityKit)
@available(iOS 16.1, *)
private enum LiveActivityRunner {
    static func sync(connected: Bool, features: FeatureSettings) {
        let activities = Activity<FlClashActivityAttributes>.activities
        guard connected else {
            for activity in activities {
                Task { await activity.end(dismissalPolicy: .immediate) }
            }
            return
        }
        let state = contentState(TunnelStatus.load(), features: features)
        if let activity = activities.first {
            if activity.contentState != state {
                Task { await activity.update(using: state) }
            }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            _ = try Activity.request(
                attributes: FlClashActivityAttributes(),
                contentState: state,
                pushType: nil
            )
        } catch {
            NSLog("FlClashX: Live Activity refused: %@", error.localizedDescription)
        }
    }

    private static func contentState(
        _ status: TunnelStatus,
        features: FeatureSettings
    ) -> FlClashActivityAttributes.ContentState {
        FlClashActivityAttributes.ContentState(
            node: status.node,
            country: status.country,
            countryCode: status.countryCode,
            ip: features.showVpnStatus ? status.ip : "",
            ping: features.needsPing && features.liveActivityPing ? status.ping : 0,
            connectedSince: status.connectedSince ?? Date()
        )
    }
}
#endif
