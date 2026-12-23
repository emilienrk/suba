import SwiftUI

/// Counts the frames that come late, for the tests: `-meter 14` does it for 14 seconds. `XCTHitchMetric` cannot do it, it says 0 even when the app
/// stops for 80 ms. That is what `-stall YES` does twice a second or so, to check this very counter.
@MainActor @Observable
final class FrameMeter {
    static let shared = UserDefaults.standard.double(forKey: "meter") > 0 ? FrameMeter() : nil

    /// Milliseconds of delay for each second, the measure of Apple's hitches.
    private(set) var result = "…"

    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var start: CFTimeInterval = 0
    @ObservationIgnored private var last: CFTimeInterval = 0
    @ObservationIgnored private var expected: CFTimeInterval = 0
    @ObservationIgnored private var late = 0.0
    @ObservationIgnored private var worst = 0.0
    @ObservationIgnored private var frames = 0
    @ObservationIgnored private var log: [String] = []
    private let stalls = UserDefaults.standard.bool(forKey: "stall")

    /// Points a second, of the throw that is under way.
    @ObservationIgnored private var speed = 0.0
    @ObservationIgnored private var throwsLeft: [Double] = UserDefaults.standard.bool(forKey: "throw")
        ? [4_500, 6_000, -4_500, -6_000, 3_000, 6_000, -6_000, -3_000, 5_000, -5_000] : []
    @ObservationIgnored private weak var list: UIScrollView?

    func run() async {
        begin()
        try? await Task.sleep(for: .seconds(UserDefaults.standard.double(forKey: "meter")))
        end()
    }

    private func begin() {
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func end() {
        link?.invalidate()
        link = nil
        let seconds = last - start
        result = String(format: "%.1f ms/s, worst %.1f ms, %.0f frames/s", locale: Locale(identifier: "en"),
                        late * 1_000 / max(seconds, 0.001), worst * 1_000, Double(frames) / max(seconds, 0.001))
        print("meter: \(result)\n\(log.joined(separator: "\n"))")  // for `devicectl … launch --console`
    }

    @objc private func tick(_ link: CADisplayLink) {
        if last == 0 {
            start = link.timestamp
        } else {
            frames += 1
            let delay = link.timestamp - last - expected
            if delay > expected / 2 {
                late += delay
                worst = max(worst, delay)
                log.append(String(format: "  %.2f s: %.1f ms", link.timestamp - start, delay * 1_000))
            }
        }
        (last, expected) = (link.timestamp, link.targetTimestamp - link.timestamp)
        throwList(link)
        if stalls, frames.isMultiple(of: 60) { Thread.sleep(forTimeInterval: 0.08) }
    }

    /// `-throw YES`: throws up and down, slowed down like those of iOS. Not by the test robot: before each gesture it asks for the
    /// accessibility of the whole screen, and stops the app for about 100 ms.
    private func throwList(_ link: CADisplayLink) {
        if list == nil {
            guard !throwsLeft.isEmpty, link.timestamp - start > 1.5 else { return }
            list = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first.flatMap(Self.findList)
        }
        guard let list else { return }
        if abs(speed) < 200 {  // slower, it draws nothing new
            if speed != 0 { list.delegate?.scrollViewDidEndDecelerating?(list) }
            speed = throwsLeft.isEmpty ? 0 : throwsLeft.removeFirst()
            if speed != 0 { list.delegate?.scrollViewWillBeginDragging?(list) }
        }
        let seconds = link.targetTimestamp - link.timestamp
        let end = list.contentSize.height + list.contentInset.bottom - list.bounds.height
        list.contentOffset.y = min(max(list.contentOffset.y + speed * seconds, -list.contentInset.top), end)
        speed *= pow(UIScrollView.DecelerationRate.normal.rawValue, seconds * 1_000)
    }

    static func findList(in view: UIView) -> RowList? {
        if let list = view as? RowList { return list }
        return view.subviews.lazy.compactMap(findList).first
    }
}
