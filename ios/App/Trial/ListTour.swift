import SwiftUI

/// `-tour 2`: from the bottom to the first message and back, twice, a screen at each frame. Says what the app
/// weighs each time that it is back at the bottom: it must settle.
@MainActor @Observable
final class ListTour {
    static let shared = ListTour()

    private(set) var result: String?

    func run() async {
        try? await Task.sleep(for: .seconds(1))
        guard let list = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first.flatMap(FrameMeter.findList)
        else { return }
        var lines = ["start \(Self.weight) MB, \(list.cellCount) cells"]
        for _ in 0..<max(2, UserDefaults.standard.integer(forKey: "tour")) {
            let start = ContinuousClock.now
            list.delegate?.scrollViewWillBeginDragging?(list)
            var still = 0
            while still < 40 {  // older messages come a page at a time: the end is where nothing comes any more
                let before = list.contentOffset.y
                await move(list, by: list.bounds.height)
                still = list.contentOffset.y == before ? still + 1 : 0
            }
            let top = list.ids.last?.message ?? ""
            while list.contentOffset.y > -list.contentInset.top { await move(list, by: -list.bounds.height) }
            list.delegate?.scrollViewDidEndDecelerating?(list)
            try? await Task.sleep(for: .seconds(1))
            let seconds = (ContinuousClock.now - start).formatted(.units(allowed: [.seconds]))
            lines.append("\(Self.weight) MB, \(list.cellCount) cells, \(list.ids.count) rows up to \(top), \(seconds)")
        }
        result = lines.joined(separator: " | ")
        print("tour: \(result ?? "")")
    }

    private func move(_ list: RowList, by distance: CGFloat) async {
        let end = max(-list.contentInset.top, list.contentSize.height + list.contentInset.bottom - list.bounds.height)
        list.contentOffset.y = min(max(list.contentOffset.y + distance, -list.contentInset.top), end)
        try? await Task.sleep(for: .milliseconds(16))
    }

    /// What iOS counts against the app, in megabytes.
    private static var weight: Int {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return status == KERN_SUCCESS ? Int(info.phys_footprint) / 1_048_576 : 0
    }
}
