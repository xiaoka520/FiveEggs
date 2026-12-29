import AppIntents
import Foundation
import WUSTFoundation

struct CampusEventResult: TransientAppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "校园日程")
    @Property(title: "名称") var name: String
    @Property(title: "开始时间") var start: Date?
    @Property(title: "地点") var location: String?
    @Property(title: "节次") var sections: String?

    var displayRepresentation: DisplayRepresentation { .init(title: "\(name)") }

    init() {}

    init(_ entry: CampusShortcutData.Entry) {
        name = entry.name
        start = entry.start
        location = entry.location
        sections = entry.sections
    }
}

struct NextClassIntent: AppIntent {
    static let title: LocalizedStringResource = "获取下一节课"
    static let description = IntentDescription("从已保存的课表中查找下一节尚未开始的课，包含自定义课程。")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<CampusEventResult> & ProvidesDialog {
        AppDebug.log("shortcut.run \(Self.self)")
        let course = try await CampusShortcutData.next(CampusShortcutData.schedule(), after: .now)
        let day = CampusShortcutData.dayLabel(course.start ?? .now)
        return .result(value: CampusEventResult(course), dialog: "下一节课是\(day)，\(course.description)。")
    }
}

struct DayClassesIntent: AppIntent {
    static let title: LocalizedStringResource = "获取课表"
    static let description = IntentDescription("按北京时间查询已保存的课表，留空查询今天。")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title: "日期") var date: Date?

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[CampusEventResult]> & ProvidesDialog {
        AppDebug.log("shortcut.run \(Self.self)")
        let day = date ?? .now
        let entries = try await CampusShortcutData.entries(CampusShortcutData.schedule(), on: day)
        let label = CampusShortcutData.dayLabel(day)
        let summary = entries.map(\.description).joined(separator: "；")
        let dialog: IntentDialog = entries.isEmpty ? "\(label)没有课。" : "\(label)有\(entries.count)节课。\(summary)"
        return .result(value: entries.map(CampusEventResult.init), dialog: dialog)
    }
}

struct RemainingClassesIntent: AppIntent {
    static let title: LocalizedStringResource = "获取今天剩余课程数"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        AppDebug.log("shortcut.run \(Self.self)")
        let schedule = try await CampusShortcutData.schedule()
        let now = Date.now
        let entries = try CampusShortcutData.entries(schedule, on: now)
        guard entries.allSatisfy({ $0.start != nil }) else { throw CampusShortcutData.Failure.unknownTime }
        let count = entries.count { ($0.start ?? .distantPast) > now }
        return .result(value: count, dialog: "今天还有\(count)节课没开始。")
    }
}

struct TomorrowClassIntent: AppIntent {
    static let title: LocalizedStringResource = "获取明天第一节课"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[CampusEventResult]> & ProvidesDialog {
        AppDebug.log("shortcut.run \(Self.self)")
        let schedule = try await CampusShortcutData.schedule()
        guard let day = CampusShortcutData.calendar.date(byAdding: .day, value: 1, to: .now) else {
            throw CampusShortcutData.Failure.outsideTerm
        }
        let entries = try CampusShortcutData.entries(schedule, on: day)
        guard entries.allSatisfy({ $0.start != nil }) else { throw CampusShortcutData.Failure.unknownTime }
        guard let first = entries.first else { return .result(value: [], dialog: "明天没有课。") }
        return .result(value: [CampusEventResult(first)], dialog: "明天第一节课是\(first.description)。")
    }
}

struct OpenExamScheduleIntent: AppIntent {
    static let title: LocalizedStringResource = "打开考试安排"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        AppDebug.log("shortcut.run \(Self.self)")
        FiveEggsRuntime.shared.shortcutDestination = .tool(.exams)
        return .result()
    }
}

struct NextExamIntent: AppIntent {
    static let title: LocalizedStringResource = "获取下一场考试"
    static let description = IntentDescription("查询已保存且时间已确定的下一场考试。")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<CampusEventResult> & ProvidesDialog {
        AppDebug.log("shortcut.run \(Self.self)")
        guard let exams = try await CampusShortcutData.content().exams else { throw CampusShortcutData.Failure.exams }
        let exam = try CampusShortcutData.nextExam(exams, after: .now)
        let day = CampusShortcutData.dayLabel(exam.start ?? .now)
        return .result(value: CampusEventResult(exam), dialog: "下一场已定时间的考试是\(day)，\(exam.description)。")
    }
}

struct IdleWashersIntent: AppIntent {
    static let title: LocalizedStringResource = "查询空闲洗衣机"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        AppDebug.log("shortcut.run \(Self.self)")
        let runtime = FiveEggsRuntime.shared
        runtime.loadSavedAccount()
        guard let laundry = runtime.session?.laundry else { throw CampusShortcutData.Failure.signIn }
        guard let shop = laundry.preferences.shop else { throw CampusShortcutData.Failure.shop }
        guard let inventory = try? await LaundryIdleFetcher.load(selection: shop),
              runtime.session?.laundry === laundry, !laundry.closed,
              laundry.preferences.shop?.id == shop.id else { throw CampusShortcutData.Failure.inventory }
        let count = inventory.availableDevices.count
        return .result(value: count, dialog: "\(shop.name)现在有\(count)台空闲洗衣机。")
    }
}

struct CampusCodeIntent: AppIntent {
    static let title: LocalizedStringResource = "打开校园码"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        AppDebug.log("shortcut.run \(Self.self)")
        FiveEggsRuntime.shared.shortcutDestination = .identityCode
        return .result()
    }
}

struct ShuttleScheduleIntent: AppIntent {
    static let title: LocalizedStringResource = "打开校车时刻表"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        AppDebug.log("shortcut.run \(Self.self)")
        guard CampusFeatures.campusShuttle else { throw CampusShortcutData.Failure.shuttle }
        FiveEggsRuntime.shared.shortcutDestination = .tool(.shuttle)
        return .result()
    }
}

struct FiveEggsShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NextClassIntent(), phrases: [
            "\(.applicationName)下一节什么课", "用\(.applicationName)查下一节课", "\(.applicationName)下一节课在哪里"
        ], shortTitle: "下一节课", systemImageName: "book")
        AppShortcut(intent: DayClassesIntent(), phrases: [
            "\(.applicationName)今天有什么课", "用\(.applicationName)查今天的课表"
        ], shortTitle: "今日课表", systemImageName: "calendar")
        AppShortcut(intent: RemainingClassesIntent(), phrases: [
            "\(.applicationName)今天还有几节课"
        ], shortTitle: "今天还剩几节课", systemImageName: "list.number")
        AppShortcut(intent: TomorrowClassIntent(), phrases: [
            "\(.applicationName)明天第一节课在哪里", "\(.applicationName)明天第一节什么课"
        ], shortTitle: "明天第一节课", systemImageName: "sunrise")
        AppShortcut(intent: OpenExamScheduleIntent(), phrases: [
            "打开\(.applicationName)的考试安排"
        ], shortTitle: "打开考试安排", systemImageName: "calendar")
        AppShortcut(intent: NextExamIntent(), phrases: [
            "\(.applicationName)下一场考试是什么时候", "用\(.applicationName)查最近的考试"
        ], shortTitle: "下一场考试", systemImageName: "pencil.and.list.clipboard")
        AppShortcut(intent: IdleWashersIntent(), phrases: [
            "用\(.applicationName)查空闲洗衣机", "\(.applicationName)还有空闲洗衣机吗"
        ], shortTitle: "空闲洗衣机", systemImageName: "washer")
        AppShortcut(intent: CampusCodeIntent(), phrases: [
            "打开\(.applicationName)的校园码", "用\(.applicationName)打开校园码"
        ], shortTitle: "打开校园码", systemImageName: "qrcode")
        AppShortcut(intent: ShuttleScheduleIntent(), phrases: [
            "用\(.applicationName)查校车", "打开\(.applicationName)的校车时刻表"
        ], shortTitle: "校车时刻表", systemImageName: "bus")
    }
}
