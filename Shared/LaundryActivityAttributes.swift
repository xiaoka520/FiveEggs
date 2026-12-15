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
}
#endif
