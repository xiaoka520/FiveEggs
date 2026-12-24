import SwiftUI
import WUSTFoundation
import OSLog

@MainActor
enum EvaluationDiagnostics {
    enum Step: String { case batches, courses, questionnaire, draft, submit, refreshAfterWrite, refreshAfterStale }

    #if DEBUG
    private static let key = "teaching.evaluation.diagnostics"
    private static let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "Evaluation")
    static var entries: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }

    // Never stringify an error payload, URL, form, user input or school identifier.
    static func reason(_ error: Error) -> String {
        switch error {
        case TeachingEvaluationError.httpStatus(let status): return "HTTP=\(status)"
        case TeachingEvaluationError.authenticationRequired: return "authenticationRequired"
        case TeachingEvaluationError.invalidPage: return "invalidPage"
        case TeachingEvaluationError.unavailable: return "unavailable"
        case TeachingEvaluationError.invalidAnswers: return "invalidAnswers"
        case TeachingEvaluationError.staleSession: return "staleSession"
        case TeachingEvaluationError.writeUnconfirmed: return "writeUnconfirmed"
        case WUSTLoginClientError.notAuthenticated: return "notAuthenticated"
        case WUSTLoginClientError.teachingSessionUnavailable: return "teachingUnavailable"
        case is SecondaryVerificationRequired: return "verificationRequired"
        case is CancellationError: return "cancelled"
        case let network as URLError: return "network=\(network.errorCode)"
        default: return String(describing: type(of: error))
        }
    }

    private static func append(_ event: String) {
        let line = "\(Date.now.ISO8601Format()) [\(LoginDiagnostics.requestID ?? "-")] \(event)"
        logger.debug("\(line, privacy: .public)")
        UserDefaults.standard.set(Array((entries + [line]).suffix(200)), forKey: key)
    }
    #endif

    static func trace<T>(_ step: Step, demo: Bool, id: UUID = UUID(),
                         _ operation: () async throws -> T) async rethrows -> T {
        #if DEBUG
        return try await LoginDiagnostics.$requestID.withValue(String(id.uuidString.prefix(8))) {
            let start = ContinuousClock.now
            let prefix = "\(demo ? "demo" : "school") \(step.rawValue)"
            append("\(prefix) start")
            do {
                let result = try await operation()
                var summary = ""
                if let list = result as? [EvaluationBatch] {
                    summary = " batches=\(list.count) available=\(list.filter(\.available).count)"
                } else if let list = result as? [EvaluationCourse] {
                    summary = " courses=\(list.count) editable=\(list.filter(\.editable).count) evaluated=\(list.filter(\.evaluated).count) submitted=\(list.filter(\.submitted).count)"
                } else if let form = result as? EvaluationSheet {
                    summary = " items=\(form.questions.count) canSave=\(form.canSave) canSubmit=\(form.canSubmit)"
                }
                append("\(prefix) ok\(summary) elapsed=\(start.duration(to: .now))")
                return result
            } catch {
                append("\(prefix) failed \(reason(error)) elapsed=\(start.duration(to: .now))")
                throw error
            }
        }
        #else
        return try await operation()
        #endif
    }

    static func clientCall<T>(_ call: () async throws -> T) async rethrows -> T {
        #if DEBUG
        append("session ready, calling WF")
        do {
            let result = try await call()
            append("WF returned successfully")
            return result
        } catch {
            append("WF failed \(reason(error))")
            throw error
        }
        #else
        return try await call()
        #endif
    }
}

#if DEBUG
struct EvaluationDiagnosticsView: View {
    @State private var entries = EvaluationDiagnostics.entries

    var body: some View {
        ScrollView {
            Text(entries.isEmpty ? String(localized: "暂无评价日志") : entries.joined(separator: "\n"))
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("评价诊断日志")
        .toolbar {
            if !entries.isEmpty {
                ShareLink(item: entries.joined(separator: "\n"))
                Button("清空", role: .destructive) {
                    EvaluationDiagnostics.clear()
                    entries = []
                }
            }
        }
    }
}
#endif
