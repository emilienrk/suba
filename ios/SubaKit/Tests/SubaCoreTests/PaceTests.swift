import Testing
@testable import SubaCore

@Suite struct PaceTests {
    private func seconds(_ pace: inout Pace) -> Double {
        var frames = 0
        while !pace.isIdle { _ = pace.advance(1 / 120); frames += 1 }
        return Double(frames) / 120
    }

    @Test(arguments: [(5, 0.3), (60, 0.3), (1_000, 1.5), (20_000, 1.5)])
    func timeToCatchUp(characters: Int, expected: Double) {
        var pace = Pace()
        pace.receive(characters)
        #expect(abs(seconds(&pace) - expected) < 0.02)
    }

    @Test func everythingIsShownOnce() {
        var pace = Pace(), shown = 0
        for burst in [3, 40, 1, 700, 12] {
            pace.receive(burst)
            for _ in 0..<7 { shown += pace.advance(1 / 60) }
        }
        pace.finish()
        for _ in 0..<16 { shown += pace.advance(1 / 60) }
        #expect(shown == 756 && pace.isIdle)
    }

    /// Words that come ten times a second must not be seen coming.
    @Test func burstsAreSmoothed() {
        var pace = Pace(), perTick: [Int] = []
        for tick in 0..<240 {
            if tick % 6 == 0 { pace.receive(40) }
            perTick.append(pace.advance(1 / 60))
        }
        #expect(perTick.dropFirst(60).allSatisfy { (5...8).contains($0) })
    }
}
