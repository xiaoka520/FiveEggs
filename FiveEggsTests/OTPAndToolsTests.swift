import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

struct OTPAndToolsTests {
    @Test @MainActor func toolSwitchWaitsForBothReturnEvents() {
        for gridFirst in [true, false] {
            var selection = ToolSelection()
            selection.select(.library)
            selection.select(.grades)
            #expect(selection.selected == .library)
            selection.beginReturn()
            selection.select(.library)
            selection.select(.grades)
            selection.select(.exams)
            if gridFirst { selection.finishReturn() } else { selection.selected = nil }
            #expect(selection.next == nil)
            if gridFirst { selection.selected = nil } else { selection.finishReturn() }
            #expect(selection.next == .exams)
            selection.openNext(available: [.library, .exams])
            #expect(selection.selected == .exams)
            #expect(selection.next == nil)
        }
    }

    @Test @MainActor func tapAfterGridAppearsBeforeBindingClears() {
        var selection = ToolSelection()
        selection.select(.library)
        selection.beginReturn()
        selection.finishReturn()
        selection.select(.exams)
        #expect(selection.selected == .library)
        selection.selected = nil
        #expect(selection.next == .exams)
        selection.openNext(available: [.library])
        #expect(selection.selected == nil)
        #expect(selection.next == nil)
    }

    @Test @MainActor func cancelledReturnDiscardsTap() {
        var selection = ToolSelection()
        selection.select(.library)
        selection.beginReturn()
        selection.select(.exams)
        selection.cancelReturn()
        #expect(selection.selected == .library)
        selection.selected = nil
        #expect(selection.next == nil)
        selection.select(.grades)
        #expect(selection.selected == .grades)
    }

    @Test func codeAndCountdownShareTheSameBoundary() throws {
        let seed = Data("12345678901234567890".utf8)
        for period in [30, 60] {
            let secret = try OTPSecret(seed: seed, parameters: .init(period: Double(period)))
            let boundary = Date(timeIntervalSince1970: Double(2 * period))
            let previous = try OTPReading(secret: secret, at: boundary.addingTimeInterval(-0.01))
            #expect(previous.code == "287082")
            #expect(previous.remaining(at: boundary.addingTimeInterval(-0.01)) == 1)
            #expect(previous.remaining(at: boundary) == nil)
            let current = try OTPReading(secret: secret, at: boundary)
            #expect(current.code == "359152")
            #expect(current.remaining(at: boundary) == period)
            #expect(current.remaining(at: boundary.addingTimeInterval(-1)) == nil)
        }
        let sample = try OTPReading(secret: OTPSecret(seed: seed), at: Date(timeIntervalSince1970: 1_111_111_109))
        #expect(sample.code == "081804")
    }

    @Test @MainActor func toolAccessTracksSessionAndFeatureFlags() {
        #expect(CampusTool.available(signedIn: true, demo: false, shuttle: true, notices: true) == CampusTool.allCases)
        let demo = CampusTool.available(signedIn: false, demo: true, shuttle: false, notices: false)
        #expect(demo.contains(.exams))
        #expect(demo.filter(\.usesMiniCard) == [.chaoxing, .zhihuishu, .weLearn, .educg, .pta])
        #expect(Set(demo).isDisjoint(with: [.shuttle, .notices]))
        #expect(CampusTool.available(signedIn: false, demo: false, notices: true) == [.laundry])
        #expect(CampusTool.available(signedIn: false, demo: true, notices: true).contains(.notices))
        #expect(CampusTool.available(signedIn: false, demo: false, notices: false) == [.laundry])
    }

    @Test @MainActor func toolOrderStaysInsideEachSection() {
        let all = CampusTool.allCases
        #expect(all.filter(\.usesMiniCard) == [.chaoxing, .zhihuishu, .weLearn, .educg, .pta])
        var order = ToolOrder("unknown,grades,grades")
        let visible = order.visible(all.filter { $0 != .exams }, in: .academics)
        order.move([.training], before: .grades, in: visible)
        let restored = ToolOrder(order.stored)
        #expect(restored.visible(all, in: .academics) == [.training, .exams, .grades, .credits, .secondClass, .evaluation])
        order.move([.library], before: .grades, in: visible)
        order.move([.zhihuishu], before: .grades, in: visible)
        #expect(order.stored == restored.stored)
        order.move([.shuttle], before: nil, in: [.shuttle, .library])
        #expect(order.visible(all, in: .services) == [.library, .shuttle])
        #expect(order.visible(all, in: .life) == [.notices, .laundry])
        order.move([.weLearn], before: .chaoxing, in: order.platforms(all))
        #expect(ToolOrder(order.stored).platforms(all) == [.weLearn, .chaoxing, .zhihuishu, .educg, .pta])
        #expect(order.visible(all, in: .academics) == restored.visible(all, in: .academics))
    }
}
