import UIKit

/// A table upside down: its first row is the newest one, at the bottom of the screen. Reading older messages adds rows
/// after the last one, which never moves what is on screen.
final class FlippedTableView: UITableView {
    override init(frame: CGRect, style: UITableView.Style) {
        super.init(frame: frame, style: style)
        transform = CGAffineTransform(scaleX: 1, y: -1)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The rows near an edge would add the safe area to their height, and change as they move. The insets are ours.
    override var safeAreaInsets: UIEdgeInsets { .zero }

    /// The rows on screen, from top to bottom. The table would give every row from the newest, and build them all to do so:
    /// seconds for VoiceOver and for the tests.
    override var accessibilityElements: [Any]? {
        get { visibleCells.reversed() }
        set {}
    }

    override var automationElements: [Any]? {
        get { visibleCells.reversed() }
        set {}
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        switch direction {
        case .up: super.accessibilityScroll(.down)
        case .down: super.accessibilityScroll(.up)
        default: super.accessibilityScroll(direction)
        }
    }
}

final class FlippedCell: UITableViewCell {
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        transform = CGAffineTransform(scaleX: 1, y: -1)
        backgroundConfiguration = .clear()
        selectionStyle = .none
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var safeAreaInsets: UIEdgeInsets { .zero }
}
