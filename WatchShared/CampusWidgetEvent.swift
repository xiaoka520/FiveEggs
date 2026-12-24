import Foundation

nonisolated struct CampusWidgetEvent: Equatable {
    let name: String
    let location: String?
    let start: Date?
    let end: Date?
    var detail: String? = nil
    var orderCreatedAt: Date? = nil
}

extension CampusWidgetEvent {
    // The watch uses the same interval for system suggestions and the card itself.
    var classWindow: DateInterval? {
        guard let start else { return nil }
        return DateInterval(start: start.addingTimeInterval(-20 * 60), end: start)
    }

    static func nextClass(in events: [Self], at date: Date) -> Self? {
        // Timeline events are chronological, including any class still in progress.
        events.first { event in
            guard let window = event.classWindow else { return false }
            return window.start <= date && date < window.end
        }
    }
}
