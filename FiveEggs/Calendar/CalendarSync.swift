import EventKit
import Foundation
import Observation

/// One private namespace per local campus account. Never match a calendar by its display name.
actor AcademicCalendarStore {
    private lazy var store = EKEventStore()
    private let key: String

    init(key: String) { self.key = key }

    func authorize() async throws -> Bool {
        try await store.requestFullAccessToEvents()
    }

    nonisolated enum Failure: Error { case access, unavailable, missingCalendar }

    private func destination(create: Bool) throws -> EKCalendar {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw Failure.access }
        if let identifier = UserDefaults.standard.string(forKey: key + ".calendar") {
            guard let existing = store.calendar(withIdentifier: identifier), existing.allowsContentModifications
            else { throw Failure.missingCalendar }
            return existing
        }
        guard create, let source = store.defaultCalendarForNewEvents?.source else { throw Failure.unavailable }
        let calendar = EKCalendar(for: .event, eventStore: store)
        calendar.title = String(localized: "五颗蛋课表")
        calendar.source = source
        try store.saveCalendar(calendar, commit: true)
        UserDefaults.standard.set(calendar.calendarIdentifier, forKey: key + ".calendar")
        return calendar
    }

    func apply(_ items: [AcademicEvent], scopes: Set<String>, remove: Bool = false) throws {
        try Task.checkCancellation()
        let defaults = UserDefaults.standard
        let calendar = try destination(create: !remove)
        // Older builds stored ownership in a visible Calendar URL. Migrate only this account's links.
        let legacyPrefix = defaults.string(forKey: key + ".token").map { "fiveeggs-calendar://\($0)/" }
        let identifiers = defaults.dictionary(forKey: key + ".items") as? [String: String] ?? [:]
        var retained: [String: EKEvent] = [:]
        var changed = false
        defer { store.reset() }
        func hasLegacyURL(_ event: EKEvent) -> Bool {
            guard let legacyPrefix else { return false }
            return event.url?.absoluteString.hasPrefix(legacyPrefix) == true
        }
        let now = Date.now
        let start = min(defaults.object(forKey: key + ".begin") as? Date ?? now, items.map(\.start).min() ?? now)
        let end = max(defaults.object(forKey: key + ".end") as? Date ?? now, items.map(\.end).max() ?? now)
        var existing: [String: EKEvent] = [:]
        var cursor = start.addingTimeInterval(-1)
        // EventKit limits a single event predicate to four years.
        while cursor <= end {
            let until = min(cursor.addingTimeInterval(365 * 86400), end.addingTimeInterval(1))
            let query = store.predicateForEvents(withStart: cursor, end: until, calendars: [calendar])
            for event in store.events(matching: query) {
                guard !event.hasRecurrenceRules else { continue }
                let marker: String
                if let legacyPrefix, let url = event.url?.absoluteString, url.hasPrefix(legacyPrefix) {
                    marker = String(url.dropFirst(legacyPrefix.count))
                } else if let known = identifiers[event.calendarItemIdentifier]
                            ?? event.calendarItemExternalIdentifier.flatMap({ identifiers["external:" + $0] }) {
                    marker = known
                } else {
                    continue
                }
                existing[marker] = event
            }
            cursor = until
        }
        for item in items {
            try Task.checkCancellation()
            let marker = item.scope + "/" + item.id
            let previous = existing.removeValue(forKey: marker)
            let event = previous ?? EKEvent(eventStore: store)
            retained[marker] = event
            if previous != nil, !hasLegacyURL(event), event.title == item.title, event.startDate == item.start,
               event.endDate == item.end, event.location == item.location, event.notes == item.notes { continue }
            event.calendar = calendar
            if hasLegacyURL(event) { event.url = nil }
            event.title = item.title
            event.startDate = item.start
            event.endDate = item.end
            event.timeZone = WatchSnapshot.calendar.timeZone
            event.location = item.location
            event.notes = item.notes
            try store.save(event, span: .thisEvent, commit: false)
            changed = true
        }
        for (marker, event) in existing {
            guard remove || (event.startDate > now && scopes.contains(String(marker.prefix(while: { $0 != "/" })))) else {
                retained[marker] = event
                if hasLegacyURL(event) {
                    event.url = nil
                    try store.save(event, span: .thisEvent, commit: false)
                    changed = true
                }
                continue
            }
            try store.remove(event, span: .thisEvent, commit: false)
            changed = true
        }
        try Task.checkCancellation()
        if changed { try store.commit() }
        // Local IDs can change on a full account sync. Keep the provider ID as a fallback.
        var index: [String: String] = [:]
        for (marker, event) in retained {
            index[event.calendarItemIdentifier] = marker
            if let external = event.calendarItemExternalIdentifier, !external.isEmpty {
                index["external:" + external] = marker
            }
        }
        defaults.set(index, forKey: key + ".items")
        defaults.set(start, forKey: key + ".begin")
        defaults.set(end, forKey: key + ".end")
    }
}

@MainActor @Observable
final class CalendarSync {
    private let key: String
    private let store: AcademicCalendarStore
    private let timetable: TimetableModel
    private let cache: CampusCache
    private let customExams: CustomExamStore
    private(set) var enabled: Bool
    private(set) var courses: Bool
    private(set) var exams: Bool
    private(set) var lastSync: Date?
    private(set) var busy = false
    private(set) var message: String?
    private(set) var preview = AcademicEvents()
    private var generation = UUID()
    private var task: Task<Void, Never>?

    init(timetable: TimetableModel, cache: CampusCache, customExams: CustomExamStore) {
        self.customExams = customExams
        self.timetable = timetable
        self.cache = cache
        let id = "academicCalendar." + AcademicEvent.digest(cache.studentID)
        key = id
        store = AcademicCalendarStore(key: id)
        let defaults = UserDefaults.standard
        enabled = defaults.bool(forKey: id + ".enabled")
        courses = defaults.object(forKey: id + ".courses") as? Bool ?? true
        exams = defaults.object(forKey: id + ".exams") as? Bool ?? true
        lastSync = defaults.object(forKey: id + ".lastSync") as? Date
    }

    func select(_ kind: AcademicEvent.Kind, enabled value: Bool) {
        if kind == .course { courses = value } else { exams = value }
        UserDefaults.standard.set(courses, forKey: key + ".courses")
        UserDefaults.standard.set(exams, forKey: key + ".exams")
        if !courses && !exams { disable() }
        refresh(previewOnly: !enabled)
    }

    func stop() {
        generation = UUID()
        task?.cancel()
        task = nil
        busy = false
    }

    func disable() {
        stop()
        enabled = false
        UserDefaults.standard.set(false, forKey: key + ".enabled")
        message = nil
    }

    func refresh(previewOnly: Bool = false, enable: Bool = false, remove: Bool = false, automatic: Bool = false) {
        if automatic && (!enabled || busy && !canInterrupt) { return }
        stop()
        let token = generation
        busy = true
        canInterrupt = automatic
        if !previewOnly { message = nil }
        task = Task {
            defer { if token == generation { busy = false; task = nil } }
            var trace = AppDebug.Trace("calendar.sync automatic=\(automatic) remove=\(remove)")
            defer { trace?.finish() }
            do {
                if automatic { try await Task.sleep(for: .milliseconds(700)) }
                if remove {
                    try await store.apply([], scopes: [], remove: true)
                    try Task.checkCancellation()
                    lastSync = nil
                    trace?.result("removed")
                    UserDefaults.standard.removeObject(forKey: key + ".lastSync")
                    disable()
                    return
                }
                var plan = AcademicEvents()
                if courses, let current = await timetable.currentSchedule() {
                    plan.addCourses(term: current.term, schedule: current.schedule, meetings: current.meetings)
                }
                if exams, let saved = await CompanionDataSource.savedExams(in: cache) {
                    plan.addExams(saved)
                }
                if exams && !customExams.readFailed { plan.addCustomExams(customExams.entries) }
                try Task.checkCancellation()
                preview = plan
                trace?.result("preview")
                guard !previewOnly, enabled || enable else { return }
                let items = plan.ordered
                guard !items.isEmpty || (enabled && lastSync != nil && !plan.completeScopes.isEmpty) else {
                    message = String(localized: "暂无可同步的日程，请先刷新课表或考试安排。")
                    return
                }
                if enable {
                    guard try await store.authorize() else { throw AcademicCalendarStore.Failure.access }
                    try Task.checkCancellation()
                }
                try await store.apply(items, scopes: plan.completeScopes)
                try Task.checkCancellation()
                enabled = true
                lastSync = .now
                trace?.result("success")
                UserDefaults.standard.set(true, forKey: key + ".enabled")
                UserDefaults.standard.set(lastSync, forKey: key + ".lastSync")
            } catch {
                trace?.failure(error)
                guard token == generation, !Task.isCancelled else { return }
                switch error {
                case AcademicCalendarStore.Failure.access:
                    disable()
                    message = String(localized: "请在系统设置中允许五颗蛋完全访问日历。仍可导出 .ics 文件。")
                case AcademicCalendarStore.Failure.missingCalendar:
                    message = String(localized: "原日历不可用，请检查日历账户和写入权限。")
                default:
                    message = String(localized: "日历同步失败，请检查日历账户后重试。")
                }
            }
        }
    }

    private var canInterrupt = false
}
