import UIKit

/// 録音の一覧の下の操作の帯（ボイスメモと同じく、真ん中に大きな赤いボタン）。
/// 録音中は経過時間・音の大きさの波形・一時停止のボタンを出す。
@MainActor
final class RecordingControlPanel: UIView {
    var onRecord: (() -> Void)?
    var onStop: (() -> Void)?
    var onPauseResume: (() -> Void)?

    private let docID: String
    private let recordButton = RecordButton()
    private let pauseButton = UIButton(type: .system)
    private let balanceView = UIView()
    private let timeLabel = UILabel()
    private let statusLabel = UILabel()
    private let levelView = RecordingLevelView()
    private let separator = UIView()

    init(docID: String) {
        self.docID = docID
        super.init(frame: .zero)
        backgroundColor = .systemGroupedBackground

        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 28, weight: .regular)
        timeLabel.textAlignment = .center
        timeLabel.textColor = .label
        timeLabel.accessibilityTraits = .updatesFrequently

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 2

        levelView.translatesAutoresizingMaskIntoConstraints = false
        levelView.heightAnchor.constraint(equalToConstant: 32).isActive = true

        var pauseConfig = UIButton.Configuration.gray()
        pauseConfig.cornerStyle = .capsule
        pauseConfig.image = UIImage(systemName: "pause.fill")
        pauseConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        pauseButton.configuration = pauseConfig
        pauseButton.translatesAutoresizingMaskIntoConstraints = false
        pauseButton.addAction(UIAction { [weak self] _ in self?.onPauseResume?() }, for: .primaryActionTriggered)

        recordButton.translatesAutoresizingMaskIntoConstraints = false
        recordButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if NoteRecorder.shared.isRecording {
                self.onStop?()
            } else {
                self.onRecord?()
            }
        }, for: .primaryActionTriggered)

        balanceView.translatesAutoresizingMaskIntoConstraints = false

        let buttons = UIStackView(arrangedSubviews: [pauseButton, recordButton, balanceView])
        buttons.axis = .horizontal
        buttons.alignment = .center
        buttons.spacing = 28

        let stack = UIStackView(arrangedSubviews: [levelView, timeLabel, statusLabel, buttons])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.setCustomSpacing(12, after: statusLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 0.5),

            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -12),
            levelView.widthAnchor.constraint(equalTo: stack.widthAnchor),

            pauseButton.widthAnchor.constraint(equalToConstant: 44),
            pauseButton.heightAnchor.constraint(equalToConstant: 44),
            balanceView.widthAnchor.constraint(equalToConstant: 44),
            balanceView.heightAnchor.constraint(equalToConstant: 44),
        ])
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 録音の状態に合わせて見た目を変える（状態が変わった時・0.1秒ごと）。
    func update() {
        let recorder = NoteRecorder.shared
        let recording = recorder.isRecording
        let here = recorder.recordingDocID == docID
        recordButton.setRecording(recording, animated: window != nil)
        recordButton.accessibilityLabel = recording ? "録音を止める" : "録音を開始"

        pauseButton.isHidden = !recording
        balanceView.isHidden = !recording
        levelView.isHidden = !recording || recorder.isPaused
        timeLabel.isHidden = !recording
        if recording {
            timeLabel.text = NoteRecording.format(recorder.elapsed)
            var config = pauseButton.configuration
            config?.image = UIImage(systemName: recorder.isPaused ? "record.circle" : "pause.fill")
            config?.baseForegroundColor = recorder.isPaused ? .systemRed : .label
            pauseButton.configuration = config
            pauseButton.accessibilityLabel = recorder.isPaused ? "録音を続ける" : "一時停止"
            if recorder.isInterrupted {
                statusLabel.text = "電話などで止まっています。続けるにはボタンを押してください"
            } else if recorder.isPaused {
                statusLabel.text = "一時停止中"
            } else if here {
                statusLabel.text = "録音中・別のノートを開いても続きます"
            } else {
                statusLabel.text = "別のノートで録音中"
            }
            levelView.push(recorder.isPaused ? 0 : recorder.level)
        } else {
            statusLabel.text = "授業を録音しながらノートを取れます"
            levelView.reset()
        }
    }
}

// MARK: - 大きな録音ボタン

/// ボイスメモと同じ形: 白い輪の中に赤い丸。録音中は赤い角丸の四角になる。
@MainActor
final class RecordButton: UIControl {
    private let ring = UIView()
    private let core = UIView()
    private var coreWidth: NSLayoutConstraint!
    private(set) var isRecordingStyle = false

    private static let outer: CGFloat = 64
    private static let circle: CGFloat = 52
    private static let square: CGFloat = 26

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button

        ring.isUserInteractionEnabled = false
        ring.layer.borderWidth = 4
        ring.layer.borderColor = UIColor.systemGray3.cgColor
        ring.layer.cornerRadius = Self.outer / 2
        ring.translatesAutoresizingMaskIntoConstraints = false
        addSubview(ring)

        core.isUserInteractionEnabled = false
        core.backgroundColor = .systemRed
        core.layer.cornerRadius = Self.circle / 2
        core.layer.cornerCurve = .continuous
        core.translatesAutoresizingMaskIntoConstraints = false
        addSubview(core)

        coreWidth = core.widthAnchor.constraint(equalToConstant: Self.circle)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.outer),
            heightAnchor.constraint(equalToConstant: Self.outer),
            ring.topAnchor.constraint(equalTo: topAnchor),
            ring.bottomAnchor.constraint(equalTo: bottomAnchor),
            ring.leadingAnchor.constraint(equalTo: leadingAnchor),
            ring.trailingAnchor.constraint(equalTo: trailingAnchor),
            core.centerXAnchor.constraint(equalTo: centerXAnchor),
            core.centerYAnchor.constraint(equalTo: centerYAnchor),
            coreWidth,
            core.heightAnchor.constraint(equalTo: core.widthAnchor),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (button: RecordButton, _: UITraitCollection) in
            button.updateRingColor()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateRingColor() {
        ring.layer.borderColor = UIColor.systemGray3.resolvedColor(with: traitCollection).cgColor
    }

    override var isHighlighted: Bool {
        didSet { core.alpha = isHighlighted ? 0.6 : 1 }
    }

    func setRecording(_ recording: Bool, animated: Bool) {
        guard recording != isRecordingStyle else { return }
        isRecordingStyle = recording
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                self.applyStyle(recording)
            }
        } else {
            applyStyle(recording)
        }
    }

    private func applyStyle(_ recording: Bool) {
        coreWidth.constant = recording ? Self.square : Self.circle
        core.layer.cornerRadius = recording ? 6 : Self.circle / 2
        layoutIfNeeded()
    }
}

// MARK: - 音の大きさの波形

/// 直近の音の大きさを、右から流れる縦棒で描く。
@MainActor
final class RecordingLevelView: UIView {
    private var levels: [Float] = []
    private let barWidth: CGFloat = 3
    private let gap: CGFloat = 2

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func push(_ level: Float) {
        levels.append(max(0, min(1, level)))
        let capacity = max(1, Int(bounds.width / (barWidth + gap)) + 1)
        if levels.count > capacity { levels.removeFirst(levels.count - capacity) }
        setNeedsDisplay()
    }

    func reset() {
        levels.removeAll()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.setFillColor(UIColor.systemRed.cgColor)
        let midY = bounds.midY
        var x = bounds.maxX - barWidth
        for level in levels.reversed() {
            guard x >= bounds.minX else { break }
            let height = max(2, CGFloat(level) * bounds.height)
            let bar = CGRect(x: x, y: midY - height / 2, width: barWidth, height: height)
            context.addPath(UIBezierPath(roundedRect: bar, cornerRadius: barWidth / 2).cgPath)
            x -= barWidth + gap
        }
        context.fillPath()
    }
}
