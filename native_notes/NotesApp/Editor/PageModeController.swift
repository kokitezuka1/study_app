import UIKit

// ページの見せ方（今のアプリの「ページめくりの方法」「プレゼンテーション」「複製して読む」「解き直しモード」）。
// - めくり方（縦スクロール・横めくり・見開き）と、とじ方（左とじ・右とじ）。ノートごとと、この端末の既定。
//   並べ方の計算は PageLayoutMode.swift。編集画面の relayoutPages がここの layout を呼んでページの枠に当てる。
//   横めくり・見開きは、スクロールビューを横に並べた枠ごとに止める（指でめくる。Apple Pencil は描くので取られない）。
// - プレゼンテーション: バーを隠し、1ページずつ（見開きは見開きのまま）にして、Apple Pencil はレーザーペンになる。下に前後のボタン。
// - 解き直し: 自分の書き込み（線・画像・テキスト・暗記マーカー）を隠して、プリント・PDF だけを見せる。
// - 複製して読む: 同じノート（同じページから）かほかのノートを、この画面の右半分に並べる（iPad の広い画面）・
//   新しいウインドウで開く（iPad の複数ウインドウ）・全画面でもう1つ開く（iPhone）。右半分は Editor/ReadAlongPane.swift。
// 編集画面（NoteEditorViewController.swift）からは、この controller の入口だけを呼ぶ。

@MainActor
final class PageModeController: NSObject {
    private weak var editor: NoteEditorViewController?
    /// プレゼンテーション中か。
    private(set) var isPresenting = false
    /// 解き直し（自分の書き込みを隠す）中か。ノートを開いている間だけ（保存しない。今のアプリと同じ）。
    private(set) var hidesOwnWriting = false
    /// 最後に並べた横の並べ方（縦スクロールの時は nil）。
    private(set) var pagedLayout: PageLayoutResult?
    /// プレゼンテーションの前にレーザーペンを使っていたか（終えた時に戻すため）。
    private var laserWasOn = false
    private var lastSignature: Signature?
    private var observing = false
    private lazy var presentationBar = PageModeFloatingBar()
    /// 右半分に並べているもう1つの編集画面（Editor/ReadAlongPane.swift）。
    private weak var readAlongPane: ReadAlongPaneController?
    private lazy var redoBanner = PageModeFloatingBar()

    /// この値が変わったら、見ていたページの枠に合わせ直す（画面の回転・めくり方・とじ方・ページの数）。
    private struct Signature: Equatable {
        var mode: PageTurnMode
        var rightToLeft: Bool
        var viewport: CGSize
        var pageCount: Int
        var addSlot: Bool
    }

    init(editor: NoteEditorViewController) {
        self.editor = editor
        super.init()
    }

    // MARK: めくり方

    /// このノートで使うめくり方（ノートで決めていなければこの端末の既定）。
    var mode: PageTurnMode {
        guard let editor else { return PageTurnSettings.fallback }
        return PageTurnSettings.mode(for: editor.document.extra)
    }

    /// このノートで決めためくり方（既定に従っていれば nil）。
    var noteMode: PageTurnMode? {
        editor.flatMap { PageTurnSettings.noteMode($0.document.extra) }
    }

    var rightToLeft: Bool {
        editor.map { PageTurnSettings.isRightToLeft($0.document.extra) } ?? false
    }

    /// 画面の形に合わせた、実際の並べ方。
    func effectiveMode(for viewport: CGSize) -> PageTurnMode {
        startObserving()
        return mode.effective(viewport: viewport, presenting: isPresenting)
    }

    /// 縮小できる下限。横めくり・見開きは、ページが画面に収まる大きさより小さくしない。
    var minimumZoom: CGFloat {
        guard let editor else { return NoteEditorViewController.minZoom }
        return effectiveMode(for: editor.scrollView.bounds.size).isPaged ? 1 : NoteEditorViewController.minZoom
    }

    /// 並べ直す前に、見ていたページに合わせ直す必要があるか（横の並べ方で、画面・並べ方・ページの数が変わった時）。
    func needsAnchor(mode: PageTurnMode, viewport: CGSize, pageCount: Int) -> Bool {
        guard mode.isPaged else { return false }
        return signature(mode: mode, viewport: viewport, pageCount: pageCount) != lastSignature
    }

    private func signature(mode: PageTurnMode, viewport: CGSize, pageCount: Int) -> Signature {
        Signature(mode: mode, rightToLeft: rightToLeft, viewport: viewport, pageCount: pageCount, addSlot: !isPresenting)
    }

    /// ページの枠を計算し、スクロールの性質（止まり方・余白の扱い）を並べ方に合わせる。
    func layout(mode: PageTurnMode, viewport: CGSize, safeArea: UIEdgeInsets, zoom: CGFloat,
                pageSizes: [CGSize], buttonSize: CGSize) -> PageLayoutResult {
        let scrollView = editor?.scrollView
        if mode.isPaged {
            let result = PageLayoutMath.paged(
                mode: mode, rightToLeft: rightToLeft, viewport: viewport,
                safeTop: safeArea.top, safeBottom: safeArea.bottom, zoom: zoom,
                pageSizes: pageSizes, buttonSize: buttonSize, addSlot: !isPresenting,
                sideInset: NoteEditorViewController.sideInset, pageGap: NoteEditorViewController.pageGap
            )
            if let scrollView { configure(scrollView, paged: true) }
            pagedLayout = result
            lastSignature = signature(mode: mode, viewport: viewport, pageCount: pageSizes.count)
            return result
        }
        let wasPaged = pagedLayout != nil
        pagedLayout = nil
        lastSignature = nil
        if wasPaged, let scrollView {
            // 横の並べ方から縦に戻った: 横の位置を左の端に戻す（縦の位置は、呼んだ側がページへ移して合わせる）。
            configure(scrollView, paged: false)
            scrollView.contentOffset = CGPoint(x: 0, y: scrollView.contentOffset.y)
        }
        return PageLayoutMath.vertical(
            viewportWidth: viewport.width, zoom: zoom, pageSizes: pageSizes, buttonSize: buttonSize,
            sideInset: NoteEditorViewController.sideInset, pageGap: NoteEditorViewController.pageGap
        )
    }

    /// 横めくり・見開きは、バーの下も自分で避ける（枠の高さを画面と同じにして、上下に動かないようにする）。
    private func configure(_ scrollView: UIScrollView, paged: Bool) {
        let behavior: UIScrollView.ContentInsetAdjustmentBehavior = paged ? .never : .automatic
        if scrollView.contentInsetAdjustmentBehavior != behavior {
            scrollView.contentInsetAdjustmentBehavior = behavior
        }
        scrollView.decelerationRate = paged ? .fast : .normal
        scrollView.alwaysBounceVertical = !paged
        scrollView.alwaysBounceHorizontal = paged
        scrollView.isDirectionalLockEnabled = paged
        scrollView.showsHorizontalScrollIndicator = !paged
    }

    /// 指を離した時、枠ぴったりに止める（拡大していない時だけ）。
    func snapTarget(velocity: CGPoint, target: UnsafeMutablePointer<CGPoint>) {
        guard let editor, let layout = pagedLayout, layout.snapsToSlots, editor.scrollView.zoomScale == 1 else { return }
        let scrollView = editor.scrollView
        let slot = layout.snappedSlot(offsetX: scrollView.contentOffset.x, velocityX: velocity.x)
        target.pointee = layout.offset(forSlot: slot, current: target.pointee, viewportWidth: scrollView.bounds.width)
    }

    /// 横の並べ方で、そのページの枠を見せる（縦スクロールなら false。呼んだ側が縦に移す）。
    func scroll(toPage index: Int, animated: Bool) -> Bool {
        guard let editor, let layout = pagedLayout, editor.scrollView.zoomScale == 1 else { return false }
        let scrollView = editor.scrollView
        let offset = layout.offset(forSlot: layout.slot(forPage: index), current: scrollView.contentOffset,
                                   viewportWidth: scrollView.bounds.width)
        scrollView.setContentOffset(offset, animated: animated)
        return true
    }

    /// 枠を左右に動かす（画面の向き。右とじでは左が次のページ）。縦スクロールではページを1つ前後する。
    func turn(bySlots delta: Int) {
        guard let editor else { return }
        if let layout = pagedLayout, editor.scrollView.zoomScale == 1 {
            let scrollView = editor.scrollView
            let slot = layout.clampedSlot(layout.nearestSlot(offsetX: scrollView.contentOffset.x) + delta)
            scrollView.setContentOffset(
                layout.offset(forSlot: slot, current: scrollView.contentOffset, viewportWidth: scrollView.bounds.width),
                animated: true
            )
        } else {
            let index = min(max(editor.currentPageIndex + delta, 0), max(editor.pageViews.count - 1, 0))
            editor.scrollToPage(at: index, animated: true)
        }
    }

    /// 拡大が止まった時（scrollViewDidEndZooming から）。画面に収まる大きさに戻ったら、近い枠にぴったり止める。
    func zoomDidEnd() {
        guard let editor, let layout = pagedLayout, layout.snapsToSlots, editor.scrollView.zoomScale == 1 else { return }
        let scrollView = editor.scrollView
        let slot = layout.nearestSlot(offsetX: scrollView.contentOffset.x)
        scrollView.setContentOffset(
            layout.offset(forSlot: slot, current: scrollView.contentOffset, viewportWidth: scrollView.bounds.width),
            animated: true
        )
    }

    private func setNoteMode(_ newMode: PageTurnMode?) {
        guard let editor, newMode != noteMode else { return }
        let index = editor.currentPageIndex
        editor.changePages(actionName: "ページのめくり方") { document in
            PageTurnSettings.setNoteMode(newMode, in: &document.extra)
        }
        relayout(keeping: index)
    }

    private func setRightToLeft(_ on: Bool) {
        guard let editor, on != rightToLeft else { return }
        let index = editor.currentPageIndex
        editor.changePages(actionName: on ? "右とじ" : "左とじ") { document in
            PageTurnSettings.setRightToLeft(on, in: &document.extra)
        }
        relayout(keeping: index)
    }

    /// 並べ方を変えた後、同じページを見せる。
    private func relayout(keeping index: Int) {
        guard let editor, editor.isViewLoaded else { return }
        editor.view.setNeedsLayout()
        editor.view.layoutIfNeeded()
        editor.scrollToPage(at: index, animated: false)
    }

    private func startObserving() {
        guard !observing else { return }
        observing = true
        NotificationCenter.default.addObserver(self, selector: #selector(defaultModeChanged),
                                               name: PageTurnSettings.didChange, object: nil)
    }

    /// 既定のめくり方が変わった（このノートが既定に従っていれば並べ直す）。
    @objc private func defaultModeChanged() {
        guard let editor, editor.isViewLoaded, noteMode == nil else { return }
        relayout(keeping: editor.currentPageIndex)
    }

    // MARK: 解き直し

    func toggleHidesOwnWriting() {
        guard let editor else { return }
        editor.endTextEditing()
        hidesOwnWriting.toggle()
        // 隠している間は書かない（図形・あとで質問・囲んで選ぶはやめる。レーザーペンは使える）。
        if hidesOwnWriting, let tool = editor.editorTools.overlayTool, tool != .laser {
            editor.editorTools.select(tool, toggle: true)
        }
        pagesDidUpdate()
        updateRedoBanner()
    }

    /// 見えているページが変わった時（updateVisiblePages から）。解き直しの隠し方と、プレゼンテーションのページ番号を合わせる。
    func pagesDidUpdate() {
        guard let editor else { return }
        for page in editor.pageViews where page.hidesOwnWriting != hidesOwnWriting {
            page.hidesOwnWriting = hidesOwnWriting
        }
        if isPresenting {
            presentationBar.setText(PageNumberText.of(editor.currentPageIndex, total: editor.pageViews.count))
        }
    }

    private func updateRedoBanner() {
        guard let editor else { return }
        if hidesOwnWriting {
            redoBanner.configure(
                text: "解き直し中: 自分の書き込みを隠しています",
                symbol: "eye.slash",
                buttons: [PageModeFloatingBar.Button(title: "終了", symbol: nil, label: "解き直しを終える") { [weak self] in self?.toggleHidesOwnWriting() }]
            )
            redoBanner.show(in: editor.view, edge: .top)
        } else {
            redoBanner.hide()
        }
    }

    // MARK: プレゼンテーション

    func togglePresentation() {
        if isPresenting {
            endPresentation()
        } else {
            startPresentation()
        }
    }

    private func startPresentation() {
        guard let editor, !isPresenting else { return }
        let index = editor.currentPageIndex
        editor.endTextEditing()
        // 右半分に並べていたら閉じる（プレゼンテーションは1つのノートを画面いっぱいに）。
        readAlongPane?.close()
        isPresenting = true
        laserWasOn = editor.editorTools.overlayTool == .laser
        if !laserWasOn { editor.editorTools.select(.laser) }
        editor.navigationController?.setNavigationBarHidden(true, animated: false)
        editor.navigationController?.setToolbarHidden(true, animated: false)
        editor.setNeedsStatusBarAppearanceUpdate()
        relayout(keeping: index)
        updatePresentationBar()
        presentationBar.show(in: editor.view, edge: .bottom)
        updateRedoBanner()
    }

    func endPresentation() {
        guard let editor, isPresenting else { return }
        let index = editor.currentPageIndex
        isPresenting = false
        presentationBar.hide()
        if !laserWasOn, editor.editorTools.overlayTool == .laser {
            editor.editorTools.select(.laser, toggle: true)
        }
        editor.navigationController?.setNavigationBarHidden(false, animated: false)
        // 狭い画面（iPhone など）では、書く道具は下のツールバー。
        editor.navigationController?.setToolbarHidden(editor.traitCollection.horizontalSizeClass != .compact, animated: false)
        editor.setNeedsStatusBarAppearanceUpdate()
        relayout(keeping: index)
        updateRedoBanner()
    }

    /// 編集画面を閉じる時（バーを隠したまま本棚へ戻らないように）。
    func editorWillDisappear() {
        guard isPresenting, let editor else { return }
        isPresenting = false
        presentationBar.hide()
        editor.navigationController?.setNavigationBarHidden(false, animated: false)
    }

    private func updatePresentationBar() {
        guard let editor else { return }
        let count = editor.pageViews.count
        let index = editor.currentPageIndex
        let rtl = pagedLayout != nil && rightToLeft
        presentationBar.configure(
            text: PageNumberText.of(index, total: count),
            symbol: nil,
            buttons: [
                PageModeFloatingBar.Button(title: nil, symbol: "chevron.left", label: rtl ? "次のページ" : "前のページ") { [weak self] in
                    self?.turn(bySlots: -1)
                },
                PageModeFloatingBar.Button(title: nil, symbol: "chevron.right", label: rtl ? "前のページ" : "次のページ") { [weak self] in
                    self?.turn(bySlots: 1)
                },
                PageModeFloatingBar.Button(title: "終了", symbol: nil, label: "プレゼンテーションを終える") { [weak self] in
                    self?.endPresentation()
                },
            ]
        )
    }

    // MARK: キーボード（左右の矢印でめくる。プレゼンテーション中は esc で終える）

    var keyCommands: [UIKeyCommand] {
        guard let editor, editor.presentedViewController == nil,
              isPresenting || pagedLayout != nil,
              !editor.pageViews.contains(where: { $0.textLayer.isEditing }) else { return [] }
        var commands = [
            UIKeyCommand(title: "左のページへ", action: #selector(NoteEditorViewController.pageModeLeftKeyPressed),
                         input: UIKeyCommand.inputLeftArrow, modifierFlags: []),
            UIKeyCommand(title: "右のページへ", action: #selector(NoteEditorViewController.pageModeRightKeyPressed),
                         input: UIKeyCommand.inputRightArrow, modifierFlags: []),
        ]
        if isPresenting {
            commands.append(UIKeyCommand(title: "プレゼンテーションを終える",
                                         action: #selector(NoteEditorViewController.pageModeEscapeKeyPressed),
                                         input: UIKeyCommand.inputEscape, modifierFlags: []))
        }
        return commands
    }

    // MARK: メニュー（「ページ」の長押し・「⋯ › ページの表示」）

    func menuElements() -> [UIMenuElement] {
        let current = mode
        let note = noteMode
        let defaultMode = PageTurnSettings.defaultMode()
        var noteActions: [UIMenuElement] = PageTurnMode.menuOrder.map { option in
            UIAction(title: option.title, subtitle: option == .twoPage ? "横向きの画面で2ページずつ" : nil,
                     image: UIImage(systemName: option.symbolName),
                     state: note == option ? .on : .off) { [weak self] _ in self?.setNoteMode(option) }
        }
        noteActions.append(UIAction(title: "既定に合わせる", subtitle: "いまの既定: \(defaultMode.title)",
                                    state: note == nil ? .on : .off) { [weak self] _ in self?.setNoteMode(nil) })
        let defaultActions: [UIMenuElement] = PageTurnMode.menuOrder.map { option in
            UIAction(title: option.title, state: defaultMode == option ? .on : .off) { _ in
                PageTurnSettings.setDefaultMode(option)
            }
        }
        let rtl = rightToLeft
        let binding: [UIMenuElement] = [
            UIAction(title: "左とじ", state: rtl ? .off : .on) { [weak self] _ in self?.setRightToLeft(false) },
            UIAction(title: "右とじ", subtitle: "縦書きの本のように、右から左へめくる",
                     state: rtl ? .on : .off) { [weak self] _ in self?.setRightToLeft(true) },
        ]
        let turnMenu = UIMenu(title: "ページのめくり方", image: UIImage(systemName: current.symbolName), children: [
            UIMenu(title: "このノート", options: .displayInline, children: noteActions),
            UIMenu(title: "とじ方（このノート・横めくりと見開き）", options: .displayInline, children: binding),
            UIMenu(title: "既定（めくり方を決めていないノート）", options: .displayInline, children: defaultActions),
        ])
        var view: [UIMenuElement] = [
            turnMenu,
            UIAction(title: "プレゼンテーション", subtitle: "バーを隠して1ページずつ。Pencil はレーザーペン",
                     image: UIImage(systemName: "play.rectangle"), state: isPresenting ? .on : .off) { [weak self] _ in
                self?.togglePresentation()
            },
            UIAction(title: "解き直し（自分の書き込みを隠す）", image: UIImage(systemName: "eye.slash"),
                     state: hidesOwnWriting ? .on : .off) { [weak self] _ in
                self?.toggleHidesOwnWriting()
            },
        ]
        if let readAlong = readAlongMenu() { view.append(readAlong) }
        return [UIMenu(options: .displayInline, children: view)]
    }

    // MARK: 複製して読む（右半分・新しいウインドウ・全画面）

    /// 右半分に並べているか。
    var isReadingAlong: Bool { readAlongPane != nil }

    /// 右半分のもう1つの編集画面の書きかけを確定する（ウインドウが裏へ回る時）。
    func commitReadAlongEdits() {
        readAlongPane?.editor.commitPendingEdits()
    }

    private func readAlongMenu() -> UIMenu? {
        guard let editor else { return nil }
        let options = ReadAlongPlan.options(
            isRegularWidth: editor.traitCollection.horizontalSizeClass != .compact,
            canOpenWindows: NotesWindowRouter.shared.canOpenNewWindows,
            paneOpen: readAlongPane != nil,
            isPresenting: isPresenting
        )
        guard !options.isEmpty else { return nil }
        return UIMenu(title: "複製して読む", image: UIImage(systemName: "rectangle.split.2x1"),
                      children: options.map { readAlongAction($0) })
    }

    private func readAlongAction(_ option: ReadAlongOption) -> UIAction {
        switch option {
        case .paneThisNote:
            return UIAction(title: "このノートを右に並べる", subtitle: "同じページから",
                            image: UIImage(systemName: "rectangle.split.2x1")) { [weak self] _ in
                self?.openThisNote(fullScreen: false)
            }
        case .panePickNote:
            return UIAction(title: "ほかのノートを右に並べる…", image: UIImage(systemName: "rectangle.righthalf.inset.filled")) { [weak self] _ in
                self?.pickNote { [weak self] id in self?.openNote(id: id, fullScreen: false) }
            }
        case .closePane:
            return UIAction(title: "並べて読むのを閉じる", image: UIImage(systemName: "xmark.rectangle")) { [weak self] _ in
                self?.readAlongPane?.close()
            }
        case .windowThisNote:
            return UIAction(title: "このノートを新しいウインドウで開く", image: UIImage(systemName: "macwindow.badge.plus")) { [weak self] _ in
                self?.openThisNoteInNewWindow()
            }
        case .windowPickNote:
            return UIAction(title: "ほかのノートを新しいウインドウで開く…", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                self?.pickNote { id in NotesWindowRouter.shared.openInNewWindow(noteID: id) }
            }
        case .sheetThisNote:
            return UIAction(title: "このノートをもう1つ開く", subtitle: "同じページから",
                            image: UIImage(systemName: "rectangle.on.rectangle")) { [weak self] _ in
                self?.openThisNote(fullScreen: true)
            }
        case .sheetPickNote:
            return UIAction(title: "ほかのノートを開いて読む…", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                self?.pickNote { [weak self] id in self?.openNote(id: id, fullScreen: true) }
            }
        }
    }

    /// このノートを、同じページから並べる（右半分か全画面）。
    private func openThisNote(fullScreen: Bool) {
        guard let editor else { return }
        // 書きかけの文字を確定してから（2つの画面の変更は1つにまとまる。Windows/OpenNoteRegistry.swift）。
        editor.commitPendingEdits()
        show(document: editor.document, fullScreen: fullScreen)
    }

    /// ほかのノートを並べる（ロックしてあれば解除してから）。
    private func openNote(id: String, fullScreen: Bool) {
        guard let editor else { return }
        NoteLockFlow.openIfAllowed(noteID: id, presenter: editor) { [weak self] in
            guard let self, let editor = self.editor else { return }
            // ほかのウインドウで書きかけの分も読めるよう、予定の保存を先に書く。
            editor.store.flush(id: id)
            guard let document = try? editor.store.load(id: id) else { return }
            self.show(document: document, fullScreen: fullScreen)
        }
    }

    private func show(document: StudyDocument, fullScreen: Bool) {
        guard let editor else { return }
        let start = ReadAlongPlan.startPage(hostNoteID: editor.document.id, openedNoteID: document.id,
                                            hostPageIndex: editor.currentPageIndex, pageCount: document.pages.count)
        if fullScreen {
            ReadAlongPaneController.presentFullScreen(from: editor, document: document, startPage: start)
            return
        }
        // 並べ直すときは、前の右半分を閉じてから。
        readAlongPane?.close()
        readAlongPane = ReadAlongPaneController.showBeside(editor, document: document, startPage: start)
    }

    private func openThisNoteInNewWindow() {
        guard let editor else { return }
        // 書きかけの文字を確定してから（2つのウインドウの変更は1つにまとまる。Windows/OpenNoteRegistry.swift）。
        editor.commitPendingEdits()
        NotesWindowRouter.shared.openInNewWindow(noteID: editor.document.id)
    }

    /// 並べるノートを選ぶ（このノートとゴミ箱は出さない）。
    private func pickNote(_ onPick: @escaping @MainActor (String) -> Void) {
        guard let editor else { return }
        editor.commitPendingEdits()
        let currentID = editor.document.id
        let documents = editor.store.listNotes().filter { !$0.isTrashed && $0.id != currentID }
        let picker = ReadAlongNotePickerViewController(documents: documents) { picked in
            onPick(picked.id)
        }
        let nav = UINavigationController(rootViewController: picker)
        nav.modalPresentationStyle = .formSheet
        editor.present(nav, animated: true)
    }
}

// MARK: - 編集画面のキーボード（keyCommands の行き先）

extension NoteEditorViewController {
    @objc func pageModeLeftKeyPressed() { pageModes.turn(bySlots: -1) }
    @objc func pageModeRightKeyPressed() { pageModes.turn(bySlots: 1) }
    @objc func pageModeEscapeKeyPressed() { pageModes.endPresentation() }
}

// MARK: - 画面に浮かぶ小さな帯（プレゼンテーションの前後のボタン・解き直しのお知らせ）

/// 画面の上か下の真ん中に浮かぶカプセル（文字とボタン）。ページの上に重ねる。
@MainActor
final class PageModeFloatingBar: UIView {
    struct Button {
        var title: String?
        var symbol: String?
        /// VoiceOver で読む名前。
        var label: String
        var action: @MainActor () -> Void
    }

    enum Edge { case top, bottom }

    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private let stack = UIStackView()
    private let label = UILabel()
    private let icon = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.15
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 2)
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.clipsToBounds = true
        blur.layer.cornerCurve = .continuous
        addSubview(blur)
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(stack)
        label.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .medium)
        label.textColor = .label
        icon.tintColor = .secondaryLabel
        icon.contentMode = .scaleAspectFit
        icon.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -6),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        blur.layer.cornerRadius = bounds.height / 2
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2).cgPath
    }

    /// 中身を入れ替える（文字・左の記号・右のボタン）。
    func configure(text: String, symbol: String?, buttons: [Button]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let symbol {
            icon.image = UIImage(systemName: symbol)
            stack.addArrangedSubview(icon)
        }
        setText(text)
        // 前後のボタンがある時は、ページ番号を真ん中に置く。
        let arrows = buttons.filter { $0.title == nil }
        let others = buttons.filter { $0.title != nil }
        if let first = arrows.first { stack.addArrangedSubview(makeButton(first)) }
        stack.addArrangedSubview(label)
        for button in arrows.dropFirst() { stack.addArrangedSubview(makeButton(button)) }
        for button in others { stack.addArrangedSubview(makeButton(button)) }
        accessibilityElements = stack.arrangedSubviews
    }

    /// 文字だけを替える（スクロールのたびに呼ぶ。ボタンは作り直さない）。
    func setText(_ text: String) {
        guard label.text != text else { return }
        label.text = text
        label.accessibilityLabel = text
    }

    private func makeButton(_ button: Button) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.title = button.title
        if let symbol = button.symbol { config.image = UIImage(systemName: symbol) }
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
        let action = button.action
        let view = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        view.accessibilityLabel = button.label
        view.setContentHuggingPriority(.required, for: .horizontal)
        return view
    }

    /// 画面に出す（すでに出ていれば前に出すだけ）。
    func show(in container: UIView, edge: Edge) {
        if superview !== container {
            removeFromSuperview()
            container.addSubview(self)
            let guide = container.safeAreaLayoutGuide
            var constraints = [
                centerXAnchor.constraint(equalTo: guide.centerXAnchor),
                widthAnchor.constraint(lessThanOrEqualTo: guide.widthAnchor, constant: -32),
            ]
            switch edge {
            case .top: constraints.append(topAnchor.constraint(equalTo: guide.topAnchor, constant: 8))
            case .bottom: constraints.append(bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16))
            }
            NSLayoutConstraint.activate(constraints)
            alpha = 0
            UIView.animate(withDuration: 0.2) { self.alpha = 1 }
        }
        container.bringSubviewToFront(self)
    }

    func hide() {
        guard superview != nil else { return }
        removeFromSuperview()
    }
}

// MARK: - 並べて読むノートを選ぶ

/// 「複製して読む › ほかのノート」で、並べるノートを選ぶ（名前・フォルダで絞り込める）。
@MainActor
final class ReadAlongNotePickerViewController: UITableViewController, UISearchResultsUpdating {
    private let documents: [StudyDocument]
    private let onPick: @MainActor (StudyDocument) -> Void
    private let searchController = UISearchController(searchResultsController: nil)
    private var shown: [StudyDocument] = []

    init(documents: [StudyDocument], onPick: @escaping @MainActor (StudyDocument) -> Void) {
        self.documents = documents
        self.onPick = onPick
        super.init(style: .insetGrouped)
        title = "並べて読むノート"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "doc")
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "ノートを検索"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        filter()
    }

    func updateSearchResults(for searchController: UISearchController) {
        filter()
    }

    private func filter() {
        let q = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespaces)
        shown = documents.filter { d in
            q.isEmpty || d.title.localizedCaseInsensitiveContains(q) || d.group.localizedCaseInsensitiveContains(q)
        }
        tableView.reloadData()
        if shown.isEmpty {
            var config = q.isEmpty ? UIContentUnavailableConfiguration.empty() : UIContentUnavailableConfiguration.search()
            config.text = q.isEmpty ? "ほかのノートがありません" : "見つかりません"
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shown.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "doc", for: indexPath)
        let d = shown[indexPath.row]
        var config = UIListContentConfiguration.subtitleCell()
        config.image = UIImage(systemName: "doc.richtext")
        config.text = d.title
        config.secondaryText = d.group.isEmpty ? "\(d.pages.count)ページ" : "\(d.group) · \(d.pages.count)ページ"
        config.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = config
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let picked = shown[indexPath.row]
        dismiss(animated: true) { [onPick] in onPick(picked) }
    }
}
