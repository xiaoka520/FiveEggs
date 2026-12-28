import CoreGraphics
import Foundation
import Testing
@testable import FiveEggs

@MainActor
struct IconMotionTests {
    @Test func onlyFastSpinsTriggerEffects() {
        let motion = IconMotion()
        motion.spin(by: 900)
        #expect(motion.burst == nil)
        motion.spin(by: 150)
        #expect(motion.burst == nil)
        motion.spin(by: 900)
        #expect(motion.burst?.direction == 1)
        motion.dragChanged(.zero)
        #expect(motion.burst == nil)
        motion.dragEnded(velocity: CGSize(width: -2_400, height: 0))
        #expect(motion.burst?.direction == -1)
    }

    @Test(arguments: IconSpinEffect.allCases)
    func effectFinishesWhileIconCoasts(_ effect: IconSpinEffect) {
        let motion = IconMotion()
        motion.spin(by: 2_200)
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let duration = effect == .peek ? 1.6 : 0.95
        for tick in 0...100 {
            let elapsed = Double(tick) / 60
            motion.step(to: start.addingTimeInterval(elapsed), effect: effect)
            if abs(elapsed - duration) > 0.001 {
                #expect((motion.burst != nil) == (elapsed < duration))
            }
        }
        #expect(motion.isCoasting)
    }

    @Test func peekCanFinishAfterLanding() {
        let motion = IconMotion()
        motion.spin(by: 1_800)
        motion.spin(by: -1_800)
        let start = Date(timeIntervalSinceReferenceDate: 0)
        for tick in 0...100 {
            motion.step(to: start.addingTimeInterval(Double(tick) / 60), effect: .peek)
            if tick == 60 {
                #expect(!motion.isCoasting)
                #expect(motion.isAnimating)
            }
        }
        #expect(!motion.isAnimating)
        #expect(motion.landings == 1)
    }
}
