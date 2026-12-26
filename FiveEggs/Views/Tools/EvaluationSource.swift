import Foundation
import WUSTFoundation

struct EvaluationBatch: Identifiable {
    let id = UUID()
    let name, term, category, start, end: String
    let original: TeachingEvaluationBatch?
    var available: Bool { original == nil || original?.listURL != nil }
}

struct EvaluationCourse: Identifiable {
    let id = UUID()
    let code, name, teacher, category: String
    var total: String
    var evaluated, submitted: Bool
    let original: TeachingEvaluationCourse?
    var editable: Bool { !submitted && (original == nil || original?.editURL != nil) }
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
        } catch TeachingEvaluationError.staleSession {
            return .stale
        } catch {
            return .unconfirmed
        }
    }
}

extension CampusSession {
    var hasOpenEvaluation: Bool {
        evaluationBatches?.contains(where: \.available) == true
    }

    func checkEvaluations() async {
        guard !checkingEvaluations, evaluationCheckedAt.map({ Date.now.timeIntervalSince($0) >= 900 }) ?? true else { return }
        checkingEvaluations = true
        defer { checkingEvaluations = false }
        // Only a successful response changes the last known availability.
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
            let items = try await campus.request(replay: .readOnly) { client in
                try await EvaluationDiagnostics.clientCall { try await client.fetchTeachingEvaluationBatches() }
            }
            let batches = items.map { EvaluationBatch(name: $0.name, term: $0.term, category: $0.category,
                                               start: $0.startDate, end: $0.endDate, original: $0) }
            try Task.checkCancellation()
            campus.evaluationBatches = batches
            campus.evaluationCheckedAt = .now
            return batches
        }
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
