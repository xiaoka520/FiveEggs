#if os(iOS)
import ActivityKit
import Foundation

nonisolated struct LaundryActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let estimatedEnd: Date
        let confirmedFinished: Bool
        var stillRunning: Bool? = nil
    }

    let orderID: String
    let washer: String
    let shop: String
    // Random per-installation label. No student ID or service token in ActivityKit.
    var ownerID: UUID? = nil
}
#endif
