import UIKit

/// 暗記の1問（ノートの付箋1枚）。
struct StickerQuizTarget: Equatable, Sendable, Identifiable {
    var noteID: String
    var noteTitle: String
    var pageIndex: Int
    var page: StudyPage
    var sticker: MarkerSticker
    var record: StickerRecord

    var id: String { sticker.id }

    /// 今のアプリの _labelOf と同じ（ラベルが無ければ「付箋 n」）。
    var label: String {
        if !record.label.isEmpty { return record.label }
        let n = (page.stickers.firstIndex { $0.id == sticker.id } ?? 0) + 1
        return "付箋 \(n)"
    }

    /// ノートの中の付箋を問題にする。weakOnly なら1回でもまちがえた付箋だけ（苦手だけ）。
    static func targets(in document: StudyDocument, weakOnly: Bool) -> [StickerQuizTarget] {
        targets(in: document, scope: weakOnly ? .weak : .all)
    }

    /// ノートの中の付箋を、選び方（すべて・前回×だった・苦手）に合わせて問題にする。
    static func targets(in document: StudyDocument, scope: StickerQuizScope) -> [StickerQuizTarget] {
        var out: [StickerQuizTarget] = []
        for (i, page) in document.pages.enumerated() {
            for s in page.stickers {
                let r = StickerRecord(sticker: s)
                guard scope.includes(r) else { continue }
                out.append(StickerQuizTarget(noteID: document.id, noteTitle: document.title, pageIndex: i,
                                             page: page, sticker: s, record: r))
            }
        }
        return out
    }
}

/// 隠した絵と見せた絵（裏のキューからメインへ渡す箱）。
final class StickerCropPair: @unchecked Sendable {
    let hidden: UIImage
    let shown: UIImage

    init(hidden: UIImage, shown: UIImage) {
        self.hidden = hidden
        self.shown = shown
    }
}

/// 付箋の周りを切り抜いた絵（隠した絵と、見せた絵）を、裏の直列キューで作る。
final class StickerCropRenderer: @unchecked Sendable {
    /// 描く幅の上限（ピクセル）。
    static let maxPixelWidth: Double = 1400

    private let queue = DispatchQueue(label: "cards.sticker.crop", qos: .userInitiated)
    private let imageDirectory: URL
    private let pdfDirectory: URL
    /// ページの絵（queue の中だけで使う）。
    private var pages: [String: CGImage] = [:]

    init(imageDirectory: URL, pdfDirectory: URL) {
        self.imageDirectory = imageDirectory
        self.pdfDirectory = pdfDirectory
    }

    func render(_ target: StickerQuizTarget, completion: @escaping @MainActor @Sendable (StickerCropPair) -> Void) {
        queue.async { [self] in
            let key = "\(target.noteID)/\(target.page.id)"
            let pageImage: CGImage
            if let cached = pages[key] {
                pageImage = cached
            } else {
                guard let drawn = Self.drawPage(target.page, noteID: target.noteID, imageDirectory: imageDirectory,
                                                pdfDirectory: pdfDirectory) else { return }
                if pages.count > 8 { pages.removeAll() }
                pages[key] = drawn
                pageImage = drawn
            }
            let hidden = Self.crop(pageImage, page: target.page, sticker: target.sticker, revealed: false)
            let shown = Self.crop(pageImage, page: target.page, sticker: target.sticker, revealed: true)
            guard let hidden, let shown else { return }
            let pair = StickerCropPair(hidden: hidden, shown: shown)
            Task { @MainActor in completion(pair) }
        }
    }

    /// ページを描く（白地・背景・手書き・画像・テキスト。付箋は描かない）。
    static func drawPage(_ page: StudyPage, noteID: String, imageDirectory: URL, pdfDirectory: URL,
                         pixelWidth: Double = maxPixelWidth) -> CGImage? {
        let width = min(max(page.imageWidth, 1), pixelWidth)
        let background = pdfBackground(page, noteID: noteID, pdfDirectory: pdfDirectory, pixelWidth: width)
            ?? PageBackgroundImage.load(page, directory: imageDirectory, maxPixel: Int(width * 1.5))
        return NoteThumbnailRenderer.draw(page: page, background: background, imageDirectory: imageDirectory,
                                          pixelWidth: width)?.cgImage
    }

    /// PDF から作ったページなら、その PDF のページ（NoteThumbnailRenderer と同じ読み方）。
    static func pdfBackground(_ page: StudyPage, noteID: String, pdfDirectory: URL, pixelWidth: Double) -> CGImage? {
        guard !page.usesTemplate,
              let data = try? Data(contentsOf: DocumentStore.pageMapFile(in: pdfDirectory, noteID: noteID)),
              let map = try? JSONDecoder().decode([String: Int].self, from: data),
              let index = map[page.id],
              let importer = try? PDFPageImporter(url: DocumentStore.pdfFile(in: pdfDirectory, noteID: noteID)),
              let size = try? importer.pageSize(at: index),
              size.width > 0
        else { return nil }
        return try? importer.renderImage(pageAt: index, pixelsPerPoint: pixelWidth / size.width)
    }

    /// 付箋の周りを切り抜く範囲（ページの画像座標）。横はページの幅いっぱい、縦は付箋の上下に余白。
    static func cropRect(sticker rect: CGRect, pageSize: CGSize) -> CGRect {
        let margin = max(rect.height * 3, pageSize.height * 0.06)
        let top = max(0, rect.minY - margin)
        let bottom = min(pageSize.height, rect.maxY + margin)
        return CGRect(x: 0, y: top, width: pageSize.width, height: max(bottom - top, 1))
    }

    /// 切り抜いて、付箋を描く（隠すときは塗りつぶし、見せるときは薄い色と縁）。
    static func crop(_ pageImage: CGImage, page: StudyPage, sticker: MarkerSticker, revealed: Bool) -> UIImage? {
        guard page.imageWidth > 0 else { return nil }
        let scale = CGFloat(pageImage.width) / CGFloat(page.imageWidth)
        let area = cropRect(sticker: sticker.rect, pageSize: CGSize(width: page.imageWidth, height: page.imageHeight))
        let pixelArea = CGRect(x: area.minX * scale, y: area.minY * scale, width: area.width * scale, height: area.height * scale)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: pageImage.width, height: pageImage.height))
        guard !pixelArea.isEmpty, let cropped = pageImage.cropping(to: pixelArea) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let (r, g, b, _) = ARGB.components(sticker.color)
        let color = UIColor(red: r, green: g, blue: b, alpha: 1)
        return UIGraphicsImageRenderer(size: pixelArea.size, format: format).image { context in
            UIImage(cgImage: cropped).draw(in: CGRect(origin: .zero, size: pixelArea.size))
            let cg = context.cgContext
            cg.translateBy(x: -pixelArea.minX, y: -pixelArea.minY)
            cg.scaleBy(x: scale, y: scale)
            let path: UIBezierPath
            if let width = sticker.maskWidth, sticker.isBand {
                let line = UIBezierPath()
                let points = sticker.centerline()
                if let first = points.first {
                    line.move(to: first)
                    for p in points.dropFirst() { line.addLine(to: p) }
                    if points.count == 1 { line.addLine(to: CGPoint(x: first.x + 0.01, y: first.y)) }
                }
                line.lineWidth = CGFloat(width)
                line.lineCapStyle = .round
                line.lineJoinStyle = .round
                path = UIBezierPath(cgPath: line.cgPath.copy(strokingWithWidth: CGFloat(width), lineCap: .round,
                                                             lineJoin: .round, miterLimit: 10))
            } else {
                path = UIBezierPath(roundedRect: sticker.rect, cornerRadius: min(sticker.rect.height, sticker.rect.width) * 0.15)
            }
            if revealed {
                cg.setBlendMode(.multiply)
                color.withAlphaComponent(0.3).setFill()
                path.fill()
                cg.setBlendMode(.normal)
                color.setStroke()
                path.lineWidth = 2 / scale
                path.stroke()
            } else {
                color.setFill()
                path.fill()
            }
        }
    }
}

/// 暗記モード（今のアプリの quiz_screen.dart）。付箋を1枚ずつ、隠した絵で見せ、タップで答えを見て4段階で答える。
/// 「もう一度」だった付箋だけで再挑戦できる。答えは onAnswer で呼ぶ側が記録する（FSRS・暗記の記録）。
/// progressKey があれば途中経過を残し、次に開くと続きから（24時間）。
@MainActor
final class StickerQuizViewController: UIViewController {
    private let targets: [String: StickerQuizTarget]
    private let order: [String]
    private var session: StickerQuizSession
    private let renderer: StickerCropRenderer
    private let progressKey: String?
    private let progressStore: QuizProgressStore?
    private let onAnswer: (StickerQuizTarget, ReviewGrade) -> Void
    /// 全部に答え終わって結果の画面になったとき。
    var onFinished: (() -> Void)?
    /// 答えた付箋の新しい記録（ボタンの次の間隔を正しく出すため）。
    private var records: [String: StickerRecord] = [:]
    private var images: [String: StickerCropPair] = [:]

    private let positionLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let placeLabel = UILabel()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let revealButton = UIButton(type: .system)
    private let gradeStack = UIStackView()
    private var gradeButtons: [ReviewGrade: UIButton] = [:]
    private let contentStack = UIStackView()

    init(targets list: [StickerQuizTarget], imageDirectory: URL, pdfDirectory: URL,
         progressKey: String? = nil, progressStore: QuizProgressStore? = nil,
         onAnswer: @escaping (StickerQuizTarget, ReviewGrade) -> Void) {
        var map: [String: StickerQuizTarget] = [:]
        var ids: [String] = []
        for t in list where map[t.id] == nil {
            map[t.id] = t
            ids.append(t.id)
        }
        targets = map
        order = ids
        session = StickerQuizSession(targets: ids)
        renderer = StickerCropRenderer(imageDirectory: imageDirectory, pdfDirectory: pdfDirectory)
        self.progressKey = progressKey
        self.progressStore = progressStore
        self.onAnswer = onAnswer
        super.init(nibName: nil, bundle: nil)
        restore()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        if title == nil { title = "暗記" }
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never
        buildLayout()
        render()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        persist()
    }

    // MARK: 続きから

    private func restore() {
        guard let key = progressKey, let store = progressStore else { return }
        guard let restored = store.read(key)?.resolve(order) else { return }
        session.restore(restored)
        if session.finished, session.wrong.isEmpty { store.clear(key) }
    }

    private func persist() {
        guard let key = progressKey, let store = progressStore else { return }
        if let p = session.progress(now: Date()) {
            store.write(key, p)
        } else {
            store.clear(key)
        }
    }

    // MARK: 画面

    private func buildLayout() {
        positionLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        positionLabel.textColor = .secondaryLabel
        positionLabel.textAlignment = .center
        progressView.trackTintColor = .tertiarySystemFill

        placeLabel.font = .preferredFont(forTextStyle: .subheadline)
        placeLabel.adjustsFontForContentSizeCategory = true
        placeLabel.textColor = .secondaryLabel
        placeLabel.textAlignment = .center
        placeLabel.numberOfLines = 2

        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .white
        imageView.layer.cornerRadius = 16
        imageView.layer.cornerCurve = .continuous
        imageView.clipsToBounds = true
        imageView.isUserInteractionEnabled = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .button
        imageView.accessibilityIdentifier = "stickerQuizImage"
        imageView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(imageTapped)))
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        imageView.addSubview(spinner)

        var reveal = LiquidGlass.borderedProminent()
        reveal.title = "答えを見る"
        reveal.buttonSize = .large
        reveal.cornerStyle = .large
        revealButton.configuration = reveal
        revealButton.accessibilityIdentifier = "stickerRevealButton"
        revealButton.addAction(UIAction { [weak self] _ in self?.reveal() }, for: .primaryActionTriggered)

        gradeStack.axis = .horizontal
        gradeStack.distribution = .fillEqually
        gradeStack.spacing = 10
        for grade in [ReviewGrade.again, .hard, .good, .easy] {
            let button = LiquidGlass.button(configuration: LiquidGlass.gray())
            button.accessibilityIdentifier = "stickerGrade\(grade.rawValue)"
            button.addAction(UIAction { [weak self] _ in self?.grade(grade) }, for: .primaryActionTriggered)
            gradeButtons[grade] = button
            gradeStack.addArrangedSubview(button)
        }

        let bottom = UIView()
        for v in [revealButton, gradeStack] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            bottom.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: bottom.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: bottom.trailingAnchor),
                v.topAnchor.constraint(equalTo: bottom.topAnchor),
                v.bottomAnchor.constraint(equalTo: bottom.bottomAnchor),
            ])
        }

        let top = UIStackView(arrangedSubviews: [positionLabel, progressView])
        top.axis = .vertical
        top.spacing = 8

        for v in [top, placeLabel, imageView, bottom] as [UIView] { contentStack.addArrangedSubview(v) }
        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(contentStack)

        let guide = view.readableContentGuide
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            contentStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            bottom.heightAnchor.constraint(greaterThanOrEqualToConstant: 64),
            spinner.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: imageView.centerYAnchor),
        ])
    }

    private func render() {
        guard let id = session.current, let target = targets[id] else {
            showSummary()
            return
        }
        contentUnavailableConfiguration = nil
        contentStack.isHidden = false
        let done = session.answeredCount
        // ×の数も出す（今のアプリと同じ）。
        let wrongText = session.wrong.isEmpty ? "" : "　× \(session.wrong.count)"
        positionLabel.text = "\(min(done + 1, session.round.count)) / \(session.round.count)" + wrongText
        progressView.setProgress(session.round.isEmpty ? 0 : Float(done) / Float(session.round.count), animated: true)
        placeLabel.text = "\(target.noteTitle) · \(target.pageIndex + 1)ページ · \(target.label)"
        revealButton.isHidden = session.revealed
        gradeStack.isHidden = !session.revealed
        imageView.accessibilityLabel = session.revealed ? "\(target.label)。答えを表示中" : "\(target.label)。タップで答えを見る"
        updateGradeButtons(target)
        if let pair = images[id] {
            spinner.stopAnimating()
            UIView.transition(with: imageView, duration: 0.2, options: .transitionCrossDissolve) {
                self.imageView.image = self.session.revealed ? pair.shown : pair.hidden
            }
        } else {
            imageView.image = nil
            spinner.startAnimating()
            renderer.render(target) { [weak self] pair in
                guard let self else { return }
                self.images[id] = pair
                if self.session.current == id { self.render() }
            }
        }
        prefetchNext()
    }

    private func prefetchNext() {
        guard let next = session.nextUnanswered(from: session.index + 1).map({ session.round[$0] }),
              images[next] == nil, let target = targets[next] else { return }
        renderer.render(target) { [weak self] pair in
            self?.images[next] = pair
        }
    }

    private func updateGradeButtons(_ target: StickerQuizTarget) {
        let preview = StickerSRS.preview(records[target.id] ?? target.record, now: Date())
        for (grade, button) in gradeButtons {
            var config = grade == .good ? LiquidGlass.borderedProminent() : LiquidGlass.gray()
            config.title = grade.label
            config.subtitle = preview[grade].map(formatReviewInterval)
            config.titleAlignment = .center
            config.buttonSize = .large
            config.cornerStyle = .large
            if grade == .again { config.baseForegroundColor = .systemRed }
            button.configuration = config
            button.accessibilityHint = config.subtitle.map { "次は\($0)" }
        }
    }

    private func showSummary() {
        contentStack.isHidden = true
        let total = session.round.count
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: session.wrong.isEmpty ? "trophy" : "flag.checkered")
        config.text = session.wrong.isEmpty ? "全問クリア" : "おつかれさまでした"
        var detail = "○ \(session.correctCount) / \(total)"
        if !session.wrong.isEmpty {
            let labels = session.wrong.compactMap { targets[$0]?.label }
            detail += "\nまちがえたところ: " + labels.joined(separator: "、")
        }
        config.secondaryText = detail
        var primary = LiquidGlass.borderedProminent()
        if session.wrong.isEmpty {
            primary.title = "閉じる"
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.close() }
        } else {
            primary.title = "まちがえた付箋だけもう一度（\(session.wrong.count)枚）"
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.startRound(retry: true) }
        }
        config.button = primary
        var secondary = LiquidGlass.plain()
        secondary.title = "最初からもう一度"
        config.secondaryButton = secondary
        config.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in self?.startRound(retry: false) }
        contentUnavailableConfiguration = config
    }

    // MARK: 操作

    @objc private func imageTapped() {
        // 見せている付箋をもう一度タップすると×（今のアプリと同じ）。
        if session.revealed { grade(.again) } else { reveal() }
    }

    private func reveal() {
        guard session.current != nil, !session.revealed else { return }
        session.revealed = true
        render()
    }

    private func grade(_ grade: ReviewGrade) {
        guard session.revealed, let id = session.current, let target = targets[id] else { return }
        var r = records[id] ?? target.record
        StickerSRS.apply(&r, grade: grade, now: Date())
        records[id] = r
        onAnswer(target, grade)
        ActivityLog.shared.add(ActivityEntry(start: Date(), note: target.noteID, title: target.noteTitle, page: target.page.id,
                                             number: target.pageIndex + 1, counts: [.reveal: 1]))
        session.answer(grade)
        persist()
        if session.finished { onFinished?() }
        render()
    }

    private func startRound(retry: Bool) {
        session.startRound(retry: retry)
        persist()
        render()
    }

    private func close() {
        if let nav = navigationController, nav.viewControllers.first !== self {
            nav.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    // MARK: キーボード

    override var keyCommands: [UIKeyCommand]? {
        var list = [
            UIKeyCommand(title: "答えを見る", action: #selector(spacePressed), input: " "),
            UIKeyCommand(title: "閉じる", action: #selector(escapePressed), input: UIKeyCommand.inputEscape),
        ]
        for grade in ReviewGrade.allCases {
            list.append(UIKeyCommand(title: grade.label, action: #selector(numberPressed(_:)), input: "\(grade.rawValue)"))
        }
        list.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return list
    }

    @objc private func spacePressed() {
        if session.revealed { grade(.good) } else { reveal() }
    }

    @objc private func escapePressed() { close() }

    @objc private func numberPressed(_ command: UIKeyCommand) {
        guard let input = command.input, let n = Int(input), let grade = ReviewGrade(rawValue: n) else { return }
        if !session.revealed { reveal() } else { self.grade(grade) }
    }
}

extension StickerQuizViewController {
    /// ノートの暗記（編集画面から開く）。weakOnly なら苦手な付箋だけ。付箋が無ければ nil。
    /// 答えは onAnswer で返すので、呼ぶ側が `NoteStickerReview.record(&document, …)` して保存する。
    /// 続きの保存が無ければ、さっきまでの暗記の記録から続きを組み立てる（今のアプリと同じ）。
    static func forNote(_ document: StudyDocument, weakOnly: Bool, store: DocumentStore,
                        progressStore: QuizProgressStore = .shared,
                        onAnswer: @escaping (_ pageID: String, _ stickerID: String, _ grade: ReviewGrade) -> Void)
        -> StickerQuizViewController? {
        let scope: StickerQuizScope = weakOnly ? .weak : .all
        let targets = StickerQuizTarget.targets(in: document, scope: scope)
        guard !targets.isEmpty else { return nil }
        let key = QuizProgress.keyForNote(document.id, scope: scope)
        if progressStore.read(key) == nil,
           let recent = QuizProgress.fromReviews(NoteReviewRecord.all(in: document.extra), targets: targets.map(\.id), now: Date()) {
            progressStore.write(key, recent)
        }
        return make(targets: targets, scope: scope, noteID: document.id, store: store, progressStore: progressStore,
                    onAnswer: onAnswer)
    }

    /// 決めた付箋で暗記の画面を作る（続きの保存はノートと選び方ごとのキー）。保存の消し方・組み立ては呼ぶ側で。
    static func make(targets: [StickerQuizTarget], scope: StickerQuizScope, noteID: String, store: DocumentStore,
                     progressStore: QuizProgressStore,
                     onAnswer: @escaping (_ pageID: String, _ stickerID: String, _ grade: ReviewGrade) -> Void)
        -> StickerQuizViewController {
        let quiz = StickerQuizViewController(
            targets: targets, imageDirectory: store.images.directory, pdfDirectory: store.pdfDirectory,
            progressKey: QuizProgress.keyForNote(noteID, scope: scope), progressStore: progressStore
        ) { target, grade in
            onAnswer(target.page.id, target.sticker.id, grade)
        }
        switch scope {
        case .all: quiz.title = "暗記"
        case .lastWrong: quiz.title = "前回×だった付箋"
        case .weak: quiz.title = "苦手だけ暗記"
        }
        return quiz
    }
}
