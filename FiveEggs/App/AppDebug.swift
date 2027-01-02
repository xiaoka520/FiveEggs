import Foundation
import OSLog
#if os(iOS) && canImport(MarketplaceKit)
import MarketplaceKit
#else
import StoreKit
#endif
import Synchronization

/// The console and exportable log share these events. Use fixed operation names, enum cases without payloads and type names.
/// Never interpolate request parameters, URLs, account data or error descriptions.
nonisolated enum AppDebug {
    // Fixed names only. Instruments can collect these even when exportable logs are off.
    static let performance = OSSignposter(subsystem: "top.listfx.FiveEggs", category: .pointsOfInterest)
    private static let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "AppDebug")

    private static let buffer = Mutex<[String]>([])

    #if DEBUG
    static let enabled = true
    #else
    private static let verified = Mutex(false)
    static var enabled: Bool { verified.withLock { $0 } }

    // A single archive can ship through both stores. Never persist the decision.
    private static let verification = Task {
        #if os(iOS) && canImport(MarketplaceKit)
        guard case .testFlight? = try? await AppDistributor.current else { return }
        #else
        guard let result = try? await AppTransaction.shared,
              case .verified(let transaction) = result,
              transaction.environment == .sandbox else { return }
        #endif
        verified.withLock { $0 = true }
        log("app.launch beta verified")
    }
    #endif

    static func start() {
        #if DEBUG
        StartupTraffic.begin()
        log("app.launch")
        #else
        _ = verification
        #endif
    }

    static func waitForVerification() async {
        #if !DEBUG
        await verification.value
        #endif
    }

    static var entries: [String] {
        guard enabled else { return [] }
        return buffer.withLock { $0 }
    }

    static func clear() {
        buffer.withLock { $0.removeAll() }
    }

    static func log(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let line = message()
        let stamp = Date.now.formatted(.iso8601.timeZone(separator: .colon).year().month().day().time(includingFractionalSeconds: true))
        buffer.withLock { entries in
            if entries.count >= 1_000 { entries.removeFirst() }
            entries.append("\(stamp)  \(line)")
        }
        #if DEBUG
        logger.debug("[FiveEggs] \(line, privacy: .public)")
        #else
        logger.info("[FiveEggs] \(line, privacy: .public)")
        #endif
    }

    /// Measure one attempt without changing retry or authentication decisions.
    @MainActor
    static func measure<Value>(_ operation: @autoclosure () -> String, _ body: () async throws -> Value) async rethrows -> Value {
        guard var trace = Trace(operation(), request: LoginDiagnostics.requestID) else { return try await body() }
        defer { trace.finish() }
        do {
            let value = try await body()
            trace.result("success")
            return value
        } catch {
            trace.failure(error)
            throw error
        }
    }

    struct Trace {
        private let start = ContinuousClock.now
        private let label: String
        private var outcome = "discarded"

        init?(_ operation: @autoclosure () -> String, id: UUID? = nil) {
            self.init(operation(), request: id.map { String($0.uuidString.prefix(8)) })
        }

        fileprivate init?(_ operation: @autoclosure () -> String, request: String?) {
            guard enabled else { return nil }
            let id = request ?? String(UUID().uuidString.prefix(8))
            label = "[\(id)] \(operation())"
            log("\(label) started")
        }

        mutating func result(_ status: StaticString) {
            outcome = status.description
        }

        mutating func failure(_ error: Error) {
            if campusReadCancelled(error) {
                outcome = "cancelled"
            } else {
                outcome = "failed reason=\(LoginDiagnostics.failure(error)) code=\((error as NSError).code)"
            }
        }

        func finish() {
            let elapsed = start.duration(to: .now).components
            let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
            log("\(label) \(Task.isCancelled ? "cancelled" : outcome) durationMs=\(ms)")
        }
    }
}

#if DEBUG
// Opt-in on a single launch. Never export log messages, task IDs, URLs or headers.
nonisolated enum StartupTraffic {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-FiveEggsMeasureStartup")
    private static let attempts = Mutex(0)
    private static let launchTime = ContinuousClock.now

    static func mark(_ operation: StaticString) {
        guard enabled else { return }
        let elapsed = launchTime.duration(to: .now).components
        let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
        if ms < 15000 { print("FE_PHASE \(operation) ms=\(ms)") }
    }
    static func credentialAttempt() {
        if enabled { attempts.withLock { $0 += 1 } }
    }

    static func begin() {
        guard enabled else { return }
        _ = launchTime
        let start = Date()
        Task.detached(priority: .utility) {
            do {
                try await Task.sleep(for: .seconds(16))
                let store = try OSLogStore(scope: .currentProcessIdentifier)
                let filter = NSPredicate(format: "subsystem == %@", "com.apple.CFNetwork")
                var sample = Sample()
                for case let event as OSLogEntryLog in try store.getEntries(at: store.position(date: start),
                                                                             matching: filter) {
                    let seconds = event.date.timeIntervalSince(start)
                    guard seconds >= 0, seconds < 15 else { continue }
                    sample.record(event.composedMessage, second: Int(seconds))
                }
                print("FE_STARTUP \(sample.summary) credentialFlows=\(attempts.withLock { $0 })")
            } catch {
                print("FE_STARTUP unavailable")
            }
        }
    }

    struct Sample {
        private var active = Set<Substring>()
        private var sent = Array(repeating: 0, count: 15)
        private var peak = 0
        private var started = 0
        private var responses = 0
        private var unmatched = 0

        mutating func record(_ message: String, second: Int) {
            guard sent.indices.contains(second), message.hasPrefix("Task <"),
                  let space = message.dropFirst(5).firstIndex(of: " ") else { return }
            let id = message[message.index(message.startIndex, offsetBy: 5)..<space]
            let event = message[space...].dropFirst()
            if event.hasPrefix("resuming,") { started += 1 }
            if event.hasPrefix("sent request,") {
                sent[second] += 1
                active.insert(Substring(String(id)))
                peak = max(peak, active.count)
            } else if event.hasPrefix("received response,") {
                responses += 1
                if active.remove(id) == nil { unmatched += 1 }
            } else if event.hasPrefix("finished") || event.hasPrefix("completed with error") {
                active.remove(id)
            }
        }

        var summary: String {
            "resumed=\(started) sent=\(sent.reduce(0, +)) responses=\(responses) unmatched=\(unmatched) pending=\(active.count) peakToHeaders=\(peak) perSecond=\(sent)"
        }
    }
}
#endif
