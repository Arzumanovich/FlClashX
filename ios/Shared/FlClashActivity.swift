#if canImport(ActivityKit)
import ActivityKit
import Foundation

/// The Live Activity's data: shared by the app, which starts and updates it,
/// and the widget extension, which draws it.
@available(iOS 16.1, *)
struct FlClashActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var node: String
        var country: String
        var countryCode: String
        var ip: String
        /// Milliseconds; 0 not shown, negative failed.
        var ping: Int
        var connectedSince: Date
    }
}
#endif
