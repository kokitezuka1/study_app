import UIKit

/// エージェントの今の様子（ドットのテーマの時だけ、画面の上に出すタイル）。
/// 左に点の輪（考えている間は回る・中にステップの数）、真ん中に「01 ・エージェント」と状態、右にツールと変更の数。
final class AgentDotStatusView: DotTileView {
    /// 状態（点の文字で出す英字と、読み上げの日本語）。
    enum Phase: Equatable {
        case ready
        case thinking
        case waiting
        case done

        var word: String {
            switch self {
            case .ready: "READY"
            case .thinking: "THINKING..."
            case .waiting: "WAIT"
            case .done: "DONE"
            }
        }

        var spoken: String {
            switch self {
            case .ready: "待機中"
            case .thinking: "考えています"
            case .waiting: "確認を待っています"
            case .done: "終わりました"
            }
        }
    }

    /// 表の行から数える（ステップ = 実行した命令、ツール = 使った命令の種類、変更 = 戻せる変更）。
    struct Counts: Equatable {
        var steps = 0
        var tools = 0
        var changes = 0

        static func from(_ items: [AgentItem]) -> Counts {
            var counts = Counts()
            var names = Set<String>()
            for item in items {
                guard case .step(let step) = item.kind else { continue }
                counts.steps += 1
                names.insert(step.name)
                if step.historyID != nil { counts.changes += 1 }
            }
            counts.tools = names.count
            return counts
        }
    }

    private let ring = DotRingView()
    private let stepsLabel = DotMatrixLabel(pitch: 2, color: DotTheme.dotNeutral)
    private let heading = DotHeadingView(number: 1, title: "エージェント")
    private let phaseLabel = DotMatrixLabel(pitch: 2.6, color: DotTheme.text)
    private let statusLabel = UILabel()
    private let toolsLabel = DotMatrixLabel(pitch: 2, color: DotTheme.dotNeutral)
    private let changesLabel = DotMatrixLabel(pitch: 2, color: DotTheme.dotNeutral)

    override init(frame: CGRect) {
        super.init(frame: frame)
        ring.translatesAutoresizingMaskIntoConstraints = false
        ring.dotCount = 40
        ring.dotDiameter = 3
        stepsLabel.translatesAutoresizingMaskIntoConstraints = false
        stepsLabel.textAlignment = .center
        addSubview(ring)
        addSubview(stepsLabel)

        statusLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12))
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = DotTheme.textSecondary
        statusLabel.numberOfLines = 1
        let middle = UIStackView(arrangedSubviews: [heading, phaseLabel, statusLabel])
        middle.translatesAutoresizingMaskIntoConstraints = false
        middle.axis = .vertical
        middle.alignment = .leading
        middle.spacing = 8
        addSubview(middle)

        let stats = UIStackView(arrangedSubviews: [
            Self.stat(title: "ツール", value: toolsLabel),
            Self.separator(),
            Self.stat(title: "変更", value: changesLabel),
        ])
        stats.translatesAutoresizingMaskIntoConstraints = false
        stats.axis = .horizontal
        stats.alignment = .center
        stats.spacing = 14
        addSubview(stats)

        middle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // 高さはふつう 108 点。文字を大きくする設定では、真ん中の文字に合わせて伸びる。
        let preferredHeight = heightAnchor.constraint(equalToConstant: 108)
        preferredHeight.priority = .defaultLow
        NSLayoutConstraint.activate([
            preferredHeight,
            heightAnchor.constraint(greaterThanOrEqualToConstant: 108),
            ring.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            ring.centerYAnchor.constraint(equalTo: centerYAnchor),
            ring.widthAnchor.constraint(equalToConstant: 72),
            ring.heightAnchor.constraint(equalToConstant: 72),
            stepsLabel.centerXAnchor.constraint(equalTo: ring.centerXAnchor),
            stepsLabel.centerYAnchor.constraint(equalTo: ring.centerYAnchor),
            middle.leadingAnchor.constraint(equalTo: ring.trailingAnchor, constant: 18),
            middle.centerYAnchor.constraint(equalTo: centerYAnchor),
            middle.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 16),
            middle.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -16),
            middle.trailingAnchor.constraint(lessThanOrEqualTo: stats.leadingAnchor, constant: -12),
            stats.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            stats.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        shouldGroupAccessibilityChildren = true
        update(phase: .ready, status: nil, counts: Counts())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private static func stat(title: String, value: DotMatrixLabel) -> UIView {
        let label = UILabel()
        label.text = title
        label.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 11, weight: .medium))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = DotTheme.textSecondary
        label.isAccessibilityElement = false
        let stack = UIStackView(arrangedSubviews: [label, value])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.isAccessibilityElement = true
        stack.accessibilityLabel = title
        return stack
    }

    private static func separator() -> UIView {
        let line = UIView()
        line.backgroundColor = DotTheme.hairline
        line.translatesAutoresizingMaskIntoConstraints = false
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return line
    }

    func update(phase: Phase, status: String?, counts: Counts) {
        phaseLabel.text = phase.word
        phaseLabel.spokenText = phase.spoken
        phaseLabel.dotColor = phase == .waiting ? DotTheme.accent : DotTheme.text
        statusLabel.text = status ?? (phase == .ready ? "依頼を書くと、ここに進み具合が出ます" : " ")
        ring.isThinking = phase == .thinking
        // 光る割合 = 実行した命令のうち、戻せる変更になったもの。
        ring.progress = counts.steps == 0 ? 0 : CGFloat(counts.changes) / CGFloat(counts.steps)
        stepsLabel.text = "\(counts.steps)"
        stepsLabel.spokenText = "ステップ \(counts.steps)"
        toolsLabel.text = "\(counts.tools)"
        toolsLabel.superview?.accessibilityLabel = "ツール \(counts.tools)"
        changesLabel.text = "\(counts.changes)"
        changesLabel.superview?.accessibilityLabel = "変更 \(counts.changes)"
    }
}
