import UIKit

/// 苦手の記録の上のタイル（ドットのテーマの時だけ）。
/// 「01 ・苦手」、苦手の合計を大きな点の数字、カード・付箋・AI の数、最近14日の暗記を点の棒（まちがえた分は赤橙）。
final class WeakDotHeaderView: UIView {
    static let height: CGFloat = 268

    private let tile = DotTileView()
    private let heading = DotHeadingView(number: 1, title: "苦手")
    private let totalLabel = DotMatrixLabel(pitch: 4.4, color: DotTheme.text)
    private let totalCaption = UILabel()
    private let cardsLabel = DotMatrixLabel(pitch: 2, color: DotTheme.dotNeutral)
    private let stickersLabel = DotMatrixLabel(pitch: 2, color: DotTheme.dotNeutral)
    private let aiLabel = DotMatrixLabel(pitch: 2, color: DotTheme.dotNeutral)
    private let bars = DotBarsView()
    private let barsCaption = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        // 表の行と左右をそろえる。
        preservesSuperviewLayoutMargins = true
        tile.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tile)

        totalCaption.text = "苦手の合計"
        barsCaption.text = "最近14日の暗記（赤橙はまちがえた数）"
        for label in [totalCaption, barsCaption] {
            label.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 11, weight: .medium))
            label.adjustsFontForContentSizeCategory = true
            label.textColor = DotTheme.textSecondary
        }
        let left = UIStackView(arrangedSubviews: [heading, totalLabel, totalCaption])
        left.axis = .vertical
        left.alignment = .leading
        left.spacing = 10
        left.setCustomSpacing(16, after: heading)

        let stats = UIStackView(arrangedSubviews: [
            Self.stat("カード", cardsLabel), Self.stat("付箋", stickersLabel), Self.stat("AI", aiLabel),
        ])
        stats.axis = .horizontal
        stats.alignment = .top
        stats.spacing = 18

        let top = UIStackView(arrangedSubviews: [left, UIView(), stats])
        top.axis = .horizontal
        top.alignment = .top

        bars.rows = 6
        bars.translatesAutoresizingMaskIntoConstraints = false
        bars.isAccessibilityElement = true
        let stack = UIStackView(arrangedSubviews: [top, bars, barsCaption])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 10
        stack.setCustomSpacing(18, after: top)
        tile.addSubview(stack)

        NSLayoutConstraint.activate([
            tile.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            tile.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            tile.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
            tile.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: tile.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: tile.bottomAnchor, constant: -16),
            bars.heightAnchor.constraint(equalToConstant: 54),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private static func stat(_ title: String, _ value: DotMatrixLabel) -> UIView {
        let label = UILabel()
        label.text = title
        label.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 11, weight: .medium))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = DotTheme.textSecondary
        label.isAccessibilityElement = false
        value.isAccessibilityElement = false
        let stack = UIStackView(arrangedSubviews: [label, value])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.isAccessibilityElement = true
        stack.accessibilityLabel = title
        return stack
    }

    func update(_ report: WeakPointReport) {
        totalLabel.text = "\(report.weakTotal)"
        totalLabel.spokenText = "苦手の合計 \(report.weakTotal)"
        totalLabel.dotColor = report.weakTotal > 0 ? DotTheme.accent : DotTheme.text
        for (label, value, name) in [(cardsLabel, report.weakCards, "カード"), (stickersLabel, report.weakStickers, "付箋"),
                                     (aiLabel, report.weakAi, "AI")] {
            label.text = "\(value)"
            label.superview?.accessibilityLabel = "苦手な\(name) \(value)"
        }
        let days = report.history
        bars.values = days.map { Double($0.correct + $0.wrong) }
        bars.accentValues = days.map { Double($0.wrong) }
        let wrong = days.reduce(0) { $0 + $1.wrong }
        let total = days.reduce(0) { $0 + $1.correct + $1.wrong }
        bars.accessibilityLabel = "最近\(days.count)日の暗記 \(total)回、まちがえた \(wrong)回"
        bars.isHidden = days.isEmpty
        barsCaption.isHidden = days.isEmpty
    }
}
