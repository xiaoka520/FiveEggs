#if os(macOS)
import AppKit
import Testing
@testable import FiveEggs

@MainActor
struct OTPClipboardTests {
    @Test func expiresWithoutReadingOrClearingTheNextCopy() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = OTPClipboard(pasteboard: board)
        #expect(clipboard.copy("123456", expiresAt: .now.addingTimeInterval(0.1)))
        #expect(board.string(forType: .string) == "123456")
        for _ in 0..<40 where board.string(forType: .string) != nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(board.string(forType: .string) == nil)
        #expect(clipboard.copy("123456", expiresAt: .now.addingTimeInterval(30)))
        board.clearContents()
        board.setString("subsequent copy", forType: .string)
        clipboard.clearIfOwned()
        #expect(!clipboard.copy("expired", expiresAt: .distantPast))
        #expect(board.string(forType: .string) == "subsequent copy")
    }
}
#endif
