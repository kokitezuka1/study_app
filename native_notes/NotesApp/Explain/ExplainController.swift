import UIKit

/// 解説の再生（ExplainPlayer）を、開いている編集画面につなぐ。アプリに1つ。
/// ページの上の面・下の操作の帯・毎フレームの更新を受け持つ。編集画面の側は変えない（外から重ねるだけ）。
@MainActor
final class ExplainController: ExplainStage {
    static let shared = ExplainController()

    let player: ExplainPlayer
    private let speaker = ExplainSpeaker()
    private let voice: ExplainNaturalVoice
    private weak var editor: NoteEditorViewController?
    private var overlays: [String: ExplainOverlayView] = [:]
    private var panel: ExplainPanelView?
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    /// 止まっている間も、ページの絵が作り直されたら面を付け直すための、ゆっくりした見張り。
    private var watch: Timer?
    private let writer = ExplainWriter()
    private let ink = ExplainInk()
    /// 解説が最後に動いていた時刻。しばらくしてからの解説は、別にまとめて戻せるようにする。
    private var lastActive: CFTimeInterval = 0
    private static let runGap: CFTimeInterval = 60
    private var observer: NSObjectProtocol?

    private static let aloudKey = "notes.explain.aloud"
    private static let voiceKey = "notes.explain.voice"

    private init() {
        voice = ExplainNaturalVoice(fallback: speaker, output: ExplainAudioPlayer()) { text, voice in
            try await ExplainVoiceServer.load(text, voice: voice)
        }
        player = ExplainPlayer(voice: voice)
        if let saved = UserDefaults.standard.string(forKey: Self.voiceKey) { voice.voice = saved }
        player.setSpeaksAloud(UserDefaults.standard.object(forKey: Self.aloudKey) as? Bool ?? true)
        player.onStep = { [weak self] step in self?.stepBegan(step) }
        player.onFocus = { [weak self] move, step in self?.reveal(move, step) }
        player.onStateChange = { [weak self] in self?.stateChanged() }
        // 裏へ回ったら止める（見えない所で話し続けない）。
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.player.pause()
                self?.settle()
            }
        }
    }

    // MARK: ExplainStage

    func prepare(noteID: String) -> Bool {
        guard let found = Self.visibleEditor(noteID: noteID) else { return false }
        if found !== editor {
            close()
            editor = found
        }
        if player.state == .idle || player.state == .finished, CACurrentMediaTime() - lastActive > Self.runGap {
            settle()
            player.startRun()
        }
        player.reducesMotion = UIAccessibility.isReduceMotionEnabled
        showPanel(in: found)
        return true
    }

    func configure(aloud: Bool?, speed: Double?, voice name: String?) {
        if let speed {
            speaker.speed = speed
            voice.speed = speed
        }
        if let name {
            voice.voice = name
            UserDefaults.standard.set(name, forKey: Self.voiceKey)
        }
        if let aloud { setAloud(aloud) }
    }

    var voiceNote: String {
        if voice.voice == ExplainNaturalVoice.device { return "iPadの読み上げ" }
        if let trouble = voice.trouble { return "iPadの読み上げ（自然な声が使えない: \(trouble)）" }
        return voice.voice == ExplainNaturalVoice.automatic ? "自然な声" : "自然な声（\(voice.voice)）"
    }

    func close() {
        settle()
        // 先に手放す（下の stop の知らせで、もう一度ここへ来ないように）。
        editor = nil
        panel?.removeFromSuperview()
        panel = nil
        watch?.invalidate()
        watch = nil
        for overlay in overlays.values { overlay.removeFromSuperview() }
        overlays = [:]
        player.clearMarks()
        player.stop()
        ExplainAudioSession.shared.release()
        stopLink()
    }

    /// 見えているウインドウで、そのノートを開いている編集画面。
    private static func visibleEditor(noteID: String) -> NoteEditorViewController? {
        let router = NotesWindowRouter.shared
        let front = router.activeSplit()
        let visible = router.windows.filter { split in
            let state = split.viewIfLoaded?.window?.windowScene?.activationState
            return state == .foregroundActive || state == .foregroundInactive
        }
        let ordered = visible.filter { $0 === front } + visible.filter { $0 !== front }
        return ordered.compactMap(\.openEditor).first { $0.document.id == noteID }
    }

    // MARK: 毎フレーム

    private func stateChanged() {
        if player.state == .playing { startLink() } else { stopLink() }
        if player.state == .finished { ExplainAudioSession.shared.release() }
        refresh()
    }

    private func startLink() {
        guard link == nil else { return }
        let link = CADisplayLink(target: ExplainTick { [weak self] in self?.tick() }, selector: #selector(ExplainTick.fire))
        lastTick = CACurrentMediaTime()
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = now - lastTick
        lastTick = now
        player.advance(dt)
        lastActive = now
        refresh()
    }

    /// 面と帯を、今の様子に合わせる。
    private func refresh() {
        guard let editor, editor.viewIfLoaded?.window != nil else {
            // ノートを閉じた・別の画面へ行った。
            if panel != nil { close() }
            return
        }
        settle()
        var pages = Set(player.marks.map(\.pageID))
        if player.cursor != nil, let page = player.cursorPageID { pages.insert(page) }
        for (id, overlay) in overlays where !pages.contains(id) {
            overlay.removeFromSuperview()
            overlays[id] = nil
        }
        for id in pages {
            guard let page = editor.pageViews.first(where: { $0.pageID == id }) else {
                overlays.removeValue(forKey: id)?.removeFromSuperview()
                continue
            }
            let overlay = overlays[id] ?? ExplainOverlayView(frame: page.bounds)
            overlays[id] = overlay
            // ページの絵は作り直されることがあるので、いつも今の絵のいちばん上に置く。
            if overlay.superview !== page {
                overlay.frame = page.bounds
                page.addSubview(overlay)
            } else if page.subviews.last !== overlay {
                page.bringSubviewToFront(overlay)
            }
            overlay.imageSize = page.imageSize
            overlay.show(marks: player.marks.filter { $0.pageID == id }, cursor: player.cursorPageID == id ? player.cursor : nil)
        }
        panel?.update(player)
    }

    // MARK: ページ・見える所

    private func stepBegan(_ step: ExplainReadyStep) {
        guard let editor, let index = editor.pageViews.firstIndex(where: { $0.pageID == step.pageID }) else {
            // そのページが消えた・ノートを閉じた。
            player.stop()
            return
        }
        if index != editor.currentPageIndex, !isTouching(editor) { editor.scrollToPage(at: index, animated: true) }
        panel?.setCaption(step.say)
        // 声を消している時は、VoiceOver に字幕を読ませる。
        if !player.speaksAloud, !step.say.isEmpty {
            UIAccessibility.post(notification: .announcement, argument: step.say)
        }
    }

    /// 指す所が見えていなければ、見える所まで動かす（本人が触っている・書いている間は動かさない）。
    private func reveal(_ move: ExplainMove, _ step: ExplainReadyStep) {
        guard let editor, let focus = move.focus, !isTouching(editor),
              let page = editor.pageViews.first(where: { $0.pageID == step.pageID }) else { return }
        let scroll = editor.scrollView
        let target = page.convert(page.viewRect(for: focus), to: scroll)
        let shown = scroll.bounds.inset(by: scroll.adjustedContentInset).inset(by: UIEdgeInsets(top: 8, left: 0, bottom: bottomCover(in: editor), right: 0))
        guard !shown.contains(target), shown.width > 0, shown.height > 0 else { return }
        // 帯に隠れないように、下は多めに空ける。
        let wanted = CGRect(x: target.minX - 40, y: target.minY - 80, width: target.width + 80, height: target.height + 160 + bottomCover(in: editor))
        scroll.scrollRectToVisible(wanted, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func bottomCover(in editor: NoteEditorViewController) -> CGFloat {
        guard let panel else { return 0 }
        return max(0, editor.view.bounds.maxY - panel.frame.minY)
    }

    private func isTouching(_ editor: NoteEditorViewController) -> Bool {
        editor.scrollView.isTracking || editor.scrollView.isDragging || editor.scrollView.isZooming
            || editor.pageViews.contains { $0.isDrawing }
    }

    // MARK: 操作の帯

    private func showPanel(in editor: NoteEditorViewController) {
        if let panel, panel.superview === editor.view {
            editor.view.bringSubviewToFront(panel)
            return
        }
        panel?.removeFromSuperview()
        let panel = ExplainPanelView()
        panel.onBack = { [weak self] in self?.player.back() }
        panel.onPlayPause = { [weak self] in
            guard let player = self?.player else { return }
            switch player.state {
            case .playing: player.pause()
            case .paused: player.resume()
            default: player.back()
            }
        }
        panel.onSpeaker = { [weak self] in
            guard let self else { return }
            self.setAloud(!self.player.speaksAloud)
        }
        panel.onErase = { [weak self] in
            guard let self else { return }
            if self.undoWriting() {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else {
                self.panel?.setCaption("この後にほかの書き込みがあるので、まとめて戻せません。「元に戻す」か消しゴムで消してください。")
            }
            self.refresh()
        }
        panel.onClose = { [weak self] in self?.close() }
        panel.install(in: editor.view)
        self.panel = panel
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.link == nil else { return }
                self.refresh()
            }
        }
    }

    private func setAloud(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.aloudKey)
        player.setSpeaksAloud(on)
    }

    // MARK: ノートに入れる（本人のペンの線と同じ手書きとして）

    func settle() {
        guard editor != nil else { return }
        writer.settle(player, now: CACurrentMediaTime()) { [weak self] pageID, strokes in
            self?.write(strokes, pageID: pageID) ?? false
        }
    }

    /// 本人がペンを動かしている間は足さない（途中の線が消えるため。離したら入れる）。
    private func write(_ strokes: [Stroke], pageID: String) -> Bool {
        guard let editor, let page = editor.pageViews.first(where: { $0.pageID == pageID }),
              !editor.pageViews.contains(where: { $0.isDrawing }) else { return false }
        return ink.add(strokes, to: page, undo: editor.inkUndoManager, run: player.run)
    }

    /// この解説で書いた線を、まとめて元に戻す。
    func undoWriting() -> Bool {
        settle()
        guard let editor, ink.undoAll(run: player.run, undo: editor.inkUndoManager, step: { editor.aiUndoLastEdit(actionName: $0) }) else { return false }
        player.clearMarks()
        player.forgetWritten()
        return true
    }
}

/// CADisplayLink は相手を強く持つので、間に挟む。
@MainActor
private final class ExplainTick: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func fire() { action() }
}

/// 下に出す、字幕と操作のボタン。
@MainActor
final class ExplainPanelView: UIView {
    var onBack: (() -> Void)?
    var onPlayPause: (() -> Void)?
    var onSpeaker: (() -> Void)?
    var onErase: (() -> Void)?
    var onClose: (() -> Void)?

    private let glass = UIVisualEffectView(effect: LiquidGlass.effect(interactive: true))
    private let caption = UILabel()
    private var playButton = UIButton()
    private var speakerButton = UIButton()
    private var eraseButton = UIButton()
    /// いま出している様子（毎フレーム作り直さないため）。
    private var shown: (state: ExplainPlayer.State, aloud: Bool, marks: Bool)?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = "explainPanel"
        glass.translatesAutoresizingMaskIntoConstraints = false
        LiquidGlass.shape(glass, cornerRadius: 24)
        addSubview(glass)

        caption.font = .preferredFont(forTextStyle: .body)
        caption.adjustsFontForContentSizeCategory = true
        caption.textColor = .label
        caption.numberOfLines = 4
        caption.accessibilityIdentifier = "explainCaption"

        let back = makeButton("もう一度", "gobackward") { [weak self] in self?.onBack?() }
        playButton = makeButton("一時停止", "pause.fill") { [weak self] in self?.onPlayPause?() }
        speakerButton = makeButton("声を消す", "speaker.wave.2.fill") { [weak self] in self?.onSpeaker?() }
        eraseButton = makeButton("この解説の書き込みをまとめて戻す", "arrow.uturn.backward") { [weak self] in self?.onErase?() }
        let close = makeButton("解説を終わる", "xmark") { [weak self] in self?.onClose?() }
        let buttons = UIStackView(arrangedSubviews: [back, playButton, speakerButton, UIView(), eraseButton, close])
        buttons.spacing = 4
        buttons.alignment = .center

        let stack = UIStackView(arrangedSubviews: [caption, buttons])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: glass.contentView.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func install(in view: UIView) {
        view.addSubview(self)
        let width = widthAnchor.constraint(equalToConstant: 560)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            width,
        ])
    }

    private func makeButton(_ name: String, _ symbol: String, _ action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol)
        config.baseForegroundColor = .label
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = name
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        LiquidGlass.addHover(to: button, capsule: true)
        return button
    }

    func setCaption(_ text: String) {
        guard !text.isEmpty else { return }
        caption.text = text
    }

    func update(_ player: ExplainPlayer) {
        let now = (state: player.state, aloud: player.speaksAloud, marks: !player.written.isEmpty)
        if let shown, shown.state == now.state, shown.aloud == now.aloud, shown.marks == now.marks { return }
        shown = now
        let playing = now.state == .playing
        playButton.configuration?.image = UIImage(systemName: playing ? "pause.fill" : "play.fill")
        playButton.accessibilityLabel = playing ? "一時停止" : (now.state == .paused ? "続ける" : "最後の手順をもう一度")
        speakerButton.configuration?.image = UIImage(systemName: now.aloud ? "speaker.wave.2.fill" : "speaker.slash.fill")
        speakerButton.accessibilityLabel = now.aloud ? "声を消す" : "声を出す"
        eraseButton.isEnabled = now.marks
    }
}

// MARK: - 命令とつなぐ

extension SecretaryExplainEnvironment {
    /// アプリの本物。
    static let app = SecretaryExplainEnvironment(
        openPage: { SecretaryOpenPage.current() },
        isLocked: { NoteLock.shared.needsUnlock($0) },
        find: { page, words in await ExplainTextFinder.find(words, page: page) },
        glyph: { character, handwritten in ExplainGlyphs.glyph(character, handwritten: handwritten) },
        stage: { ExplainController.shared }
    )
}

/// ページの中の文字を探す（ノート内検索と同じ読み取り。端末の中だけ）。
@MainActor
enum ExplainTextFinder {
    static func find(_ words: [String], page: StudyPage) async -> [String: [ExplainPlace]] {
        guard let editor = SecretaryOpenPageEditor.editor(holding: page.id), let index = editor.aiTextIndex else { return [:] }
        if index.cached(page) == nil {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                _ = index.index([page], progress: { _, _ in }, completion: { done.resume() })
            }
        }
        let layout = index.cached(page)
        var out: [String: [ExplainPlace]] = [:]
        for word in words {
            // 印刷・手書きを読み取った文字は検索と同じ枠、テキストボックスは箱ではなく言葉の枠。
            let printed = (layout?.findAll(word) ?? []).filter { !$0.isNull && $0.width > 0 && $0.height > 0 }.map { ExplainPlace($0) }
            let places = printed + TextNoteWords.find(word, in: page)
            if !places.isEmpty { out[word] = places }
        }
        return out
    }
}

@MainActor
private enum SecretaryOpenPageEditor {
    /// そのページを開いている編集画面。
    static func editor(holding pageID: String) -> NoteEditorViewController? {
        NotesWindowRouter.shared.windows.compactMap(\.openEditor).first { editor in
            editor.document.pages.contains { $0.id == pageID }
        }
    }
}
