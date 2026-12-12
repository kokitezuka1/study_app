import UIKit

/// 4択クイズ・フラッシュカード・記述問題を最後まで終えたときの結果（今のアプリの AiQuizResultView）。
/// 何問できたか、間違えた問題の名前、やり直し・終了のボタン。
@MainActor
final class AIStudyResultView: UIView {
    var onRetryWrong: (() -> Void)?
    var onRestart: (() -> Void)?
    var onFinish: (() -> Void)?

    init(total: Int, wrongLabels: [String]) {
        super.init(frame: .zero)
        backgroundColor = AIStudyStyle.background
        let correct = total - wrongLabels.count
        let perfect = wrongLabels.isEmpty

        let symbol = UIImageView(image: UIImage(systemName: perfect ? "trophy.fill" : "flag.checkered"))
        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 56, weight: .regular)
        symbol.tintColor = perfect ? .systemYellow : .tintColor
        symbol.contentMode = .scaleAspectFit

        let heading = UILabel()
        heading.font = .preferredFont(forTextStyle: .title2)
        heading.adjustsFontForContentSizeCategory = true
        heading.text = perfect ? "全問クリア！" : "おつかれさま！"
        heading.textAlignment = .center

        let score = UILabel()
        score.font = .systemFont(ofSize: 34, weight: .bold)
        score.text = "○ \(correct) / \(total)"
        score.textAlignment = .center
        score.accessibilityLabel = "\(total)問中\(correct)問正解"

        let stack = UIStackView(arrangedSubviews: [symbol, heading, score])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 10
        stack.setCustomSpacing(16, after: score)

        if !perfect {
            let caption = UILabel()
            caption.font = .preferredFont(forTextStyle: .subheadline)
            caption.textColor = .secondaryLabel
            caption.text = "間違えたところ"
            caption.textAlignment = .center
            stack.addArrangedSubview(caption)
            let list = UILabel()
            list.font = .preferredFont(forTextStyle: .body)
            list.adjustsFontForContentSizeCategory = true
            list.numberOfLines = 0
            list.textAlignment = .center
            list.textColor = .systemRed
            list.text = wrongLabels.joined(separator: "\n")
            stack.addArrangedSubview(list)
            stack.setCustomSpacing(24, after: list)

            var retry = UIButton.Configuration.filled()
            retry.title = "間違えた問題だけもう一度（\(wrongLabels.count)問）"
            retry.image = UIImage(systemName: "arrow.counterclockwise")
            retry.imagePadding = 6
            retry.cornerStyle = .large
            retry.buttonSize = .large
            stack.addArrangedSubview(UIButton(configuration: retry, primaryAction: UIAction { [weak self] _ in self?.onRetryWrong?() }))
        }

        var restart = UIButton.Configuration.gray()
        restart.title = "最初からもう一度"
        restart.cornerStyle = .large
        restart.buttonSize = .large
        stack.addArrangedSubview(UIButton(configuration: restart, primaryAction: UIAction { [weak self] _ in self?.onRestart?() }))

        var finish = UIButton.Configuration.plain()
        finish.title = "終了する"
        stack.addArrangedSubview(UIButton(configuration: finish, primaryAction: UIAction { [weak self] _ in self?.onFinish?() }))

        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        scroll.addSubview(stack)
        let content = scroll.contentLayoutGuide
        let frame = scroll.frameLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 40),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            stack.centerXAnchor.constraint(equalTo: frame.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: frame.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: frame.trailingAnchor, constant: -20),
        ])
        let preferredWidth = stack.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -40)
        preferredWidth.priority = .defaultHigh
        preferredWidth.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 問題の画面で使う、角丸のカードの背景（グループの表と同じ色）。
@MainActor
enum AIStudyStyle {
    /// 画面の地（ドットのテーマなら黒に近い地）。
    @MainActor static var background: UIColor {
        DotTheme.isOn ? DotTheme.background : .systemGroupedBackground
    }

    /// カードの面（ドットのテーマならタイルの面）。
    @MainActor static var cardBackground: UIColor {
        DotTheme.isOn ? DotTheme.tile : .secondarySystemGroupedBackground
    }

    @MainActor
    static func card(_ content: UIView, padding: CGFloat = 20) -> UIView {
        let box = UIView()
        box.backgroundColor = cardBackground
        box.layer.cornerRadius = 16
        box.layer.cornerCurve = .continuous
        content.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: box.topAnchor, constant: padding),
            content.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -padding),
            content.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: padding),
            content.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -padding),
        ])
        return box
    }

    static func label(_ text: String, style: UIFont.TextStyle, color: UIColor = .label) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = color
        return label
    }

    /// 日付の短い書き方（12月12日 14:05）。
    static func dateText(_ date: Date) -> String {
        date.formatted(.dateTime.month(.defaultDigits).day().hour().minute())
    }
}
