import SwiftUI
import WUSTFoundation

nonisolated struct CustomExam: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var term: String
    var name = ""
    var start: Date
    var end: Date
    var campus: String
    var room = ""
    var seat = ""

    @MainActor init(term: String, campus: TimetableCampus, now: Date = .now) {
        id = UUID()
        self.term = term
        let calendar = AcademicCalendar.shanghai
        let tomorrow = calendar.startOfDay(for: now).addingTimeInterval(86_400)
        self.campus = campus.title
        start = tomorrow
        end = tomorrow
        useMorningSchedule(campus)
    }

    @MainActor mutating func useMorningSchedule(_ campus: TimetableCampus) {
        guard let time = campus.classTime(sections: 1...2, location: nil) else { return }
        let day = AcademicCalendar.shanghai.startOfDay(for: start)
        start = day.addingTimeInterval(TimeInterval(time.lowerBound * 60))
        end = day.addingTimeInterval(TimeInterval(time.upperBound * 60))
    }

    @MainActor var valid: Bool {
        academicText(name) != nil && start < end && AcademicCalendar.shanghai.isDate(start, inSameDayAs: end)
    }

    @MainActor var selectedCampus: TimetableCampus? {
        TimetableCampus.allCases.first { campus == $0.title || campus == $0.title + "校区" }
    }

    @MainActor var arrangement: ExamArrangement {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = AcademicCalendar.shanghai
        format.timeZone = AcademicCalendar.shanghai.timeZone
        format.dateFormat = "yyyy-MM-dd HH:mm"
        let from = format.string(from: start)
        format.dateFormat = "HH:mm"
        let time = from + "-" + format.string(from: end)
        let weekday = AcademicCalendar.shanghai.component(.weekday, from: start)
        let fields = [
            ("学年学期", term), ("课程名称", name),
            ("星期", TimetableWeekGrid.weekdayTitles[(weekday + 5) % 7]),
            ("校区", selectedCampus.map { $0.title + "校区" } ?? campus),
            ("场地", TimetableClassroom.resolvedName(room) ?? ""),
            ("座位号", seat), ("时间", time)
        ]
            .compactMap { key, value in academicText(value).map { ExamField(name: key, value: $0) } }
        return ExamArrangement(source: .selfRequested, fields: fields, timeRange: .init(start: start, end: end))
    }
}

/// User entries live outside the disposable academic query cache.
@MainActor @Observable
final class CustomExamStore {
    typealias Version = CloudTimetable.Version<CustomExam?>
    typealias Snapshot = [String: Version]

    private let defaults: UserDefaults
    private let key: String
    private(set) var snapshot: Snapshot = [:]
    private(set) var readFailed = false
    @ObservationIgnored var onLocalChange: (() -> Void)?

    var entries: [CustomExam] {
        snapshot.values.compactMap(\.value).sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
    }

    init(studentID: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "exams.custom." + AcademicEvent.digest(studentID)
        guard let data = defaults.data(forKey: key) else { return }
        let decoder = JSONDecoder()
        if let current = try? decoder.decode(Snapshot.self, from: data) {
            snapshot = current
        } else if let legacy = try? decoder.decode([CustomExam].self, from: data) {
            // Existing UUIDs must survive migration on every device.
            for exam in legacy {
                snapshot[exam.id.uuidString] = Version(value: exam, modifiedAt: .distantPast)
            }
        } else {
            readFailed = true
        }
    }

    func exam(id: UUID) -> CustomExam? { snapshot[id.uuidString]?.value }

    func save(_ exam: CustomExam, deleting: Bool = false) throws {
        guard !readFailed, deleting || exam.valid else { throw CocoaError(.fileWriteUnknown) }
        let id = exam.id.uuidString
        let previous = snapshot[id]?.modifiedAt ?? .distantPast
        var next = snapshot
        next[id] = Version(value: deleting ? nil : exam, modifiedAt: max(.now, previous.addingTimeInterval(0.001)))
        try persist(next)
        onLocalChange?()
    }

    func merging(_ remote: Snapshot) throws -> Snapshot {
        guard !readFailed, remote.allSatisfy({ id, version in
            UUID(uuidString: id) != nil && (version.value.map { $0.id.uuidString == id && $0.valid } ?? true)
        }) else { throw CocoaError(.fileReadCorruptFile) }
        return snapshot.merging(remote) { local, cloud in
            // Keep deletion markers so an offline copy cannot restore a removed exam.
            if local.modifiedAt == cloud.modifiedAt && local.value == nil { return local }
            return local.modifiedAt > cloud.modifiedAt ? local : cloud
        }
    }

    func apply(_ remote: Snapshot) throws {
        // An edit can arrive while CloudKit is saving. Merge against the latest local state.
        let updated = try merging(remote)
        if updated != snapshot { try persist(updated) }
    }

    private func persist(_ next: Snapshot) throws {
        defaults.set(try JSONEncoder().encode(next), forKey: key)
        snapshot = next
    }
}

struct CustomExamForm: View {
    let store: CustomExamStore
    @State var draft: CustomExam
    @State private var failed = false
    @State private var timeEdited = false
    @Environment(\.dismiss) private var dismiss

    private var editing: Bool { store.exam(id: draft.id) != nil }

    private var campusSelection: Binding<TimetableCampus?> {
        Binding(get: { draft.selectedCampus }, set: { campus in
            draft.campus = campus?.title ?? ""
            if let campus, !editing, !timeEdited { draft.useMorningSchedule(campus) }
        })
    }

    private func timeBinding(_ keyPath: WritableKeyPath<CustomExam, Date>) -> Binding<Date> {
        Binding(get: { draft[keyPath: keyPath] }, set: { time in
            timeEdited = true
            draft[keyPath: keyPath] = time
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("考试名称", text: $draft.name)
                    if !draft.term.isEmpty { LabeledContent("学期", value: draft.term) }
                } footer: {
                    Text("可在「iCloud 同步」中开启自定义考试同步，包含考场和座位号")
                }
                Section {
                    Picker("校区", selection: campusSelection) {
                        ForEach(TimetableCampus.allCases) { campus in
                            Text("\(String(localized: String.LocalizationValue(campus.title)))校区").tag(Optional(campus))
                        }
                        Text("其他").tag(TimetableCampus?.none)
                    }
                    if campusSelection.wrappedValue == nil {
                        TextField("校区", text: $draft.campus)
                    }
                    DatePicker("日期", selection: Binding(get: { draft.start }, set: { date in
                        let offset = date.timeIntervalSince(draft.start)
                        draft.start = date
                        draft.end = draft.end.addingTimeInterval(offset)
                    }), displayedComponents: .date)
                    DatePicker("开始时间", selection: timeBinding(\.start), displayedComponents: .hourAndMinute)
                    DatePicker("结束时间", selection: timeBinding(\.end), displayedComponents: .hourAndMinute)
                    if draft.end <= draft.start {
                        Text("结束时间须晚于开始时间").foregroundStyle(.red).font(.footnote)
                    }
                } footer: {
                    Text("按北京时间填写")
                }
                Section {
                    TextField("地点或教室编号", text: $draft.room)
                    if let name = TimetableClassroom.name(fromCode: draft.room) {
                        LabeledContent("考场", value: name)
                    } else if let code = TimetableClassroom.code(fromName: draft.room) {
                        LabeledContent("教室编号", value: code)
                    }
                    TextField("座位号", text: $draft.seat)
                } header: { Text("选填") }
                if editing {
                    Section {
                        TwoTapConfirmationButton("删除考试", confirmation: "再次点击确认删除", role: .destructive) {
                            save(deleting: true)
                        }
                    }
                }
            }
            .environment(\.timeZone, AcademicCalendar.shanghai.timeZone)
            .formStyle(.grouped)
            .navigationTitle(editing ? "编辑考试" : "添加考试")
            .fiveEggsSheetTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { save() }.disabled(!draft.valid)
                }
            }
            .alert("无法保存自定义考试", isPresented: $failed) {}
        }
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 500)
        #endif
    }

    private func save(deleting: Bool = false) {
        do {
            try store.save(draft, deleting: deleting)
            AppDebug.log("customExam.saved deleting=\(deleting)")
            dismiss()
        } catch {
            AppDebug.log("customExam.failed type=\(type(of: error))")
            failed = true
        }
    }
}
