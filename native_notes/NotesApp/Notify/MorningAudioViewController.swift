import UIKit

/// 朝の学校連絡の音声の再生画面（過去7日分から選べる）。シートで出す。
@MainActor
final class MorningAudioViewController: UIViewController {
    private let audio = MorningAudio.shared
    private var date: String?
    private var isScrubbing = false
    private var refreshTimer: Timer?

    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let datesStack = UIStackView()
    private let datesScroll = UIScrollView()
    private let emptyLabel = UILabel()
    private let loadingStack = UIStackView()
    private let loadingLabel = UILabel()
    private let errorStack = UIStackView()
    private let errorLabel = UILabel()
    private let controlsStack = UIStackView()
    private let slider = UISlider()
    private let elapsedLabel = UILabel()
    private let remainingLabel = UILabel()
    private let playButton = LiquidGlass.button(configuration: LiquidGlass.filled())
    private let speedControl = UISegmentedControl(items: MorningAudio.speeds.map { "×\(MorningAudioViewController.speedText($0))" })

    /// シートに入れて出す。`date` を渡せばその日、無ければ再生中か最新の日。
    static func present(from presenter: UIViewController, date: String? = nil) {
        let controller = MorningAudioViewController(date: date)
        let navigation = UINavigationController(rootViewController: controller)
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        presenter.present(navigation, animated: true)
    }

    init(date: String? = nil) {
        self.date = date
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    private static func speedText(_ speed: Float) -> String {
        speed == speed.rounded() ? String(format: "%.1f", speed) : String(format: "%g", speed)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "朝の学校連絡"
        view.backgroundColor = .systemGroupedBackground
        GlassScreen.applyBackground(view)  // ホームと同じ背景（12/21「統一感」）
        // シートで出した時だけ「閉じる」を出す（本棚の右にページとして出した時は要らない）。
        if navigationController?.presentingViewController != nil || presentingViewController != nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        buildLayout()

        date = date ?? audio.playingDate ?? audio.info?.date
        NotificationCenter.default.addObserver(self, selector: #selector(audioChanged), name: MorningAudio.didChange, object: nil)
        Task {
            await audio.refresh()
            if date == nil { date = audio.info?.date }
            if let date, audio.playingDate != date { await audio.play(date) }
            update()
        }
        update()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateProgress() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        refreshTimer?.invalidate()
        refreshTimer = nil
        audio.saveNow()
    }

    @objc private func audioChanged() {
        update()
    }

    // MARK: 組み立て

    private func buildLayout() {
        titleLabel.text = "朝の学校連絡"
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        subtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.numberOfLines = 2

        datesStack.axis = .horizontal
        datesStack.spacing = 8
        datesScroll.showsHorizontalScrollIndicator = false
        datesScroll.addSubview(datesStack)
        datesStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            datesStack.leadingAnchor.constraint(equalTo: datesScroll.contentLayoutGuide.leadingAnchor),
            datesStack.trailingAnchor.constraint(equalTo: datesScroll.contentLayoutGuide.trailingAnchor),
            datesStack.topAnchor.constraint(equalTo: datesScroll.contentLayoutGuide.topAnchor),
            datesStack.bottomAnchor.constraint(equalTo: datesScroll.contentLayoutGuide.bottomAnchor),
            datesStack.heightAnchor.constraint(equalTo: datesScroll.frameLayoutGuide.heightAnchor),
            datesScroll.heightAnchor.constraint(equalToConstant: 36),
        ])

        emptyLabel.text = "まだ音声がありません"
        emptyLabel.textAlignment = .center
        emptyLabel.textColor = .secondaryLabel

        let progress = UIActivityIndicatorView(style: .medium)
        progress.startAnimating()
        loadingLabel.font = .preferredFont(forTextStyle: .footnote)
        loadingLabel.textColor = .secondaryLabel
        loadingStack.axis = .horizontal
        loadingStack.spacing = 8
        loadingStack.alignment = .center
        loadingStack.addArrangedSubview(progress)
        loadingStack.addArrangedSubview(loadingLabel)

        errorLabel.font = .preferredFont(forTextStyle: .footnote)
        errorLabel.textColor = .systemRed
        errorLabel.numberOfLines = 0
        errorLabel.textAlignment = .center
        let retry = LiquidGlass.button(configuration: LiquidGlass.borderless(), primaryAction: UIAction(title: "もう一度") { [weak self] _ in
            guard let self, let date = self.date else { return }
            self.select(date)
        })
        errorStack.axis = .vertical
        errorStack.alignment = .center
        errorStack.spacing = 4
        errorStack.addArrangedSubview(errorLabel)
        errorStack.addArrangedSubview(retry)

        slider.addAction(UIAction { [weak self] _ in
            self?.isScrubbing = true
            self?.updateTimeLabels()
        }, for: .valueChanged)
        slider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.isScrubbing = false
            self.audio.seek(to: TimeInterval(self.slider.value))
        }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        for label in [elapsedLabel, remainingLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
            label.textColor = .secondaryLabel
        }
        let times = UIStackView(arrangedSubviews: [elapsedLabel, UIView(), remainingLabel])

        let back = Self.symbolButton("gobackward.15", label: "15秒戻る") { [weak self] in self?.audio.skip(by: -15) }
        let forward = Self.symbolButton("goforward.30", label: "30秒進む") { [weak self] in self?.audio.skip(by: 30) }
        playButton.configuration?.cornerStyle = .capsule
        playButton.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold)
        playButton.accessibilityIdentifier = "morningAudioPlay"
        playButton.addAction(UIAction { [weak self] _ in self?.togglePlay() }, for: .primaryActionTriggered)
        NSLayoutConstraint.activate([
            playButton.widthAnchor.constraint(equalToConstant: 64),
            playButton.heightAnchor.constraint(equalToConstant: 64),
        ])
        let buttons = UIStackView(arrangedSubviews: [back, playButton, forward])
        buttons.spacing = 28
        buttons.alignment = .center

        speedControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let index = self.speedControl.selectedSegmentIndex
            guard MorningAudio.speeds.indices.contains(index) else { return }
            self.audio.setSpeed(MorningAudio.speeds[index])
        }, for: .valueChanged)

        controlsStack.axis = .vertical
        controlsStack.spacing = 12
        controlsStack.alignment = .fill
        let buttonsRow = UIStackView(arrangedSubviews: [UIView(), buttons, UIView()])
        buttonsRow.distribution = .equalCentering
        controlsStack.addArrangedSubview(slider)
        controlsStack.addArrangedSubview(times)
        controlsStack.addArrangedSubview(buttonsRow)
        controlsStack.addArrangedSubview(speedControl)

        let header = UIStackView(arrangedSubviews: [subtitleLabel])
        header.axis = .vertical
        let content = UIStackView(arrangedSubviews: [header, datesScroll, emptyLabel, loadingStack, errorStack, controlsStack])
        content.axis = .vertical
        content.spacing = 16
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            content.leadingAnchor.constraint(equalTo: view.readableContentGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.readableContentGuide.trailingAnchor),
            content.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
        ])
    }

    private static func symbolButton(_ name: String, label: String, action: @escaping @MainActor () -> Void) -> UIButton {
        var configuration = LiquidGlass.plain()
        configuration.image = UIImage(systemName: name)
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 24, weight: .regular)
        let button = LiquidGlass.button(configuration: configuration, primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = label
        return button
    }

    // MARK: 操作

    private func select(_ date: String) {
        self.date = date
        update()
        Task { await audio.play(date) }
    }

    private func togglePlay() {
        guard let date else { return }
        if audio.isPlaying {
            audio.pause()
        } else {
            Task { await audio.play(date) }
        }
    }

    // MARK: 表示

    private static func label(for date: String) -> String {
        let parts = date.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return date }
        let calendar = ReminderSchedule.localCalendar()
        guard let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return date }
        let week = ["日", "月", "火", "水", "木", "金", "土"]
        let weekday = calendar.component(.weekday, from: day)
        return "\(parts[1])/\(parts[2])(\(week[(weekday - 1) % 7]))"
    }

    private static func timeText(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func update() {
        let dates = audio.dates
        if let date, audio.info?.date == date, let title = audio.info?.title, !title.isEmpty {
            subtitleLabel.text = title
            subtitleLabel.isHidden = false
        } else {
            subtitleLabel.isHidden = true
        }

        datesStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in dates {
            var configuration: UIButton.Configuration = item == date ? .filled() : .gray()
            configuration.title = Self.label(for: item)
            configuration.cornerStyle = .capsule
            configuration.buttonSize = .small
            let button = LiquidGlass.button(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.select(item) })
            if item == date { button.accessibilityTraits.insert(.selected) }
            datesStack.addArrangedSubview(button)
        }
        datesScroll.isHidden = dates.isEmpty
        emptyLabel.isHidden = !dates.isEmpty

        let loading = date.map { audio.isDownloading($0) } ?? false
        let ready = date != nil && audio.playingDate == date
        loadingStack.isHidden = !loading
        if loading {
            var text = "音声を取得しています"
            if let date, audio.info?.date == date, let size = audio.info?.size, size > 0 {
                text += String(format: "（%.1fMB）", Double(size) / 1_000_000)
            }
            loadingLabel.text = text
        }
        let error = (!loading && !ready) ? audio.error : nil
        errorLabel.text = error
        errorStack.isHidden = error == nil
        controlsStack.isHidden = loading || !ready

        if let index = MorningAudio.speeds.firstIndex(of: audio.speed) {
            speedControl.selectedSegmentIndex = index
        }
        updateProgress()
    }

    private func updateProgress() {
        guard let player = audio.player, date != nil, audio.playingDate == date else { return }
        slider.maximumValue = Float(max(player.duration, 1))
        if !isScrubbing { slider.value = Float(player.currentTime) }
        playButton.configuration?.image = UIImage(systemName: player.isPlaying ? "pause.fill" : "play.fill")
        playButton.accessibilityLabel = player.isPlaying ? "一時停止" : "再生"
        updateTimeLabels()
    }

    private func updateTimeLabels() {
        let total = audio.player?.duration ?? 0
        let value = TimeInterval(slider.value)
        elapsedLabel.text = Self.timeText(value)
        remainingLabel.text = "-" + Self.timeText(total - value)
    }
}

/// 朝の提案：「今朝の学校連絡の音声ができています（約◯分）。流しますか?」
/// 「聞く」なら再生の画面を開く。どれを選んでも他の機能は止めない。
@MainActor
enum MorningAudioPrompt {
    /// サーバーの情報を読み直し、出すべきときだけ出す（ノート一覧が前に出たときなどに呼ぶ）。
    static func presentIfNeeded(from presenter: UIViewController) {
        Task {
            let audio = MorningAudio.shared
            await audio.refresh()
            guard audio.shouldPrompt(), let info = audio.info, presenter.presentedViewController == nil,
                  presenter.viewIfLoaded?.window != nil else { return }
            audio.markShown()
            // 回線が遅いので、提案を出したところで取りに行っておく。
            Task { await audio.download(info.date) }
            let alert = UIAlertController(
                title: "今朝の学校連絡",
                message: "今朝の学校連絡の音声ができています（約\(MorningAudioInfo.minutes(size: info.size))分）。流しますか?",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "今日はいい", style: .cancel) { _ in audio.choose("skip") })
            alert.addAction(UIAlertAction(title: "あとで", style: .default))
            let listen = UIAlertAction(title: "聞く", style: .default) { [weak presenter] _ in
                audio.choose("listen")
                if let presenter { MorningAudioViewController.present(from: presenter, date: info.date) }
            }
            alert.addAction(listen)
            alert.preferredAction = listen
            presenter.present(alert, animated: true)
        }
    }
}
