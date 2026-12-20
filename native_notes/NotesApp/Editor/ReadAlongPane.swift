import UIKit

// 複製して読む（1つの画面の中で左右に並べる）。今のアプリの「複製して読む」と同じく、
// 同じノート（同じページから）か、ほかのノートを、編集画面の右半分にもう1つの編集画面で開く。
// - iPad の広い画面: 編集画面の右半分に置く（ページは左半分に並べ直す）。上の ✕ で閉じる。
// - 狭い画面（iPhone・Slide Over）: 新しいウインドウが使えればウインドウ、使えなければ全画面でもう1つ開く。
// 右の編集画面はふつうの編集画面（書ける）。同じノートの変更は Windows/OpenNoteRegistry.swift で1つにまとまる。
// 入口のメニューは Editor/PageModeController.swift（「ページの表示 › 複製して読む」）。

/// 「複製して読む」のメニューに出す項目。
enum ReadAlongOption: Equatable, Sendable {
    /// このノートを、この画面の右半分に（同じページから）。
    case paneThisNote
    /// ほかのノートを、この画面の右半分に。
    case panePickNote
    /// 右半分を閉じる。
    case closePane
    /// このノートを新しいウインドウで。
    case windowThisNote
    /// ほかのノートを新しいウインドウで。
    case windowPickNote
    /// このノートをもう1つ、全画面で（同じページから。iPhone）。
    case sheetThisNote
    /// ほかのノートを全画面で（iPhone）。
    case sheetPickNote
}

/// どの並べ方を出すかの決まり（UI に触らないので単体テストする）。
enum ReadAlongPlan {
    /// - isRegularWidth: 横が広い（iPad の全画面・広い Split View）。右半分に並べられる。
    /// - canOpenWindows: 新しいウインドウを開ける（iPad の複数ウインドウ）。
    /// - paneOpen: もう右半分に並べている。
    /// - isPresenting: プレゼンテーション中（右半分には並べない）。
    nonisolated static func options(isRegularWidth: Bool, canOpenWindows: Bool, paneOpen: Bool,
                                    isPresenting: Bool) -> [ReadAlongOption] {
        let windows: [ReadAlongOption] = canOpenWindows ? [.windowThisNote, .windowPickNote] : []
        if paneOpen { return [.closePane] + windows }
        if isRegularWidth, !isPresenting { return [.paneThisNote, .panePickNote] + windows }
        if canOpenWindows { return windows }
        return [.sheetThisNote, .sheetPickNote]
    }

    /// 開く画面の最初のページ。同じノートなら今見ているページ（範囲に収める）、ほかのノートなら nil（前に見ていたページ）。
    nonisolated static func startPage(hostNoteID: String, openedNoteID: String, hostPageIndex: Int, pageCount: Int) -> Int? {
        guard hostNoteID == openedNoteID, pageCount > 0 else { return nil }
        return min(max(hostPageIndex, 0), pageCount - 1)
    }
}

/// もう1つの編集画面を入れる入れ物（右半分、または全画面）。上のバーの左端に ✕。
@MainActor
final class ReadAlongPaneController: UIViewController {
    enum Mode {
        /// 編集画面の右半分。
        case pane
        /// 全画面で出す（狭い画面）。
        case fullScreen
    }

    /// 中の編集画面。
    let editor: NoteEditorViewController
    let mode: Mode
    private let navigation: UINavigationController
    private let startPage: Int?
    private var didScrollToStart = false
    private var isClosed = false
    private let separator = UIView()
    /// 閉じた時（右半分のとき、元の編集画面のページを元の幅に戻す）。
    var onClose: (@MainActor () -> Void)?

    init(store: DocumentStore, document: StudyDocument, startPage: Int?, mode: Mode) {
        editor = NoteEditorViewController(store: store, document: document)
        navigation = UINavigationController(rootViewController: editor)
        self.startPage = startPage
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
        if mode == .pane {
            // 右半分は狭いので、iPhone と同じ並べ方（書く道具は下のツールバー・右上は「⋯」だけ）にする。
            navigation.traitOverrides.horizontalSizeClass = .compact
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        addChild(navigation)
        navigation.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(navigation.view)
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = .separator
        separator.isHidden = mode != .pane
        view.addSubview(separator)
        let line = 1 / max(traitCollection.displayScale, 1)
        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            separator.topAnchor.constraint(equalTo: view.topAnchor),
            separator.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            separator.widthAnchor.constraint(equalToConstant: mode == .pane ? line : 0),
            navigation.view.leadingAnchor.constraint(equalTo: separator.trailingAnchor),
            navigation.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            navigation.view.topAnchor.constraint(equalTo: view.topAnchor),
            navigation.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        navigation.didMove(toParent: self)

        // ✕ は元に戻す・やり直すの左に置く（編集画面の左の並びは、開いた時に1回だけ決まる）。
        editor.loadViewIfNeeded()
        let close = UIBarButtonItem(systemItem: .close, primaryAction: UIAction(title: "並べて読むのを閉じる") { [weak self] _ in
            self?.close()
        })
        close.accessibilityLabel = "並べて読むのを閉じる"
        close.accessibilityIdentifier = "readAlongClose"
        editor.navigationItem.leadingItemGroups.insert(UIBarButtonItemGroup.fixedGroup(items: [close]), at: 0)

        // 右半分の間に画面が狭くなったら（Slide Over・狭い Split View）、閉じる（左のノートに戻る）。
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (pane: ReadAlongPaneController, _: UITraitCollection) in
            if pane.mode == .pane, pane.traitCollection.horizontalSizeClass == .compact {
                pane.close()
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didScrollToStart else { return }
        didScrollToStart = true
        // 同じノートなら、元の画面と同じページから（並べ終わってから動かす）。
        if let startPage {
            DispatchQueue.main.async { [weak self] in
                self?.editor.scrollToPage(at: startPage, animated: false)
            }
        }
    }

    /// 閉じる。書きかけの文字は確定してから（保存は中の編集画面が閉じる時に回る）。
    func close() {
        guard !isClosed else { return }
        isClosed = true
        editor.commitPendingEdits()
        switch mode {
        case .pane:
            let finish = onClose
            onClose = nil
            willMove(toParent: nil)
            view.removeFromSuperview()
            removeFromParent()
            finish?()
        case .fullScreen:
            onClose?()
            onClose = nil
            dismiss(animated: true)
        }
    }

    // MARK: 出す

    /// host（編集画面）の右半分に開く。host のページは左半分に並べ直す。
    @discardableResult
    static func showBeside(_ host: NoteEditorViewController, document: StudyDocument, startPage: Int?) -> ReadAlongPaneController {
        let pane = ReadAlongPaneController(store: host.store, document: document, startPage: startPage, mode: .pane)
        host.addChild(pane)
        pane.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(pane.view)
        NSLayoutConstraint.activate([
            pane.view.topAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.topAnchor),
            pane.view.bottomAnchor.constraint(equalTo: host.view.bottomAnchor),
            pane.view.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
            pane.view.widthAnchor.constraint(equalTo: host.view.widthAnchor, multiplier: 0.5),
        ])
        // 元の画面のページの右端を、右半分の左端にする（並べ直しは編集画面の viewDidLayoutSubviews に任せる）。
        let scrollView = host.scrollView
        let original = host.view.constraints.first { constraint in
            (constraint.firstItem as? UIView) === scrollView && constraint.firstAttribute == .trailing
                && (constraint.secondItem as? UIView) === host.view
        }
        original?.isActive = false
        let edge = scrollView.trailingAnchor.constraint(equalTo: pane.view.leadingAnchor)
        edge.isActive = true
        pane.onClose = { [weak host] in
            edge.isActive = false
            original?.isActive = true
            host?.view.setNeedsLayout()
        }
        pane.didMove(toParent: host)
        host.view.setNeedsLayout()
        return pane
    }

    /// 全画面でもう1つ開く（狭い画面で、新しいウインドウが使えない時）。
    static func presentFullScreen(from host: NoteEditorViewController, document: StudyDocument, startPage: Int?) {
        let pane = ReadAlongPaneController(store: host.store, document: document, startPage: startPage, mode: .fullScreen)
        pane.modalPresentationStyle = .fullScreen
        host.present(pane, animated: true)
    }
}
