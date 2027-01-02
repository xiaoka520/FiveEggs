import Foundation
import Observation
import WUSTFoundation

@MainActor
@Observable
final class CompanionDataSource {
    private let campus: CampusSession?
    private let timetable: TimetableModel
    private let laundry: LaundrySession
    @ObservationIgnored private var cacheReadID = UUID()
    private var companionTerm: String?
    private var companionCustomCount = 0
    private var companionSchedule: WatchSnapshot.Schedule?
    private var cachedExams: ExamSchedule?
    private var campusStatus: WatchSnapshot.CampusStatus = .ready
    private var lastAcademicAttempt = Date.distantPast
    private var lastLaundryAttempt = Date.distantPast
    private var lastIdleAttempt = Date.distantPast
    private var idleShopID: String?
    private var idleMachines: WatchSnapshot.IdleMachines?

    init(campus: CampusSession, timetable: TimetableModel, laundry: LaundrySession) {
        self.campus = campus
        self.timetable = timetable
        self.laundry = laundry
        Task { await loadCompanionCache() }
    }

    var watchCard: CampusCardSession? { campus?.campusCard }

    var watchAccess: WatchSnapshot.AcademicAccess? {
        guard let campus, let binding = SchoolPasskey.watchBinding(studentID: campus.studentID) else { return nil }
        return .init(binding: binding,
                     campus: UserDefaults.standard.string(forKey: TimetableCampus.storageKey) ?? TimetableCampus.huangjiahu.rawValue,
                     termID: companionTerm, customCourses: companionCustomCount,
                     customExams: campus.customExams.entries.count,
                     loginPausedUntil: SilentLoginCooldown(studentID: campus.studentID).pausedUntil)
    }

    var demoWasherEnd: Date?

    init(reviewTimetable: TimetableModel) {
        campus = nil
        timetable = reviewTimetable
        laundry = LaundrySession()
    }

    var content: WatchSnapshot.Content {
        guard let campus else { return demoContent }
        let official = cachedExams?.arrangements
        let custom = campus.customExams.entries.map(\.arrangement)
        let exams = custom.isEmpty ? official : (official ?? []) + custom
        let washers = laundry.running?.filter { $0.order.isRunningWasher }.map {
            WatchSnapshot.Washer(name: $0.order.machineName ?? String(localized: "洗衣机"), location: $0.order.shopName,
                                 estimatedEnd: $0.estimatedEnd, orderCreatedAt: $0.order.createdAt)
        } ?? fallbackWashers
        return WatchSnapshot.Content(
            campusStatus: campusStatus,
            schedule: companionSchedule,
            exams: exams.map(WatchScheduleBuilder.exams),
            laundrySignedIn: laundry.credential != nil,
            washers: washers,
            idleMachines: idleShopID == laundry.preferences.shop?.id ? idleMachines : nil
        )
    }

    private var demoContent: WatchSnapshot.Content {
        let calendar = WatchSnapshot.calendar
        let today = calendar.startOfDay(for: .now)
        let weekday = (calendar.component(.weekday, from: today) + 5) % 7
        let monday = calendar.date(byAdding: .day, value: -weekday, to: today) ?? today
        let courses = (1...7).map { day in
            WatchSnapshot.Course(name: String(localized: "示例 高等数学"), location: String(localized: "教三楼 302"), weekday: day,
                                 weeks: Array(1...4), sections: String(localized: "第 1、2 节"),
                                 startMinute: 480, time: "08:00–09:35", endMinute: 575)
        }
        let examDate = calendar.date(byAdding: .day, value: 3, to: today) ?? today
        let examStart = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: examDate) ?? examDate
        let exams = [WatchSnapshot.Exam(name: String(localized: "示例 高等数学"), time: nil, start: examStart,
                                        end: examStart.addingTimeInterval(7_200), location: String(localized: "教三楼 302"),
                                        campus: String(localized: "黄家湖"), seat: "16")]
        return WatchSnapshot.Content(
            campusStatus: .ready,
            schedule: .init(firstMonday: monday, totalWeeks: 4, courses: courses),
            exams: exams,
            laundrySignedIn: true,
            washers: demoWasherEnd.map {
                [WatchSnapshot.Washer(name: String(localized: "示例 洗衣机 08"), location: String(localized: "演示洗衣房"), estimatedEnd: $0)]
            } ?? [],
            idleMachines: .init(shopName: String(localized: "演示洗衣房"), machines: [.init(name: String(localized: "洗衣机 09"), isIdle: true)], idleCount: 1)
        )
    }

    private var fallbackWashers: [WatchSnapshot.Washer]? {
        #if os(iOS)
        laundry.watchActivities
        #else
        nil
        #endif
    }

    /// Refreshes only cache-derived companion content after an account cache
    /// write, without starting network requests on the MainActor.
    func refreshCompanionCache() async {
        await loadCompanionCache()
    }

    func refresh(manual: Bool, includesFollowedMachines: Bool = false) async {
        guard campus != nil else { return }
        laundry.restore()
        await loadCompanionCache()
        async let academic: Void = refreshAcademic(manual: manual)
        async let orders: Void = refreshLaundry(manual: manual)
        async let idle: Void = includesFollowedMachines ? refreshIdleMachines(manual: manual) : ()
        _ = await (academic, orders, idle)
    }

    /// 只推送关注过的设备及其空闲状态；不需要登录物联网设备账户，只需要在 iPhone 上选过洗衣房并关注过设备。
    private func refreshIdleMachines(manual: Bool) async {
        let followed = laundry.preferences.followedMachines
        // 取消了全部关注时，手表上也不该再留着旧列表。
        guard let selection = laundry.preferences.shop, !followed.isEmpty else {
            idleMachines = nil
            idleShopID = nil
            return
        }
        if idleShopID != selection.id {
            idleShopID = selection.id
            idleMachines = nil
            lastIdleAttempt = .distantPast
        }
        guard Date.now.timeIntervalSince(lastIdleAttempt) >= (manual ? 15 : 60) else { return }
        lastIdleAttempt = .now
        do {
            let inventory = try await LaundryIdleFetcher.load(selection: selection)
            guard idleShopID == selection.id, laundry.preferences.shop?.id == selection.id else { return }
            let idleIDs = Set(inventory.availableDevices.map(\.id))
            let machines = followed.map {
                WatchSnapshot.IdleMachines.Machine(name: $0.name, isIdle: idleIDs.contains($0.id))
            }
            let ordered = machines.filter(\.isIdle) + machines.filter { !$0.isIdle }
            try Task.checkCancellation()
            idleMachines = WatchSnapshot.IdleMachines(
                shopName: inventory.shop.name, machines: ordered, idleCount: ordered.count(where: \.isIdle)
            )
        } catch is CancellationError {
            return
        } catch {
            // 拉不到就保留上一次的结果，手表上看到的仍是最近一次的空闲情况。
            if !Task.isCancelled, idleShopID == selection.id { lastIdleAttempt = .now.addingTimeInterval(-45) }
        }
    }

    private func refreshAcademic(manual: Bool) async {
        guard let campus, Date.now.timeIntervalSince(lastAcademicAttempt) >= (manual ? 60 : 15 * 60) else { return }
        lastAcademicAttempt = .now
        if timetable.selectedTerm == nil || timetable.isCurrentTerm {
            await timetable.refreshForCompanion(manual: manual)
        }
        do {
            try Task.checkCancellation()
            let cache = campus.cache
            let token = await cache.state()
            let options: ExamQueryOptions
            if !manual, let saved = await cache.toolSnapshot(ExamQueryOptions.self, key: "exams.options.v2", query: true), saved.fresh {
                options = saved.value
            } else {
                options = try await campus.readExamOptions()
                guard await cache.write(options, key: "exams.options.v2", query: true, expected: token) else { return }
            }
            if let query = WatchScheduleBuilder.examQuery(options) {
                let fresh = await cache.toolSnapshot(ExamSchedule.self, key: "exams.schedule", query: query)?.fresh == true
                if manual || !fresh {
                    let result = try await campus.readExamSchedule(query)
                    guard await cache.write(result, key: "exams.schedule", query: query, expected: token) else { return }
                }
            }
            await loadCompanionCache()
            campusStatus = timetable.problem == .signInRequired ? .signInRequired : .ready
        } catch where WUSTOperation.login.failure(for: error).code == .expired {
            campusStatus = .signInRequired
        } catch where WUSTOperation.login.failure(for: error).code == .teachingUnavailable {
            // School sign-in still works; only the teaching system is down.
            campusStatus = .unavailable
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { campusStatus = .unavailable }
        }
    }

    private func refreshLaundry(manual: Bool) async {
        guard laundry.credential != nil, Date.now.timeIntervalSince(lastLaundryAttempt) >= (manual ? 15 : 60) else { return }
        lastLaundryAttempt = .now
        await laundry.refreshRunning()
    }

    private func loadCompanionCache() async {
        guard let campus else { return }
        let id = UUID()
        cacheReadID = id
        let generation = await campus.cache.state().generation
        let current = await timetable.currentSchedule()
        let schedule = current?.schedule
        let customCount = current == nil ? 0 : timetable.watchCustomCourseCount
        let exams = await Self.savedExams(in: campus.cache)
        guard await campus.cache.state().generation == generation, id == cacheReadID, !Task.isCancelled else { return }
        companionTerm = current?.term
        companionCustomCount = customCount
        if companionSchedule != schedule { companionSchedule = schedule }
        if cachedExams != exams { cachedExams = exams }
    }

    static func savedExams(in cache: CampusCache) async -> ExamSchedule? {
        guard let options = await cache.read(ExamQueryOptions.self, key: "exams.options.v2", query: true),
              let query = WatchScheduleBuilder.examQuery(options) else { return nil }
        guard let saved = await cache.read(ExamSchedule.self, key: "exams.schedule", query: query),
              (try? AcademicResult.hasExams(saved, for: query)) != nil else { return nil }
        return saved
    }
}
