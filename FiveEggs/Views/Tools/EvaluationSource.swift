import Foundation
import WUSTFoundation

struct EvaluationBatch: Identifiable {
    var id = UUID()
    let name, term, category, start, end: String
    let original: TeachingEvaluationBatch?
    var available: Bool {
        guard let original else { return true }
        return EvaluationWindow(original)?.isOpen(at: .now) ?? (original.listURL != nil)
    }
}

struct EvaluationCourse: Identifiable {
    var id = UUID()
    let code, name, teacher, category: String
    var total: String
    var evaluated, submitted: Bool
    let original: TeachingEvaluationCourse?
    var editable: Bool { !submitted && (original == nil || original?.editURL != nil) }
}

// 仅复用视图身份。始终使用新返回的业务对象、会话与问卷链接。
// 同名或同教师的多条记录按出现顺序分别匹配，避免复用同一个 ID。
extension Array where Element: Identifiable, Element.ID == UUID {
    func matchingRows(in previous: Self, by key: (Element) -> [String],
                      id: WritableKeyPath<Element, UUID>) -> Self {
        var ids = Dictionary(grouping: previous.reversed(), by: key).mapValues { $0.map(\.id) }
        return map { item in
            var row = item
            if let existing = ids[key(item)]?.popLast() { row[keyPath: id] = existing }
            return row
        }
    }
}

extension EvaluationBatch {
    var rowKey: [String] { [term, name, category, start, end] }
}

extension EvaluationCourse {
    var rowKey: [String] { [code, teacher, name, category] }
}

struct EvaluationQuestion: Identifiable {
    let id, prompt: String
    let maximum: Decimal
    let score: Decimal?

    func parse(_ input: String) -> Decimal? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard text.count <= 38, text.wholeMatch(of: /[0-9]+(?:\.[0-9]{1,2})?/) != nil,
              let number = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
              number >= 0, number <= maximum else { return nil }
        return number
    }
}

struct EvaluationSheet: Identifiable {
    let id = UUID()
    let course: EvaluationCourse
    let questions: [EvaluationQuestion]
    let prompt, comment: String
    let canSave, canSubmit: Bool
    let original: TeachingEvaluationForm?

    func answers(_ input: [String: String]) -> [String: Decimal]? {
        var scores = [String: Decimal]()
        for question in questions {
            guard let value = question.parse(input[question.id] ?? "") else { return nil }
            scores[question.id] = value
        }
        return scores.isEmpty ? nil : scores
    }
}

enum EvaluationReceipt: Equatable {
    case confirmed, stale, unconfirmed

    // A failed response cannot tell us whether the school processed the request.
    @MainActor
    static func performOnce(_ write: () async throws -> Void) async -> Self {
        do {
            try await write()
            return .confirmed
        } catch where WUSTOperation.evaluationChange.failure(for: error).code == .staleSession {
            return .stale
        } catch {
            return .unconfirmed
        }
    }
}

nonisolated struct EvaluationWindow: Codable, Sendable {
    let start, end: Date
    let linked: Bool

    @MainActor init?(_ batch: TeachingEvaluationBatch) {
        self.init(start: batch.startDate, end: batch.endDate, linked: batch.listURL != nil)
    }

    @MainActor init?(start: String, end: String, linked: Bool) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = AcademicCalendar.shanghai
        formatter.timeZone = AcademicCalendar.timeZone
        func parse(_ raw: String, closing: Bool) -> Date? {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "/", with: "-")
            let parts = value.split(separator: ":").count
            guard (1...3).contains(parts) else { return nil }
            formatter.dateFormat = ["yyyy-MM-dd", "yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss"][parts - 1]
            guard let date = formatter.date(from: value) else { return nil }
            if closing && parts == 1 { return formatter.calendar.date(byAdding: .day, value: 1, to: date) }
            return date
        }
        guard let from = parse(start, closing: false), let until = parse(end, closing: true),
              from < until else { return nil }
        self.start = from
        self.end = until
        self.linked = linked
    }

    func isOpen(at now: Date) -> Bool { linked && start <= now && now < end }

    static func nextCheck(_ windows: [Self], count: Int, at now: Date) -> Date {
        let boundary = windows.flatMap { [$0.start, $0.end] }.filter { $0 > now }.min()
        let retry = now.addingTimeInterval(900)
        guard windows.count == count, windows.contains(where: { $0.isOpen(at: now) }) else {
            return min(boundary ?? retry, retry)
        }
        return boundary ?? retry
    }
}

extension CampusSession {
    static let evaluationCacheKey = "evaluation.windows.v1"

    func checkEvaluations() async {
        guard !checkingEvaluations else { return }
        checkingEvaluations = true
        defer { checkingEvaluations = false }
        if evaluationWindows == nil {
            let saved = await cache.read([EvaluationWindow].self, key: Self.evaluationCacheKey, query: true)
            guard !Task.isCancelled else { return }
            if evaluationWindows == nil { evaluationWindows = saved ?? [] }
        }
        if let nextEvaluationCheck, nextEvaluationCheck > .now { return }
        let now = Date.now
        hasOpenEvaluation = evaluationWindows?.contains { $0.isOpen(at: now) } == true
        evaluationBatches = nil
        nextEvaluationCheck = nil
        _ = try? await EvaluationDiagnostics.trace(.batches, demo: false) {
            try await EvaluationSource.school(self).batches()
        }
    }
}

@MainActor
enum EvaluationSource {
    case school(CampusSession)
    case demo(DemoEvaluations)

    var simulated: Bool { if case .demo = self { return true }; return false }

    func batches() async throws -> [EvaluationBatch] {
        switch self {
        case .demo(let demo): return [demo.batch]
        case .school(let campus):
            if let request = campus.evaluationRequest { return try await request.value }
            let request = Task { @MainActor in
                try await Self.fetchBatches(campus)
            }
            campus.evaluationRequest = request
            defer { campus.evaluationRequest = nil }
            return try await request.value
        }
    }

    private static func fetchBatches(_ campus: CampusSession) async throws -> [EvaluationBatch] {
        let token = await campus.cache.state()
        let items = try await campus.request(replay: .readOnly) { client in
            try await EvaluationDiagnostics.clientCall { try await client.fetchTeachingEvaluationBatches() }
        }
        let batches = items.map { EvaluationBatch(name: $0.name, term: $0.term, category: $0.category,
                                           start: $0.startDate, end: $0.endDate, original: $0) }
        try Task.checkCancellation()
        campus.evaluationBatches = batches
        let now = Date.now
        let windows = items.compactMap { EvaluationWindow($0) }
        campus.evaluationWindows = windows
        campus.hasOpenEvaluation = batches.contains(where: \.available)
        campus.nextEvaluationCheck = EvaluationWindow.nextCheck(windows, count: items.count, at: now)
        await campus.cache.write(windows, key: CampusSession.evaluationCacheKey, query: true, expected: token)
        return batches
    }

    func courses(_ batch: EvaluationBatch) async throws -> [EvaluationCourse] {
        switch self {
        case .demo(let demo): return demo.courses
        case .school(let campus):
            guard let batch = batch.original else { throw TeachingEvaluationError.unavailable }
            let items = try await campus.request(replay: .readOnly) { client in
                try await EvaluationDiagnostics.clientCall { try await client.fetchTeachingEvaluationCourses(in: batch) }
            }
            return items.map { EvaluationCourse(code: $0.code, name: $0.name, teacher: $0.teacher,
                category: $0.category, total: $0.totalScore, evaluated: $0.isEvaluated,
                submitted: $0.isSubmitted, original: $0) }
        }
    }

    func sheet(_ course: EvaluationCourse) async throws -> EvaluationSheet {
        guard course.editable else { throw TeachingEvaluationError.unavailable }
        switch self {
        case .demo(let demo):
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-simulateSlowEvaluation") {
                try await Task.sleep(for: .seconds(3))
            }
            #endif
            return demo.sheet(course)
        case .school(let campus):
            guard let item = course.original else { throw TeachingEvaluationError.unavailable }
            let form = try await campus.request(replay: .readOnly) { client in
                try await EvaluationDiagnostics.clientCall { try await client.fetchTeachingEvaluationForm(for: item) }
            }
            return EvaluationSheet(course: course, questions: form.criteria.map {
                EvaluationQuestion(id: $0.id, prompt: $0.prompt, maximum: $0.maximum, score: $0.score)
            }, prompt: form.commentPrompt, comment: form.comment, canSave: form.canSave,
               canSubmit: form.canSubmit, original: form)
        }
    }

    // Only send the original form through its owning campus session. Never replay a write.
    func write(_ sheet: EvaluationSheet, input: [String: String], comment: String, submit: Bool) async throws {
        guard sheet.course.editable, submit ? sheet.canSubmit : sheet.canSave,
              let scores = sheet.answers(input) else { throw TeachingEvaluationError.invalidAnswers }
        switch self {
        case .demo(let demo):
            try demo.write(sheet.course, scores: scores, comment: comment, submit: submit)
        case .school(let campus):
            guard let form = sheet.original else { throw TeachingEvaluationError.unavailable }
            try await campus.request(replay: .never) { client in
                try await EvaluationDiagnostics.clientCall {
                    if submit { try await client.submitTeachingEvaluation(form, scores: scores, comment: comment) }
                    else { try await client.saveTeachingEvaluationDraft(form, scores: scores, comment: comment) }
                }
            }
        }
    }
}

@MainActor
final class DemoEvaluations {
    let batch = EvaluationBatch(name: String(localized: "期末教学评价"), term: String(localized: "2026–2027 学年第一学期"),
        category: String(localized: "本科教学"), start: "2026-12-01", end: "2027-01-15", original: nil)
    private(set) var courses = ["陈老师", "周老师", "林老师"].enumerated().map { index, teacher in
        EvaluationCourse(code: index == 2 ? "ENG101" : "MAT101",
            name: index == 2 ? String(localized: "大学英语") : String(localized: "高等数学"),
            teacher: teacher, category: String(localized: "理论课"), total: index == 2 ? "88" : "",
            evaluated: index == 2, submitted: index == 2, original: nil)
    }
    private var drafts: [UUID: ([String: Decimal], String)] = [:]

    func sheet(_ course: EvaluationCourse) -> EvaluationSheet {
        let draft = drafts[course.id]
        let prompts = [String(localized: "教学目标明确，重点突出"), String(localized: "讲解清晰，能回应学生的问题"),
                       String(localized: "作业与反馈有助于理解课程内容")]
        return EvaluationSheet(course: course, questions: prompts.enumerated().map { i, prompt in
            EvaluationQuestion(id: String(i), prompt: prompt, maximum: i == 1 ? 40 : 30, score: draft?.0[String(i)])
        }, prompt: String(localized: "意见与建议"), comment: draft?.1 ?? "", canSave: true, canSubmit: true, original: nil)
    }

    func write(_ course: EvaluationCourse, scores: [String: Decimal], comment: String, submit: Bool) throws {
        guard let i = courses.firstIndex(where: { $0.id == course.id }), !courses[i].submitted else {
            throw TeachingEvaluationError.unavailable
        }
        drafts[course.id] = (scores, comment)
        courses[i].total = NSDecimalNumber(decimal: scores.values.reduce(0, +)).stringValue
        courses[i].evaluated = true
        courses[i].submitted = submit
    }
}
