import Foundation
import WUSTFoundation

@MainActor
enum AcademicResult {
    // Only a structurally valid response for the exact query may mean "empty".
    // WF has already checked column mapping, returned filters and pagination.
    static func hasGrades(_ report: GradeReport, for query: GradeQuery) throws -> Bool {
        guard report.query == query else { throw GradeError.selectionNotReflected }
        guard !report.records.isEmpty else {
            guard ["开课学期", "课程编号", "课程名称", "成绩"].allSatisfy(report.columns.contains)
            else { throw GradeError.invalidTableStructure }
            return false
        }
        return true
    }

    static func hasExams(_ schedule: ExamSchedule, for query: ExamQuery) throws -> Bool {
        guard !query.termID.isEmpty, schedule.query == query else { throw ExamError.selectionNotReflected }
        guard schedule.lists.count == 2,
              Set(schedule.lists.map(\.source)) == [.centralized, .selfRequested] else { throw ExamError.invalidTableStructure }
        if schedule.lists.contains(where: { !$0.arrangements.isEmpty }) { return true }
        for list in schedule.lists {
            guard ["学年学期", "课程编号", "课程名称", "时间"].allSatisfy(list.columns.contains),
                  list.columns.contains("考试场次") == (list.source == .centralized)
            else { throw ExamError.invalidTableStructure }
        }
        return false
    }

    // WF also accepts unpaged arrays. An empty array alone cannot tell us
    // whether the reader has returned all books or the list was incomplete.
    static func confirmedLoans(
        page: Int, previouslyPopulated: () async throws -> Bool,
        read: (Bool) async throws -> LibraryPage<LibraryLoan>,
        count: () async throws -> Int?
    ) async throws -> LibraryPage<LibraryLoan> {
        let result = try await confirm(hasRows: { (value: LibraryPage<LibraryLoan>) in
            guard value.currentPage == page, value.pageSize > 0 else { throw LibraryError.invalidPagination }
            return !value.items.isEmpty
        }, previouslyPopulated: previouslyPopulated, read: read)
        if result.items.isEmpty {
            guard result.totalItems == 0, page == 1, try await count() == 0 else {
                throw LibraryError.invalidPayload
            }
            try Task.checkCancellation()
        }
        return result
    }

    static func confirm<Value>(
        hasRows: (Value) throws -> Bool,
        previouslyPopulated: () async throws -> Bool,
        read: (_ confirming: Bool) async throws -> Value
    ) async throws -> Value {
        let first = try await read(false)
        try Task.checkCancellation()
        if try hasRows(first) { return first }
        guard try await previouslyPopulated() else { return first }
        try await Task.sleep(for: .milliseconds(500))
        let second = try await read(true)
        try Task.checkCancellation()
        _ = try hasRows(second)
        return second
    }
}
