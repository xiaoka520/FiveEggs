import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct EvaluationTests {
    @Test func evaluationDates() throws {
        let window = try #require(EvaluationWindow(start: "2026-12-28", end: "2026-12-28", linked: true))
        let midnight = try #require(ISO8601DateFormatter().date(from: "2026-12-27T16:00:00Z"))
        #expect(!window.isOpen(at: midnight.addingTimeInterval(-1)))
        #expect(window.isOpen(at: midnight))
        #expect(window.isOpen(at: midnight.addingTimeInterval(86399)))
        #expect(!window.isOpen(at: midnight.addingTimeInterval(86400)))
        let next = try #require(EvaluationWindow(start: "2026/12/28 09:00", end: "2026-12-28 10:20:30", linked: false))
        #expect(!next.isOpen(at: next.start))
        #expect(EvaluationWindow.nextCheck([window, next], count: 2, at: midnight) == next.start)
        #expect(EvaluationWindow.nextCheck([window], count: 2, at: midnight) == midnight.addingTimeInterval(900))
        #expect(EvaluationWindow(start: "", end: "未知", linked: true) == nil)
    }

    #if DEBUG
    @Test func redactedDiagnostics() async {
        let privateURL = URL(string: "https://example.org/?private-test-marker")!
        let error = URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: privateURL])
        let id = UUID()
        let receipt = await EvaluationReceipt.performOnce {
            try await EvaluationDiagnostics.trace(.submit, demo: true, id: id) {
                try await EvaluationDiagnostics.clientCall { () async throws -> Void in throw error }
            }
        }
        #expect(receipt == .unconfirmed)
        let lines = EvaluationDiagnostics.entries.filter { $0.contains(id.uuidString.prefix(8)) }
        #expect(lines.count == 4)
        #expect(lines.last?.contains("submit failed network=-1001") == true)
        #expect(!lines.joined().contains("private-test-marker"))
        #expect(EvaluationDiagnostics.reason(TeachingEvaluationError.httpStatus(503)) == "HTTP=503")
        #expect(EvaluationDiagnostics.reason(TeachingEvaluationError.writeUnconfirmed) == "writeUnconfirmed")
    }
    #endif

    @Test func refreshedCoursesKeepDistinctIdentitiesAndNewScores() {
        func course(_ total: String) -> EvaluationCourse {
            EvaluationCourse(code: "A", name: "数学", teacher: "陈老师", category: "理论",
                             total: total, evaluated: true, submitted: false, original: nil)
        }
        let previous = [course("80"), course("90")]
        let updated = [course("85"), course("95")].matchingRows(in: previous, by: \.rowKey, id: \.id)
        #expect(updated.map(\.id) == previous.map(\.id))
        #expect(updated.map(\.total) == ["85", "95"])
    }

    @Test func numericLimits() {
        let item = EvaluationQuestion(id: "x", prompt: "", maximum: 10, score: nil)
        for bad in ["", "-1", "10.01", "1.000", "1.", "1e1", "5x", "NaN", "1,2.3"] {
            #expect(item.parse(bad) == nil)
        }
        #expect(item.parse("0") == 0)
        #expect(item.parse("10.00") == 10)
        #expect(item.parse("1,25") == Decimal(string: "1.25"))
    }

    @Test func uncertainWritesAreNeverReplayed() async {
        let errors: [Error] = [URLError(.timedOut), TeachingEvaluationError.writeUnconfirmed,
                               TeachingEvaluationError.staleSession]
        for error in errors {
            var calls = 0
            let result = await EvaluationReceipt.performOnce {
                calls += 1
                throw error
            }
            #expect(calls == 1)
            #expect(result == ((error as? TeachingEvaluationError) == .staleSession ? .stale : .unconfirmed))
        }
    }

    @Test func demoIsolationAndFinality() async throws {
        let source = EvaluationSource.demo(DemoEvaluations())
        let batch = try await source.batches()[0]
        let courses = try await source.courses(batch)
        #expect(courses[0].code == courses[1].code)
        #expect(!courses[2].editable)
        let sheet = try await source.sheet(courses[0])
        #expect(sheet.questions.allSatisfy { $0.score == nil })
        #expect(sheet.answers(["0":"1"]) == nil)
        let answers = ["0":"23.5", "1":"31", "2":"20"]
        try await source.write(sheet, input: answers, comment: "A+B", submit: false)
        let saved = try await source.courses(batch)
        #expect(saved[0].evaluated && !saved[0].submitted && !saved[1].evaluated)
        let reopened = try await source.sheet(saved[0])
        #expect(reopened.comment == "A+B")
        #expect(reopened.questions[0].score == Decimal(string: "23.5"))
        try await source.write(reopened, input: answers, comment: "A+B", submit: true)
        let final = try await source.courses(batch)
        #expect(final[0].submitted && !final[0].editable)
        await #expect(throws: TeachingEvaluationError.unavailable) {
            try await source.write(sheet, input: answers, comment: "", submit: false)
        }
    }
}
