import Foundation
import OSLog
import WidgetKit

nonisolated enum CampusWidgetKind: String, CaseIterable {
    case timetable, exams, laundry

    var identifier: String { "top.listfx.FiveEggs.widgets.\(rawValue)" }

    var url: URL {
        URL(string: "fiveeggs-widget://\(rawValue)")!
    }

    init?(url: URL) {
        guard url.scheme == "fiveeggs-widget", let host = url.host else { return nil }
        self.init(rawValue: host)
    }
}

nonisolated struct CampusWidgetData: Codable, Equatable, Sendable {
    let schedule: WatchSnapshot.Schedule?
    let exams: [WatchSnapshot.Exam]?
    let washers: [WatchSnapshot.Washer]?

    init(schedule: WatchSnapshot.Schedule?, exams: [WatchSnapshot.Exam]?, washers: [WatchSnapshot.Washer]?) {
        self.schedule = schedule
        self.exams = exams
        self.washers = washers
    }

    init(_ content: WatchSnapshot.Content) {
        self.init(
            schedule: content.schedule,
            exams: content.exams?.map {
                WatchSnapshot.Exam(name: $0.name, time: $0.time, start: $0.start,
                                   end: $0.end, location: $0.location, campus: $0.campus, seat: nil)
            },
            washers: content.laundrySignedIn ? content.washers : nil
        )
    }
}

nonisolated enum CampusWidgetStore {
    private static let group = "group.top.listfx.FiveEggs"
    private static let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "CampusWidgets")

    private static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appending(path: "CampusWidgets.json")
    }

    static func read() -> CampusWidgetData? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(CampusWidgetData.self, from: data)
    }

    @MainActor
    static func publish(_ content: WatchSnapshot.Content?) {
        guard #available(visionOS 26, *) else { return }
        guard let file else {
            logger.error("Campus widget App Group is unavailable")
            return
        }
        let previous = read()
        let next = content.map(CampusWidgetData.init)
        do {
            if let next {
                guard next != previous else { return }
                #if os(macOS)
                try JSONEncoder().encode(next).write(to: file, options: .atomic)
                #else
                try JSONEncoder().encode(next).write(
                    to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                )
                #endif
            } else {
                guard FileManager.default.fileExists(atPath: file.path) else { return }
                try FileManager.default.removeItem(at: file)
            }
        } catch {
            logger.error("Could not save campus widgets: \(error.localizedDescription, privacy: .public)")
            return
        }

        if previous?.schedule != next?.schedule || next == nil {
            WidgetCenter.shared.reloadTimelines(ofKind: CampusWidgetKind.timetable.identifier)
            #if os(watchOS)
            WidgetCenter.shared.invalidateRelevance(ofKind: CampusWidgetKind.timetable.identifier)
            #endif
        }
        if previous?.exams != next?.exams || next == nil {
            WidgetCenter.shared.reloadTimelines(ofKind: CampusWidgetKind.exams.identifier)
        }
        if previous?.washers != next?.washers || next == nil {
            WidgetCenter.shared.reloadTimelines(ofKind: CampusWidgetKind.laundry.identifier)
        }
    }
}
