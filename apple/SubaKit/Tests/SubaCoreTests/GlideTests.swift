import Foundation
import SubaCore
import Testing

struct GlideTests {
    private let frame = 1.0 / 120

    /// A line of 25 points comes every `interval`. The speeds of each tenth of a second, once it is under way.
    private func follow(every interval: Double) -> (speeds: [Double], late: Double) {
        var glide = Glide(), place = 0.0, target = 0.0, late = 0.0, places: [Double] = []
        let period = Int((interval / frame).rounded())
        for number in 0..<720 {
            if number.isMultiple(of: period) { target += 25 }
            place += glide.advance(target - place, frame, scale: 3)
            #expect(place <= target)
            guard number >= 360 else { continue }
            late = max(late, target - place)
            if number.isMultiple(of: 6) { places.append(place) }
        }
        return (zip(places, places.dropFirst()).map { ($1 - $0) / frame / 6 }, late)
    }

    @Test(arguments: [0.12, 0.18, 0.3]) func linesThatFollowOneAnotherMoveEvenly(interval: Double) throws {
        let (speeds, late) = follow(every: interval)
        let mean = speeds.reduce(0, +) / Double(speeds.count)
        #expect(abs(mean - 25 / interval) < 15)
        for (one, next) in zip(speeds, speeds.dropFirst()) { #expect(abs(next - one) < 100) }
        #expect(late < 50, "two lines at most")
    }

    @Test(arguments: [400.0, -400, 1]) func itArrivesAndStays(distance: Double) {
        var glide = Glide(), place = 0.0
        for number in 1...120 {
            place += glide.advance(distance - place, frame, scale: 3)
            if number == 72 { #expect(abs(distance - place) < max(abs(distance) / 100, 1), "nearly there in 0.6 s") }
        }
        #expect(place == distance)
    }
}
