import UIKit

/// 録音の一覧の1行。選んだ（再生中の）行は広がって、位置のスライダーと操作が出る（ボイスメモと同じ）。
@MainActor
final class RecordingCell: UITableViewCell {
    static let reuseID = "RecordingCell"

    var onPlay: (() -> Void)?
    var onInfo: (() -> Void)?
    var onSeek: ((TimeInterval) -> Void)?
    var onSkip: ((TimeInterval) -> Void)?
    var onOpenPage: (() -> Void)?
    var onShare: ((UIView) -> Void)?
    var onDelete: (() -> Void)?

    private let playButton = UIButton(type: .system)
    private let infoButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let statusLabel = UILabel()
    private let expanded = UIStackView()
    private let slider = UISlider()
    private let elapsedLabel = UILabel()
    private let remainingLabel = UILabel()
    private let backButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private let pageButton = UIButton(type: .system)
    private let shareButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private var duration: TimeInterval = 0
    private var isScrubbing = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        onPlay = nil
        onInfo = nil
        onSeek = nil
        onSkip = nil
        onOpenPage = nil
        onShare = nil
        onDelete = nil
        isScrubbing = false
    }

    // MARK: 中身

    func configure(recording: NoteRecording, status: String?, isActive: Bool, isPlaying: Bool, current: TimeInterval, duration: TimeInterval) {
        titleLabel.text = recording.displayTitle()
        var parts = [NoteRecording.format(recording.duration)]
        if recording.title != nil { parts.append(NoteRecording.shortDate(recording.startedAt)) }
        parts.append("\(recording.pageIndex + 1)ページで録音")
        subtitleLabel.text = parts.joined(separator: "・")
        statusLabel.text = status
        statusLabel.isHidden = status == nil
        expanded.isHidden = !isActive
        pageButton.configuration?.title = "\(recording.pageIndex + 1)ページ"
        updateProgress(isPlaying: isPlaying, current: current, duration: isActive ? duration : recording.duration)
        accessibilityLabel = [titleLabel.text, subtitleLabel.text, status].compactMap { $0 }.joined(separator: "、")
    }

    func updateProgress(isPlaying: Bool, current: TimeInterval, duration: TimeInterval) {
        self.duration = duration
        var config = playButton.configuration
        config?.image = UIImage(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
        playButton.configuration = config
        playButton.accessibilityLabel = isPlaying ? "一時停止" : "再生"
        guard !expanded.isHidden else { return }
        if !isScrubbing {
            slider.value = PlaybackMath.fraction(current: current, duration: duration)
        }
        let shown = isScrubbing ? Double(slider.value) * duration : current
        elapsedLabel.text = NoteRecording.format(shown)
        remainingLabel.text = PlaybackMath.remainingLabel(current: shown, duration: duration)
        slider.accessibilityValue = "\(NoteRecording.format(shown))／\(NoteRecording.format(duration))"
    }

    private func build() {
        var playConfig = UIButton.Configuration.plain()
        playConfig.image = UIImage(systemName: "play.circle.fill")
        playConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 30, weight: .regular)
        playConfig.contentInsets = .zero
        playButton.configuration = playConfig
        playButton.addAction(UIAction { [weak self] _ in self?.onPlay?() }, for: .primaryActionTriggered)

        var infoConfig = UIButton.Configuration.plain()
        infoConfig.image = UIImage(systemName: "info.circle")
        infoConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .body)
        infoButton.configuration = infoConfig
        infoButton.accessibilityLabel = "要約・文字起こし"
        infoButton.addAction(UIAction { [weak self] _ in self?.onInfo?() }, for: .primaryActionTriggered)

        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 1
        subtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = .secondaryLabel
        statusLabel.font = .preferredFont(forTextStyle: .caption1)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .tintColor

        let labels = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel, statusLabel])
        labels.axis = .vertical
        labels.spacing = 2

        let top = UIStackView(arrangedSubviews: [playButton, labels, infoButton])
        top.axis = .horizontal
        top.alignment = .center
        top.spacing = 10
        playButton.setContentHuggingPriority(.required, for: .horizontal)
        infoButton.setContentHuggingPriority(.required, for: .horizontal)

        // 広がった部分: スライダー、時間、操作。
        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.accessibilityLabel = "再生位置"
        slider.addAction(UIAction { [weak self] _ in self?.isScrubbing = true }, for: .touchDown)
        slider.addAction(UIAction { [weak self] _ in self?.scrubbed(finished: false) }, for: .valueChanged)
        slider.addAction(UIAction { [weak self] _ in self?.scrubbed(finished: true) }, for: [.touchUpInside, .touchUpOutside, .touchCancel])

        for label in [elapsedLabel, remainingLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
            label.textColor = .secondaryLabel
        }
        remainingLabel.textAlignment = .right
        let times = UIStackView(arrangedSubviews: [elapsedLabel, UIView(), remainingLabel])
        times.axis = .horizontal

        configureIcon(backButton, symbol: "gobackward.15", label: "15秒戻る") { [weak self] in self?.onSkip?(-15) }
        configureIcon(forwardButton, symbol: "goforward.15", label: "15秒進む") { [weak self] in self?.onSkip?(15) }
        configureIcon(shareButton, symbol: "square.and.arrow.up", label: "書き出す") { [weak self] in
            guard let self else { return }
            self.onShare?(self.shareButton)
        }
        configureIcon(deleteButton, symbol: "trash", label: "削除") { [weak self] in self?.onDelete?() }
        deleteButton.configuration?.baseForegroundColor = .systemRed

        var pageConfig = UIButton.Configuration.plain()
        pageConfig.image = UIImage(systemName: "doc.text")
        pageConfig.imagePadding = 4
        pageConfig.buttonSize = .small
        pageButton.configuration = pageConfig
        pageButton.accessibilityHint = "録音したページを開きます"
        pageButton.addAction(UIAction { [weak self] _ in self?.onOpenPage?() }, for: .primaryActionTriggered)

        let controls = UIStackView(arrangedSubviews: [pageButton, UIView(), backButton, forwardButton, UIView(), shareButton, deleteButton])
        controls.axis = .horizontal
        controls.alignment = .center
        controls.spacing = 8

        expanded.axis = .vertical
        expanded.spacing = 4
        expanded.addArrangedSubview(slider)
        expanded.addArrangedSubview(times)
        expanded.addArrangedSubview(controls)
        expanded.isHidden = true

        let stack = UIStackView(arrangedSubviews: [top, expanded])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
        ])
    }

    private func configureIcon(_ button: UIButton, symbol: String, label: String, action: @escaping @MainActor @Sendable () -> Void) {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .title3)
        button.configuration = config
        button.accessibilityLabel = label
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
    }

    private func scrubbed(finished: Bool) {
        let time = Double(slider.value) * duration
        elapsedLabel.text = NoteRecording.format(time)
        remainingLabel.text = PlaybackMath.remainingLabel(current: time, duration: duration)
        onSeek?(time)
        if finished { isScrubbing = false }
    }
}
