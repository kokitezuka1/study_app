import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// ノートの画面。ページを縦に並べ、指でスクロール・2本指で拡大縮小、Apple Pencil で描く。
@MainActor
final class NoteEditorViewController: UIViewController, PageCanvasDelegate, UIPencilInteractionDelegate, UIScrollViewDelegate,
    UINavigationItemRenameDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    static let pageGap: CGFloat = 6
    static let sideInset: CGFloat = 16
    static let minZoom: CGFloat = 0.5
    static let maxZoom: CGFloat = 5

    /// テスト用の切り替え（DEBUG ビルドで起動引数 -UITestFingerInk があるときだけ）。
    static var fingerInkForTesting: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-UITestFingerInk")
        #else
        return false
        #endif
    }

    let store: DocumentStore
    private(set) var document: StudyDocument
    /// 別のウインドウで同じノートを開いた時の、共通の版とのつながり（Windows/OpenNoteRegistry.swift）。
    private var openSession: OpenNoteSession?
    /// 別のウインドウの版を読み直している間（保存し直さない）。
    private var applyingOtherWindowEdit = false
    /// このノートが消された（もう保存しない）。
    private var noteWasDeleted = false
    /// 画面から離れる途中（戻る・ほかの画面へ）。タブの帯・ツールバーを片付けると安全な領域が変わり、
    /// その時にページを並べ直すと、戻る動きの間にノートが一瞬大きくなる（12/22）。離れる間は並べ直さない。
    private var isLeavingScreen = false
    /// 動きの記録（いつ・どのページに・何をしたか。Activity/）。
    let activity = EditorActivity()
    /// 全ページで1つの元に戻す履歴（ページをまたいで、描いた順に戻る）。
    let inkUndoManager = UndoManager()
    /// 元に戻す履歴の目印（同期で届いた変更とぶつかる操作だけを外す。Sync/RemoteDocumentDiff.swift）。
    let remoteUndo = RemoteUndoTracker()
    /// ペンケース・消しゴムの設定（Pens/PenToolbox.swift。保存もそこ）。
    private let penBox = PenToolbox()
    /// 名前が自動のままなら、中身から名前を考えて付ける（AI/NoteAutoTitle.swift）。
    private lazy var autoTitle = NoteAutoTitleController(editor: self)
    private var pens: [PenSettings] { penBox.pens }
    private var activePen = 0 {
        didSet { if oldValue != activePen { rememberPensForNote() } }
    }
    /// ノートごとのペンの状態を戻している間は、覚え直さない。
    private var restoringNotePens = false
    /// いまの道具の種類。ペンは activePen のペンを使う。
    private enum ToolKind { case pen, eraser, lasso, marker, text }
    private var toolKind: ToolKind = .pen {
        // ふつうの道具を選んだら、道具の面の道具（レーザー・図形など）をやめる。
        didSet { editorTools.regularToolSelected() }
    }
    /// レーザーペン・図形・あとで質問・コピー＆貼り付け・ショートカットなど（EditorTools/）。
    lazy var editorTools = EditorToolsController(editor: self)
    /// ページのめくり方（縦・横・見開き・右とじ）・プレゼンテーション・解き直し・複製して読む（Editor/PageModeController.swift）。
    lazy var pageModes = PageModeController(editor: self)
    /// 題名のメニューの「書き出す」（PDF・書き出しの設定・元データの zip。Editor/EditorExportMenu.swift）。
    lazy var noteExporter = NoteExportCoordinator(presenter: self, store: store)
    /// フリーボード（ページの外に広げる）とレイヤー（Editor/PageBoardController.swift）。
    lazy var pageBoards = PageBoardController(editor: self)
    /// 問題のノートの「提出」「採点待ち」「点数」のボタン（Agenda/AssignmentEditorBar.swift）。
    lazy var assignmentBar = AssignmentEditorBar(editor: self)
    /// 定規を出しているか（種類は設定。目盛りの定規・三角定規・分度器は EditorTools/RulerOverlay.swift が出す）。
    private var isRulerOn = false
    /// PencilKit の定規（「Apple の定規」を選んだ時だけ）。
    private var appleRulerOn: Bool { isRulerOn && RulerSettings.kind() == .apple }
    /// ノートのタブの帯（Editor/NoteTabStrip.swift）。
    private lazy var noteTabs = NoteTabsCoordinator(editor: self)
    /// タブをいちばん上の段に置く時の、道具の段。
    fileprivate let toolRow = UIToolbar()
    /// 道具の段を最後に並べた時の幅。
    fileprivate var toolRowLaidOutWidth: CGFloat = 0
    /// 暗記マーカーの色（次に作る帯の色）。今のアプリと同じく、ノートを開いている間だけ覚える。
    private var markerColor = MarkerPalette.defaultColor
    /// Apple Pencil を握ったときのパレット（PencilPalette/）。
    private lazy var pencilPalette = PencilPaletteController(host: self)
    /// 握ったときにフリーボードと同じ Apple標準の道具パレットを出す（PencilPalette/SystemToolPicker.swift）。
    private lazy var systemPicker = SystemToolPickerBridge(host: self)
    /// Apple Pencil のダブルタップ・スクイーズを受ける。Apple標準のパレットの間は、ダブルタップだけ受ける delegate に替える。
    private var pencilInteraction: UIPencilInteraction?
    private lazy var tapOnlyPencilDelegate = PencilTapOnlyDelegate { [weak self] interaction, tap in
        guard let self else { return }
        self.pencilPalette.handleTap(tap, in: interaction.view ?? self.view)
    }
    /// Apple標準のパレットの後ろの道具（ペンケースに無い種類。水彩・クレヨンなど）で描いている時のペン。
    private var transientPen: PenSettings?
    /// 次に作るテキストボックスの見た目（ノートを開いている間だけ覚える）。
    private var textStyle = TextStyleSettings()
    /// 指（Mac ではマウス）でも描くか（iPhone・Mac と「指で描く」の設定。Platform/CompactLayout.swift）。
    private(set) var fingerDrawingOn = false
    /// 狭い画面で下のツールバーに出しているペンの数（入らないペンは「⋯ › ペン」）と、その時の幅。
    private var compactPenCount = 0
    /// 広い画面でも、バーの幅が足りない時（iPad の縦など）は、ページ一覧と AI を「⋯」の中へ移す（12/23 シミュレーター確認:
    /// 縦向きでペン・消しゴムが右上の「»」に隠れていた）。
    fileprivate var regularBarIsNarrow = false
    private var compactToolbarWidth: CGFloat = 0
    /// 中身を見せている付箋（ノートを開き直すと隠れた状態に戻る。Dart の _revealedStickers と同じ）。
    private var revealedStickers: Set<String> = []

    let scrollView = UIScrollView()
    let pageContainer = UIView()
    private let addPageButton = UIButton(type: .system)
    private(set) var pageViews: [PageCanvasView] = []
    /// ページの並びから外した絵（消したページなど）。元に戻すで同じページが戻ったら、この絵を使い直す
    /// （PencilKit の線の元に戻す履歴は、絵の中のキャンバスごとに持つため）。
    private var retiredPageViews: [String: PageCanvasView] = [:]
    /// 新しいページのテンプレート（前に選んだもの）。
    private var pageTemplate = PageTemplate.load()
    /// 確定している拡大率（ページの枠を実際の大きさで並べている倍率）。
    /// 拡大中は外側のスクロールビューの zoomScale で見せ、止まったらここに取り込んで並べ直す。
    private var committedZoom: CGFloat = 1
    /// 拡大を確定している途中（ページの枠と見えている位置がそろうまで、見えるページを決め直さない）。
    private var isCommittingZoom = false
    /// PDF から作ったノートの背景（PDF から作っていなければ nil）。開いた時に1回だけ読む。
    lazy var pdfBackgrounds: PDFPageBackgrounds? = PDFPageBackgrounds.load(
        pdfURL: store.pdfURL(noteID: document.id),
        pageMapURL: store.pageMapURL(noteID: document.id)
    )
    /// ページの背景画像（プリントの写真・テンプレート）。
    private lazy var imageBackgrounds = PageImageBackgrounds(directory: store.images.directory)
    /// いま敷いている（敷こうとしている）背景画像（ページの id → 画像のキー）。
    private var shownImageBackgrounds: [String: String] = [:]
    /// 背景を取れなかった時の頼み直し（1つだけ待たせる）と、その回数（開いている間）。
    private var backgroundRetryTask: Task<Void, Never>?
    private var backgroundRetryCount = 0
    /// いま背景に欲しい細かさ（ページの id → PDF の1点あたりのピクセル数）。描き上がった画像はこれと同じ時だけ敷く。
    private var wantedBackgrounds: [String: Double] = [:]
    private var penItems: [UIBarButtonItem] = []
    private var eraserItem = UIBarButtonItem()
    private var lassoItem = UIBarButtonItem()
    private var rulerItem = UIBarButtonItem()
    private var imageItem = UIBarButtonItem()
    private var markerItem = UIBarButtonItem()
    private var textItem = UIBarButtonItem()
    private var revealItem = UIBarButtonItem()
    private var undoItem = UIBarButtonItem()
    private var redoItem = UIBarButtonItem()
    private var pageListItem = UIBarButtonItem()
    private var searchItem = UIBarButtonItem()
    /// ノート内検索の文字（閉じても覚えておき、次に開いた時に入れておく。Dart の ctrl.searchQuery と同じ）。
    private var searchQuery = ""
    /// 光らせているか（検索の画面を開いている間だけ）。
    private var isShowingSearch = false
    /// いま見ている一致（ページの id と画像座標の枠）。
    private var currentSearchMatch: (pageID: String, rect: CGRect)?
    private weak var searchPanel: NoteSearchViewController?
    /// ページの文字の配置（ノート内検索で使う。読んだ分は、ノートを開いている間だけ覚える）。
    private lazy var textIndex = PageTextIndex(
        imageDirectory: store.images.directory,
        pdfURL: store.pdfURL(noteID: document.id),
        pageMapURL: store.pageMapURL(noteID: document.id)
    )
    /// 目次（TOC/TocController.swift）。
    private lazy var toc = TocController(
        textIndex: textIndex,
        document: { [unowned self] in self.document },
        commit: { [unowned self] updated in
            self.document = updated
            self.documentDidChange()
        },
        openPage: { [unowned self] index in self.scrollToPage(at: index, animated: false) }
    )
    private var tocItem = UIBarButtonItem()
    /// AI（ノートへの質問）と「その他」のメニュー。
    private var aiItem = UIBarButtonItem()
    private var moreItem = UIBarButtonItem()
    /// 「＋」: 写真・ファイル・カメラ・定規（書く道具ではないが、紙に足すもの）。
    private(set) var insertItem = UIBarButtonItem()
    /// 投げ縄の隣の「囲んでAIに質問」（押すと囲む面。長押しで「囲んで文字を読む」）。
    private(set) lazy var circleAskItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            image: CircleAsk.menuImage,
            primaryAction: UIAction(title: CircleAsk.title) { [weak self] _ in self?.startCircleAsk() },
            menu: UIMenu(children: [
                UIAction(title: CircleAsk.title, subtitle: "囲んだところをAIに聞く", image: CircleAsk.menuImage) { [weak self] _ in
                    self?.startCircleAsk()
                },
                UIAction(title: CircleRead.title, subtitle: "印刷も手書きも。コピー・検索に", image: CircleRead.menuImage) { [weak self] _ in
                    self?.startCircleRead()
                },
            ])
        )
        item.accessibilityIdentifier = "circleAsk"
        item.accessibilityLabel = CircleAsk.title
        return item
    }()
    /// 録音のボタン（Recording/RecordingToolbarItems.swift）。
    private var recordingItems: RecordingToolbarItems?
    /// 1日1回の自動の履歴（History/NoteHistory.swift）。
    private lazy var historyAutoSaver = NoteHistoryAutoSaver(
        history: NoteHistory.store(for: store),
        document: { [weak self] in self?.document }
    )
    /// スクロールの間だけ下に出す「3 / 12」。
    private let pageNumberBadge = PageNumberBadge()
    private var hidePageNumberTask: Task<Void, Never>?
    /// 書いている最中に届いた「ほかの所の変更」を、手を離した後に読み直す予定（1つだけ）。
    private var outsideReloadTask: Task<Void, Never>?
    /// 開いた時のページが決まった（前に見ていたページへ移した・ほかの所が頼んだページへ移した）。
    private var startPageChosen = false
    /// 前に見ていたページへ移す予定を入れた（最初に出る時だけ）。
    private var startPageScheduled = false
    /// ページ一覧（開いている間だけ）。
    private weak var pageList: PageListViewController?
    private lazy var pageThumbnails = PageThumbnailRenderer(
        imageDirectory: store.images.directory,
        pdfURL: store.pdfURL(noteID: document.id),
        pageMapURL: store.pageMapURL(noteID: document.id)
    )

    init(store: DocumentStore, document: StudyDocument) {
        self.store = store
        self.document = document
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(title: "ノート内を検索", action: #selector(searchKeyPressed), input: "f", modifierFlags: .command),
            UIKeyCommand(title: "ページへ移動", action: #selector(goToPageKeyPressed), input: "g", modifierFlags: [.command, .alternate]),
            UIKeyCommand(title: "機能を探す", action: #selector(featureFinderKeyPressed), input: "k", modifierFlags: .command),
            UIKeyCommand(title: "囲んで質問", action: #selector(circleAskKeyPressed), input: "a", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "エージェントに頼む", action: #selector(agentKeyPressed), input: "j", modifierFlags: .command),
            UIKeyCommand(title: "ライブラリに戻る", action: #selector(backToLibraryKeyPressed), input: "[", modifierFlags: .command),
        ] + editorTools.keyCommands + pageModes.keyCommands
    }

    /// プレゼンテーションの間は、上の時刻などの帯も隠す。
    override var prefersStatusBarHidden: Bool { pageModes.isPresenting }

    /// 選んだもののコピー・貼り付け（⌘C・⌘V。EditorTools/）。
    override func copy(_ sender: Any?) { editorTools.copySelection(cut: false) }
    override func paste(_ sender: Any?) { editorTools.paste() }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if let answer = editorTools.canPerform(action) { return answer }
        return super.canPerformAction(action, withSender: sender)
    }

    /// 2本指・3本指のタップを使う間は、システムの3本指の操作（元に戻すの表示）を止める。
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration {
        editorTools.usesFingerTaps ? .none : .default
    }

    @objc private func backToLibraryKeyPressed() {
        navigationController?.popViewController(animated: true)
    }

    @objc private func searchKeyPressed() {
        showSearch()
    }

    // MARK: 画面

    override func viewDidLoad() {
        super.viewDidLoad()
        startOpenNoteSession()
        view.backgroundColor = .systemGroupedBackground
        title = document.title
        navigationItem.largeTitleDisplayMode = .never

        penBox.host = self
        configureToolbar()
        configureScrollView()
        applyFingerDrawing()
        // iPhone・Slide Over（狭い幅）では道具を下のツールバーへ、広くなったらバーへ戻す。
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (editor: NoteEditorViewController, _: UITraitCollection) in
            editor.applyBarLayout()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(fingerDrawingSettingChanged),
                                               name: FingerDrawingSettings.didChange, object: nil)
        for page in document.pages {
            addPageView(for: page)
        }
        configureAddPageButton()
        configurePageNumberBadge()
        editorTools.install()
        noteTabs.install()
        let pencilInteraction = UIPencilInteraction(delegate: self)
        view.addInteraction(pencilInteraction)
        self.pencilInteraction = pencilInteraction
        pencilPalette.attach(to: view)
        NotificationCenter.default.addObserver(self, selector: #selector(pencilSettingsChanged),
                                               name: PencilPaletteSettings.didChange, object: nil)
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(inkUndoManagerDidUndoOrRedo),
                                                   name: name, object: inkUndoManager)
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(undoManagerGroupClosed),
            name: .NSUndoManagerDidCloseUndoGroup,
            object: inkUndoManager
        )
        restorePensForNote()
        refreshTool()
        updateUndoButtons()
        // 同期・秘書がこのノートを書き換えたら、ファイルから読み直す。
        NotificationCenter.default.addObserver(self, selector: #selector(noteChangedElsewhere(_:)), name: .homeSyncNoteDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(noteChangedElsewhere(_:)), name: .secretaryDidEditNote, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(noteChangedElsewhere(_:)), name: .noteFileDidChangeOutsideEditor, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(noteWasDeletedElsewhere(_:)), name: .documentStoreDidDeleteNote, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        historyAutoSaver.start()
        AppServices.shared?.sync.noteOpened(document.id)
        applyPencilMode()
        noteTabs.editorDidAppear()
        autoTitle.editorDidAppear()
        updatePageSubtitle()
        // 前に見ていたページへ移った後（restoreLastPage は、表示の前に頼んである）に数え始める。
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isLeavingScreen, self.view.window != nil else { return }
            self.activity.opened(self.document, at: self.currentPageIndex)
        }
    }

    /// Apple標準の道具パレット（握ると出る）には、エディタが first responder である必要がある。
    override var canBecomeFirstResponder: Bool { true }

    /// 弧の「元に戻す・やり直す」やキーボードの ⌘Z が、ノートの線の履歴を使うように。
    override var undoManager: UndoManager? { inkUndoManager }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if isLeavingScreen {
            // 戻るのをやめた（途中で指を戻した）・ほかの画面から戻ってきた: 並べ直しを戻す。
            isLeavingScreen = false
            view.setNeedsLayout()
        }
        setBackSwipeEnabled(false)
        // 狭い画面では書く道具を下のツールバーに出す（広い画面では出さない）。
        navigationController?.setToolbarHidden(!isCompactWidth, animated: animated)
        // 前に見ていたページから始める（並べ終わってから。検索などが別のページを頼んだら、そちらが勝つ）。
        if !startPageScheduled {
            startPageScheduled = true
            DispatchQueue.main.async { [weak self] in self?.restoreLastPage() }
        }
        // 左上の戻るボタンは、フリーボードと同じく「＜」だけにして道具の場所を空ける。
        if let stack = navigationController?.viewControllers, stack.count >= 2,
           stack.last === self {
            stack[stack.count - 2].navigationItem.backButtonDisplayMode = .minimal
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isLeavingScreen = true
        activity.closed()
        autoTitle.cancel()
        endTextEditing()
        rememberCurrentPage()
        pencilPalette.dismiss(animated: false)
        systemPicker.deactivate()
        store.flush()
        historyAutoSaver.cancel()
        setBackSwipeEnabled(true)
        navigationController?.setToolbarHidden(true, animated: animated)
        WeakHeatmap.editorWillDisappear(self)
        pageModes.editorWillDisappear()
        noteTabs.editorWillDisappear()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        pencilPalette.dismiss(animated: false)
    }

    /// 編集画面では、ページの上の横ドラッグで一覧へ戻らないようにする（iPadOS 26 以降の画面全体の戻るジェスチャーを止める）。
    /// 画面の左端から指でなぞる戻るスワイプは残す。Apple Pencil の線では戻らないよう、端のスワイプは指だけにする。
    private func setBackSwipeEnabled(_ enabled: Bool) {
        guard let nav = navigationController else { return }
        if let edge = nav.interactivePopGestureRecognizer {
            edge.isEnabled = true
            edge.allowedTouchTypes = enabled
                ? [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.pencil.rawValue)]
                : [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        }
        if #available(iOS 26.0, *) {
            nav.interactiveContentPopGestureRecognizer?.isEnabled = enabled
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        noteTabs.layoutDidChange()
        guard !isLeavingScreen else { return }
        relayoutPages()
        // 狭い画面で幅が変わったら（回転など）、下のツールバーに入るペンの数を数え直す。
        if isCompactWidth, abs(view.bounds.width - compactToolbarWidth) > 1 {
            applyBarLayout()
        } else if !isCompactWidth, abs(view.bounds.width - toolRowLaidOutWidth) > 1 {
            // 道具の段は、回転（縦・横）で幅が変わったら並べ直す（入るペンの数が変わる）。
            toolRowLaidOutWidth = view.bounds.width
            applyBarLayout()
        }
    }

    /// 外側のスクロールビューの拡大の範囲。確定の拡大率を基準にした相対の値にする。
    private func applyZoomLimits() {
        scrollView.minimumZoomScale = pageModes.minimumZoom / committedZoom
        scrollView.maximumZoomScale = Self.maxZoom / committedZoom
    }

    /// 道具をナビゲーションバーに並べる（Apple 純正のメモ・フリーボードと同じく、別の帯は作らない）。
    ///
    /// 置き場所の決まり（機能が多くても迷わないように）:
    /// - 表に出すのは、書いている間に何度も使うものだけ。
    /// - 左（戻るボタンと題名の右）: 元に戻す・やり直す。題名のメニューに、名前の変更・履歴・ロック。
    /// - 真ん中: 書く道具（ペン・消しゴム・投げ縄・テキスト ／ 暗記マーカー・見せる隠す ／ ＋）。
    ///   紙に足すもの（写真・ファイル・カメラ・定規）は「＋」の中。
    /// - 右: 検索・ページ（長押しで目次とページへ移動）・AI・⋯。録音している間だけ、録音の印が増える。
    /// - それ以外は「⋯」の中に、いつも同じ順の見出しで並べる。名前で探すなら「⋯ › 機能を探す」（⌘K）。
    /// 色や背景は付けない（Liquid Glass の見た目はシステムに任せる）。選んでいる道具は isSelected で示す。
    private func configureToolbar() {
        penItems = makePenItems()
        eraserItem = UIBarButtonItem(
            image: UIImage(systemName: "eraser"),
            primaryAction: UIAction(title: "消しゴム") { [weak self] _ in self?.toolTapped(.eraser) },
            menu: penBox.eraserMenu()
        )
        eraserItem.accessibilityIdentifier = "eraser"
        lassoItem = UIBarButtonItem(
            image: UIImage(systemName: "lasso"),
            primaryAction: UIAction(title: "投げ縄") { [weak self] _ in self?.toolTapped(.lasso) }
        )
        lassoItem.accessibilityIdentifier = "lasso"
        lassoItem.menu = UIMenu(children: [
            UIAction(title: "AIに聞く（囲んで質問）", image: CircleAsk.menuImage) { [weak self] _ in self?.startCircleAsk() },
            UIAction(title: "文字を読み取る（コピー・検索）", image: CircleRead.menuImage) { [weak self] _ in self?.startCircleRead() },
            UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.editorTools.lassoMenuElements() ?? [])
            },
        ])
        textItem = UIBarButtonItem(
            image: UIImage(systemName: "textformat"),
            primaryAction: UIAction(title: "テキスト") { [weak self] _ in self?.toolTapped(.text) },
            menu: textMenu()
        )
        textItem.accessibilityIdentifier = "text"
        rulerItem = UIBarButtonItem(
            image: UIImage(systemName: "ruler"),
            primaryAction: UIAction(title: "定規") { [weak self] _ in self?.toggleRuler() },
            // 長押しで種類（定規・三角定規・分度器・Apple の定規）と単位。
            menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.editorTools.rulerMenuElements() ?? [])
            }])
        )
        rulerItem.accessibilityIdentifier = "ruler"
        undoItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.uturn.backward"),
            primaryAction: UIAction(title: "元に戻す") { [weak self] _ in self?.undo() }
        )
        undoItem.accessibilityIdentifier = "undo"
        redoItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.uturn.forward"),
            primaryAction: UIAction(title: "やり直す") { [weak self] _ in self?.redo() }
        )
        redoItem.accessibilityIdentifier = "redo"
        imageItem = UIBarButtonItem(image: UIImage(systemName: "photo"), primaryAction: nil, menu: imageMenu())
        imageItem.accessibilityIdentifier = "image"
        insertItem = UIBarButtonItem(
            image: UIImage(systemName: "plus.circle"),
            menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.insertMenuElements() ?? [])
            }])
        )
        insertItem.accessibilityIdentifier = "insert"
        insertItem.accessibilityLabel = "追加"
        markerItem = UIBarButtonItem(
            image: UIImage(systemName: "rectangle.fill"),
            primaryAction: UIAction(title: "暗記マーカー") { [weak self] _ in self?.toolTapped(.marker) },
            menu: markerMenu()
        )
        markerItem.accessibilityIdentifier = "marker"
        revealItem = UIBarButtonItem(
            image: UIImage(systemName: "eye.slash"),
            primaryAction: UIAction(title: "暗記マーカーを見せる・隠す") { [weak self] _ in self?.toggleStickersOnMostVisiblePage() }
        )
        revealItem.accessibilityIdentifier = "markerReveal"
        pageListItem = UIBarButtonItem(
            image: UIImage(systemName: "square.grid.2x2"),
            primaryAction: UIAction(title: "ページ一覧") { [weak self] _ in self?.showPageList() },
            menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.pageMenuElements() ?? [])
            }])
        )
        pageListItem.accessibilityIdentifier = "pageList"
        searchItem = UIBarButtonItem(
            image: UIImage(systemName: "magnifyingglass"),
            primaryAction: UIAction(title: "ノート内を検索") { [weak self] _ in self?.showSearch() }
        )
        searchItem.accessibilityIdentifier = "noteSearch"
        tocItem = UIBarButtonItem(
            image: UIImage(systemName: "list.bullet.indent"),
            primaryAction: UIAction(title: "アウトライン") { [weak self] _ in self?.showToc() }
        )
        tocItem.accessibilityIdentifier = "toc"
        tocItem.accessibilityLabel = "アウトライン（目次としおり）"
        aiItem = UIBarButtonItem(
            image: UIImage(systemName: "sparkles"),
            primaryAction: UIAction(title: "AIに質問") { [weak self] _ in self?.showAIChat() },
            menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.aiMenuElements() ?? [])
            }])
        )
        aiItem.accessibilityIdentifier = "ai"
        moreItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.moreMenuElements() ?? [])
            }])
        )
        moreItem.accessibilityIdentifier = "editorMore"
        moreItem.accessibilityLabel = "その他"
        let recording = RecordingToolbarItems(
            docID: document.id, presenter: self,
            noteTitle: { [weak self] in self?.document.title ?? "" },
            currentPageIndex: { [weak self] in self?.currentPageIndex ?? 0 },
            openPage: { [weak self] index in self?.scrollToPage(at: index, animated: true) },
            addToNote: nil
        )
        recordingItems = recording

        let item = navigationItem
        item.style = .editor
        // 並びを変えたので、前の並べ替え（v1・v2）は引き継がない（v3: 書く ／ 覚える のまとまりに分けた）。
        item.customizationIdentifier = "notes.editor.toolbar.v3"
        item.leadingItemGroups = [UIBarButtonItemGroup.fixedGroup(items: [undoItem, redoItem])]
        // 左の道具を置いても、ライブラリへ戻る「＜」を消さない（置くと標準では消えてしまう）。
        item.leftItemsSupplementBackButton = true
        applyBarLayout()
        NotificationCenter.default.addObserver(self, selector: #selector(recorderStateChanged), name: NoteRecorder.stateDidChange, object: nil)
        item.renameDelegate = self
        // 題名のメニュー（Pages・Numbers と同じく、名前の変更の下に履歴とロック）。
        item.titleMenuProvider = { [weak self] suggested in
            guard let self else { return UIMenu(children: suggested) }
            return UIMenu(children: suggested + [UIMenu(options: .displayInline, children: self.titleMenuExtras())])
        }
    }

    private func configureScrollView() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delegate = self
        applyZoomLimits()
        scrollView.delaysContentTouches = false
        scrollView.alwaysBounceVertical = true
        // 指はスクロールと拡大だけに使う。Apple Pencil は描く（スクロールには渡さない）。
        let directOnly = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scrollView.panGestureRecognizer.allowedTouchTypes = directOnly
        scrollView.pinchGestureRecognizer?.allowedTouchTypes = directOnly
        if Self.fingerInkForTesting {
            scrollView.isScrollEnabled = false
        }
        scrollView.addSubview(pageContainer)
        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
            // 上は画面の端まで（ページはバーの下に潜って流れ、バーの縁はシステムのぼかしで読みやすくする）。
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            // 左はセーフエリアから（ノートのタブを左に並べた時、帯がページに重ならないように）。
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func configureAddPageButton() {
        // システムのボタンの形（iPadOS 26 ではガラス、それより前は灰色のカプセル）。色や角丸は自分で付けない。
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) {
            config = .glass()
        } else {
            config = .gray()
            config.cornerStyle = .capsule
        }
        config.title = "ページを追加"
        config.image = UIImage(systemName: "plus")
        config.imagePadding = 6
        config.buttonSize = .large
        addPageButton.configuration = config
        addPageButton.accessibilityIdentifier = "addPageButton"
        addPageButton.addAction(UIAction { [weak self] _ in self?.addPage() }, for: .touchUpInside)
        // 長押しで、新しいページのテンプレート（罫線・方眼など）を選ぶ。
        addPageButton.menu = pageTemplateMenu()
        addPageButton.showsMenuAsPrimaryAction = false
        pageContainer.addSubview(addPageButton)
    }

    // MARK: ページ

    /// ページを並べる。縦スクロールは、幅を画面に合わせ（拡大率ぶん大きく）、高さは画像の縦横比のまま縦につなぐ。
    /// 横めくり・見開きは、画面1つぶんの枠を横に並べる（計算は Editor/PageLayoutMode.swift）。
    /// 余白・すき間も拡大率ぶん大きくするので、拡大した絵と同じ配置になる。
    /// 拡大の途中（外側のスクロールビューが zoomScale を持っている間）は、終わってから並べ直す。
    private func relayoutPages() {
        guard scrollView.zoomScale == 1 else { return }
        let viewport = scrollView.bounds.size
        let mode = pageModes.effectiveMode(for: viewport)
        // 横めくり・見開きは、ページが画面に収まる大きさより小さくしない。
        if mode.isPaged, committedZoom < 1 {
            committedZoom = 1
        }
        applyZoomLimits()
        // 画面の回転・めくり方の変更などで枠が変わる時は、見ていたページの枠に合わせ直す（並べ直す前に覚える）。
        let anchor = pageModes.needsAnchor(mode: mode, viewport: viewport, pageCount: pageViews.count) ? currentPageIndex : nil
        // ボタンの大きさは拡大率で変えない（文字の大きさはシステムのまま）。
        let layout = pageModes.layout(
            mode: mode, viewport: viewport, safeArea: view.safeAreaInsets, zoom: committedZoom,
            pageSizes: pageViews.map { $0.boardSize }, buttonSize: addPageButton.intrinsicContentSize
        )
        for (page, frame) in zip(pageViews, layout.pageFrames) {
            // ページの外に広げたページは、ボードの枠の中のページの枠に置く（PageCanvasView+Board.swift）。
            page.frame = page.paperFrame(inBoardFrame: frame)
            page.layoutIfNeeded()
        }
        addPageButton.isHidden = layout.buttonFrame == .zero
        addPageButton.frame = layout.buttonFrame
        pageContainer.frame = CGRect(origin: .zero, size: layout.contentSize)
        scrollView.contentSize = layout.contentSize
        centerContent()
        if let anchor {
            scrollView.contentOffset = layout.offset(
                forSlot: layout.slot(forPage: anchor), current: scrollView.contentOffset, viewportWidth: viewport.width
            )
        }
        updateVisiblePages()
    }

    /// 縮小して内容が画面より小さい時は、真ん中に寄せる。
    private func centerContent() {
        let contentWidth = scrollView.contentSize.width * scrollView.zoomScale
        let insetX = max((scrollView.bounds.width - contentWidth) / 2, 0)
        scrollView.contentInset = UIEdgeInsets(top: 0, left: insetX, bottom: 0, right: insetX)
    }

    /// 画面に見えているページ（上下に1画面ぶんの余裕）にだけ PencilKit のキャンバスを載せる。
    private func updateVisiblePages() {
        guard !isCommittingZoom else { return }
        let margin = scrollView.bounds.height
        // 横めくり・見開きは、左右に1画面ぶんの余裕（次・前のページをめくる前に載せておく）。
        let marginX = pageModes.pagedLayout == nil ? 0 : scrollView.bounds.width
        let visible = pageContainer.convert(scrollView.bounds, from: scrollView).insetBy(dx: -marginX, dy: -margin)
        for page in pageViews {
            if page.boardFrame.intersects(visible) {
                page.attachCanvas(undoManager: inkUndoManager)
            } else {
                page.detachCanvas()
            }
        }
        updatePDFBackgrounds(visible: visible)
        updateImageBackgrounds(visible: visible)
        editorTools.pagesDidUpdate()
        pageModes.pagesDidUpdate()
    }

    /// 見えているページ（上下に1画面ぶんの余裕）に、ページの背景画像を敷く。外れたページの背景は外す（メモリのため）。
    /// PDF の背景のあるページは、PDF のほうを使う。
    private func updateImageBackgrounds(visible: CGRect) {
        let pdf = pdfBackgrounds
        // 並びが一時的にずれていても（ページを足した直後など）飛ばさないよう、id で引く（12/22 背景が白いまま）。
        let pagesByID = Dictionary(document.pages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for view in pageViews {
            guard let page = pagesByID[view.pageID] else { continue }
            if pdf?.hasBackground(pageID: page.id) == true, !page.usesTemplate { continue }
            let pageID = page.id
            let wanted = view.frame.intersects(visible) ? page.imageKey : ""
            guard shownImageBackgrounds[pageID, default: ""] != wanted else { continue }
            shownImageBackgrounds[pageID] = wanted
            if wanted.isEmpty {
                view.setBackground(nil)
                continue
            }
            imageBackgrounds.load(page, failed: { [weak self] in
                // 読めなかった・取れなかった: 「敷いた」印を外し、少し待ってもう一度頼む（スクロールしなくても）。
                guard let self, self.shownImageBackgrounds[pageID] == wanted else { return }
                self.shownImageBackgrounds[pageID] = nil
                self.scheduleBackgroundRetry()
            }) { [weak self, weak view] rendered in
                guard let self, let view, self.shownImageBackgrounds[pageID] == wanted else { return }
                view.setBackground(rendered)
            }
        }
    }

    /// 背景を取れなかったページのために、少し後で見えているページの背景を頼み直す（続けて失敗した時は間を空ける）。
    private func scheduleBackgroundRetry() {
        guard backgroundRetryTask == nil, backgroundRetryCount < 5 else { return }
        backgroundRetryCount += 1
        let delay = UInt64(min(30, 3 * backgroundRetryCount)) * 1_000_000_000
        backgroundRetryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled else { return }
            self.backgroundRetryTask = nil
            guard self.isViewLoaded, self.view.window != nil else { return }
            self.updateVisiblePages()
        }
    }

    /// 見えているページ（上下に1画面ぶんの余裕）に PDF の背景を敷き、外れたページの背景は外す（メモリのため）。
    ///
    /// 細かさはページの枠の今の幅で決める。拡大の途中（外側のスクロールビューが zoomScale を持つ間）は、
    /// 敷いてある背景をそのまま拡大して見せ、まだ背景の無いページにだけ今の枠の幅で敷く。
    /// 拡大が止まって並べ直したら（relayoutPages）、新しい幅に合わせて描き直す。
    private func updatePDFBackgrounds(visible: CGRect) {
        guard let backgrounds = pdfBackgrounds else { return }
        let isZooming = abs(scrollView.zoomScale - 1) > 0.0001
        let scale = traitCollection.displayScale > 0 ? Double(traitCollection.displayScale) : 2
        var wanted: [String: Double] = [:]
        // テンプレートに替えたページは、PDF ではなくページの画像（テンプレート）を敷く。
        let templated = Set(document.pages.filter(\.usesTemplate).map(\.id))
        for page in pageViews where backgrounds.hasBackground(pageID: page.pageID) && !templated.contains(page.pageID) {
            guard page.frame.intersects(visible) else {
                page.setBackground(nil)
                continue
            }
            if isZooming, let current = page.backgroundPixelsPerPoint {
                wanted[page.pageID] = current
                continue
            }
            wanted[page.pageID] = PDFBackgroundResolution.pixelsPerPoint(
                viewWidth: Double(page.frame.width),
                displayScale: scale,
                pageSize: PDFBackgroundResolution.pdfPageSize(imageSize: page.imageSize)
            )
        }
        wantedBackgrounds = wanted
        backgrounds.setWanted(wanted)
        for page in pageViews {
            guard let ppp = wanted[page.pageID], page.backgroundPixelsPerPoint != ppp else { continue }
            let pageID = page.pageID
            backgrounds.render(pageID: pageID, pixelsPerPoint: ppp) { [weak self, weak page] rendered in
                guard let self, let page, self.wantedBackgrounds[pageID] == rendered.pixelsPerPoint else { return }
                page.setBackground(rendered)
            }
        }
        // 全体の画像では細かさが足りない時（大きく拡大した時）は、見えている所だけタイルで重ねる（PDFTileView）。
        backgrounds.updateTiles(
            pages: pageViews, viewport: pageContainer.convert(scrollView.bounds, from: scrollView),
            isZooming: isZooming, displayScale: scale, excluded: templated
        )
    }

    @discardableResult
    private func addPageView(for page: StudyPage) -> PageCanvasView {
        let view = makePageView(for: page)
        pageViews.append(view)
        return view
    }

    /// ページの絵を作ってページの入れ物に載せる（並び pageViews には入れない）。
    private func makePageView(for page: StudyPage) -> PageCanvasView {
        // 新しい絵には、まだ背景画像を敷いていない。
        shownImageBackgrounds[page.id] = nil
        let view = PageCanvasView(
            pageID: page.id,
            imageSize: CGSize(width: page.imageWidth, height: page.imageHeight),
            strokes: page.strokes,
            tool: currentTool,
            imageNotes: page.imageNotes,
            stickers: page.stickers,
            textNotes: page.textNotes
        )
        view.configureBoardAndLayers(from: page)
        view.textStyle = textStyle
        view.setRevealedStickerIDs(revealedStickers)
        view.delegate = self
        view.acceptsFingerInk = fingerDrawingOn
        view.imageStore = store.images
        view.isRulerOn = appleRulerOn
        view.eraserSettings = penBox.eraser
        view.onEraserFinished = { [weak self] in self?.eraserFinished() }
        // 画像を指で動かしているときは、ページの外側のスクロールを待たせる（画像の操作を優先する）。
        scrollView.panGestureRecognizer.require(toFail: view.moveGesture)
        pageContainer.addSubview(view)
        return view
    }

    /// 最後に、前に選んだテンプレートのページを足して、そこへ移る（元に戻せる）。
    private func addPage() {
        insertTemplatePage(at: document.pages.count, scroll: true)
    }

    // MARK: 画像（貼る・選ぶ・元に戻す）

    private func imageMenu() -> UIMenu {
        var items = [
            UIAction(title: "写真", image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in
                self?.pickPhoto()
            },
            UIAction(title: "ファイル", image: UIImage(systemName: "folder")) { [weak self] _ in
                self?.pickFile()
            },
        ]
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            items.append(UIAction(title: "カメラ", image: UIImage(systemName: "camera")) { [weak self] _ in
                self?.pickCamera()
            })
        }
        return UIMenu(children: items)
    }

    func pickPhoto() {
        #if DEBUG
        // テスト用：写真の選択を通さず、テスト用の画像を貼る（起動引数 -UITestStubImage のときだけ）。
        if ProcessInfo.processInfo.arguments.contains("-UITestStubImage") {
            insertImage(data: Self.stubImageData())
            return
        }
        #endif
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func pickFile() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func pickCamera() {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = self
        present(picker, animated: true)
    }

    #if DEBUG
    /// テスト用の画像（青地に赤い四角）。
    private static func stubImageData() -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 600))
        return renderer.pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
            UIColor.systemRed.setFill()
            context.fill(CGRect(x: 200, y: 150, width: 400, height: 300))
        }
    }
    #endif

    /// 取り込み（縮める・書く）は裏で行い、終わったら今見えているページの中央に貼る。
    func insertImage(data: Data) {
        let directory = store.images.directory
        Task {
            let imported = await Task.detached(priority: .userInitiated) {
                ImageStore.importImage(data, into: directory)
            }.value
            guard let imported else {
                presentImageError()
                return
            }
            placeImage(imported)
        }
    }

    private func presentImageError() {
        let alert = UIAlertController(title: "画像を貼れませんでした", message: "この画像は読めませんでした。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "閉じる", style: .default))
        present(alert, animated: true)
    }

    /// 貼る場所：いま画面に見えているページのうち、一番広く見えているもの。その見えている所の中心。
    private func placeImage(_ image: ImportedImage) {
        let visible = pageContainer.convert(scrollView.bounds, from: scrollView)
        func shownArea(_ page: PageCanvasView) -> CGFloat {
            let shown = page.frame.intersection(visible)
            return shown.isNull ? 0 : shown.width * shown.height
        }
        guard let page = pageViews.max(by: { shownArea($0) < shownArea($1) }) ?? pageViews.first else { return }
        let shown = page.frame.intersection(visible)
        let center = shown.isNull
            ? CGPoint(x: page.frame.midX, y: page.frame.midY)
            : CGPoint(x: shown.midX, y: shown.midY)
        let k = page.imageSize.width / page.frame.width
        let size = page.imageSize
        let cx = min(max((center.x - page.frame.minX) * k, 0), size.width)
        let cy = min(max((center.y - page.frame.minY) * k, 0), size.height)

        // 大きさは、ページの半分まで（縦横比は保つ）。ページの中に収まるように寄せる。
        let fitted = ImageGeometry.fitted(
            natural: CGSize(width: image.pixelWidth, height: image.pixelHeight),
            within: CGSize(width: size.width / 2, height: size.height / 2)
        )
        let x = min(max(cx - fitted.width / 2, 0), max(0, size.width - fitted.width))
        let y = min(max(cy - fitted.height / 2, 0), max(0, size.height - fitted.height))
        let note = ImageNote(id: NoteID.make(), rect: CGRect(x: x, y: y, width: fitted.width, height: fitted.height), imageKey: image.key)
        // 貼ると、そのページが選び・変更を知らせてくる（delegate で元に戻す履歴に入る）。
        page.addImage(note)
    }

    /// 画像の変更を1つの操作として扱う。元に戻す・やり直すで、同じ仕組みで前後を入れ替える。
    func changeImages(pageID: String, from before: [ImageNote], to after: [ImageNote]) {
        guard let index = document.pages.firstIndex(where: { $0.id == pageID }) else { return }
        document.pages[index].imageNotes = after
        pageViews.first { $0.pageID == pageID }?.setImageNotes(after)
        inkUndoManager.registerUndo(withTarget: remoteUndo.token(pageID: pageID, kind: .imageNotes)) { [weak self] _ in
            self?.changeImages(pageID: pageID, from: after, to: before)
        }
        inkUndoManager.setActionName("画像の変更")
        activity.did(.image, document, at: index)
        documentDidChange()
    }

    // MARK: 道具

    private var currentTool: InkTool {
        if editorTools.overlayTool != nil { return .overlay }
        return switch toolKind {
        case .pen: .pen(transientPen ?? pens[activePen])
        case .eraser: .eraser
        case .lasso: .lasso
        case .marker: .marker(color: markerColor)
        case .text: .text
        }
    }

    /// このノートで最後に使ったペンの太さ・色・濃さと、選んでいたペンに戻す（Pens/NotePenMemory.swift）。
    private func restorePensForNote() {
        guard let saved = NotePenMemory.entry(for: document.id) else { return }
        restoringNotePens = true
        defer { restoringNotePens = false }
        for (id, state) in saved.pens {
            guard let index = penBox.index(ofPen: id) else { continue }
            penBox.updatePen(at: index) { pen in
                pen.size = min(max(state.size, PenSettings.minSize), PenSettings.maxSize)
                pen.color = state.color
                pen.opacity = min(max(state.opacity, PenSettings.minOpacity), 1)
            }
        }
        if let id = saved.activePenID, let index = penBox.index(ofPen: id) {
            activePen = index
        }
    }

    /// いまのペンの状態を、このノートの分として覚える。
    private func rememberPensForNote() {
        guard !restoringNotePens, isViewLoaded else { return }
        let activeID = pens.indices.contains(activePen) ? pens[activePen].id : nil
        NotePenMemory.record(noteID: document.id, pens: pens, activePenID: activeID)
    }

    private func selectPen(_ index: Int) {
        guard pens.indices.contains(index) else { return }
        activePen = index
        transientPen = nil
        toolKind = .pen
        refreshTool()
    }

    /// 道具を押した。選んでいる道具をもう一度押したら、細かい設定を出す（中身は長押しのメニューと同じ）。
    private func toolTapped(_ kind: ToolKind) {
        guard toolKind == kind else {
            switch kind {
            case .eraser: selectEraser()
            case .lasso: selectLasso()
            case .text: selectText()
            case .marker: selectMarker()
            case .pen: break
            }
            return
        }
        let detail: (String, UIMenu?, UIBarButtonItem) = switch kind {
        case .eraser: ("消しゴム", penBox.eraserMenu(), eraserItem)
        case .lasso: ("投げ縄", lassoItem.menu, lassoItem)
        case .text: ("テキスト", textMenu(), textItem)
        case .marker: ("暗記マーカー", markerMenu(), markerItem)
        case .pen: ("ペン", nil, eraserItem)
        }
        guard let menu = detail.1 else { return }
        ToolDetailViewController.present(title: detail.0, menu: menu, from: self, item: detail.2)
    }

    private func selectEraser() {
        toolKind = .eraser
        refreshTool()
    }

    private func selectLasso() {
        toolKind = .lasso
        refreshTool()
    }

    private func selectMarker() {
        toolKind = .marker
        refreshTool()
    }

    private func selectText() {
        toolKind = .text
        refreshTool()
    }

    /// テキストの見た目を変える。選んでいる箱があればそれにも当てる。テキストの道具に切り替える。
    private func updateTextStyle(_ change: (inout TextStyleSettings) -> Void) {
        change(&textStyle)
        for page in pageViews {
            page.textStyle = textStyle
            page.applyTextStyleToSelection(textStyle)
        }
        textItem.menu = textMenu()
        if toolKind != .text {
            toolKind = .text
            refreshTool()
        }
    }

    private func textMenu() -> UIMenu {
        let style = textStyle
        let sizes = TextStyleSettings.sizePresets.map { preset in
            UIAction(title: preset.name, state: style.fontSize == preset.size ? .on : .off) { [weak self] _ in
                self?.updateTextStyle { $0.fontSize = preset.size }
            }
        }
        let colors = TextStyleSettings.colorPresets.map { preset in
            UIAction(title: preset.name, image: Self.swatch(preset.argb), state: style.color == preset.argb ? .on : .off) { [weak self] _ in
                self?.updateTextStyle { $0.color = preset.argb }
            }
        }
        let aligns = TextStyleSettings.alignNames.indices.map { index in
            UIAction(title: TextStyleSettings.alignNames[index], image: UIImage(systemName: TextStyleSettings.alignSymbols[index]),
                     state: style.align == index ? .on : .off) { [weak self] _ in
                self?.updateTextStyle { $0.align = index }
            }
        }
        let boxes = TextStyleSettings.boxNames.indices.map { index in
            UIAction(title: TextStyleSettings.boxNames[index], state: style.boxStyle == index ? .on : .off) { [weak self] _ in
                self?.updateTextStyle { $0.boxStyle = index }
            }
        }
        return UIMenu(title: "テキスト", children: [
            UIMenu(title: "大きさ", image: UIImage(systemName: "textformat.size"), options: .displayInline, children: sizes),
            UIMenu(title: "色", image: UIImage(systemName: "paintpalette"), children: colors),
            UIAction(title: "太字", image: UIImage(systemName: "bold"), state: style.bold ? .on : .off) { [weak self] _ in
                self?.updateTextStyle { $0.bold.toggle() }
            },
            UIMenu(title: "揃え", image: UIImage(systemName: "text.alignleft"), children: aligns),
            UIMenu(title: "箱", image: UIImage(systemName: "square.dashed"), children: boxes),
        ])
    }

    /// 打っているテキストを確定する（道具を変える・元に戻す・画面を閉じる前）。
    func endTextEditing() {
        for page in pageViews { page.endTextEditing() }
    }

    /// 暗記マーカーの色を選ぶ（その色で、暗記マーカーの道具に切り替える）。
    private func selectMarkerColor(_ argb: Int) {
        markerColor = argb
        toolKind = .marker
        markerItem.menu = markerMenu()
        refreshTool()
    }

    private func markerMenu() -> UIMenu {
        let colors: [UIMenuElement] = MarkerPalette.colors.map { preset in
            UIAction(title: preset.name, image: Self.swatch(preset.argb), state: markerColor == preset.argb ? .on : .off) { [weak self] _ in
                self?.selectMarkerColor(preset.argb)
            }
        }
        // 形（なぞって帯・四角で囲む）。選んだら暗記マーカーの道具にする（Cards/MarkerShape.swift）。
        let shape = MarkerShapeMode.menu { [weak self] in
            guard let self else { return }
            self.selectMarkerColor(self.markerColor)
        }
        return UIMenu(title: "暗記マーカー", children: colors + [shape])
    }

    /// 定規の入れ・切り。道具は変えない（ペンでも投げ縄でも使える）。
    private func toggleRuler() {
        isRulerOn.toggle()
        refreshTool()
    }

    /// 道具を全ページに伝え、ツールバーの色を今の道具に合わせる。
    func refreshTool() {
        if toolKind != .text { endTextEditing() }
        let tool = currentTool
        for page in pageViews {
            page.eraserSettings = penBox.eraser
            page.tool = tool
            page.isRulerOn = appleRulerOn
        }
        // 道具の面の道具（レーザーなど）を使っている間は、ふつうの道具を選んでいる印を付けない。
        let selectedKind: ToolKind? = editorTools.overlayTool == nil ? toolKind : nil
        for (index, item) in penItems.enumerated() where pens.indices.contains(index) {
            item.isSelected = selectedKind == .pen && transientPen == nil && activePen == index
            item.tintColor = Self.toolbarTint(forInk: pens[index].color)
            item.image = UIImage(systemName: pens[index].type.symbolName)
            item.accessibilityLabel = pens[index].type.label
        }
        eraserItem.isSelected = selectedKind == .eraser
        lassoItem.isSelected = selectedKind == .lasso
        markerItem.isSelected = selectedKind == .marker
        textItem.isSelected = selectedKind == .text
        markerItem.tintColor = Self.toolbarTint(forInk: markerColor)
        rulerItem.isSelected = isRulerOn
        rulerItem.accessibilityValue = isRulerOn ? "オン" : "オフ"
        updateRevealButton()
        editorTools.toolDidRefresh()
        pencilPalette.toolDidChange()
        systemPicker.toolDidChange()
        if toolKind != .text { systemPicker.reclaimFirstResponder() }
    }

    /// メニューの色見本（塗りつぶした丸。インクの色そのまま）。
    static func swatch(_ argb: Int) -> UIImage? {
        UIImage(systemName: "circle.fill")?
            .withTintColor(InkBridge.uiColor(argb).withAlphaComponent(1), renderingMode: .alwaysOriginal)
    }

    /// メニューの太さ見本（線の太さで、記号の太さを変える）。
    static func widthSymbol(_ width: Double) -> UIImage? {
        let weight: UIImage.SymbolWeight = width <= 2 ? .ultraLight : (width <= 4 ? .regular : .heavy)
        return UIImage(systemName: "line.diagonal", withConfiguration: UIImage.SymbolConfiguration(weight: weight))
    }

    /// ペンや暗記マーカーのボタンの色。インクの色で塗る（どの色のペンかが一目で分かる。メモのツールパレットと同じ）。
    /// 黒・濃い灰色はダークモードで見えなくなるので、文字の色（.label）にする。
    static func toolbarTint(forInk argb: Int) -> UIColor {
        let c = ARGB.components(argb)
        let luminance = 0.299 * c.red + 0.587 * c.green + 0.114 * c.blue
        return luminance < 0.25 ? .label : InkBridge.uiColor(argb).withAlphaComponent(1)
    }

    // MARK: 名前を変える（題名のメニュー）

    func navigationItem(_ navigationItem: UINavigationItem, didEndRenamingWith title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != document.title else {
            self.title = document.title
            return
        }
        document.title = trimmed
        self.title = trimmed
        // ウインドウの名前（App スイッチャー・Stage Manager・Mac のウインドウ）も新しい名前にする。
        view.window?.windowScene?.title = trimmed
        documentDidChange()
    }

    /// 題名。タブをナビゲーションバーに入れている間は、バーに題名を出さない
    /// （.editor の並びでは題名とタブの帯が同じ所に重なっていた。開いているタブに名前が出ている）。
    override var title: String? {
        didSet { applyTitleVisibility() }
    }

    /// バーの題名の下に、いまのページ（例「5 / 6」）を出す（前のアプリのバーと同じ。iPadOS 26 から）。
    func updatePageSubtitle(_ text: String? = nil) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let shown = pageViews.count > 1 ? (text ?? PageNumberText.of(currentPageIndex, total: pageViews.count)) : nil
            if navigationItem.subtitle != shown { navigationItem.subtitle = shown }
        }
        #endif
    }

    func applyTitleVisibility() {
        let hide = noteTabs.tabsInBar && navigationItem.titleView != nil
        let shown = hide ? "" : (title ?? "")
        if navigationItem.title != shown { navigationItem.title = shown }
    }

    /// 名前を変える（タブの長押し。バーに題名を出していない時の入口）。
    func promptRename() {
        let alert = UIAlertController(title: "名前を変更", message: nil, preferredStyle: .alert)
        alert.addTextField { [weak self] field in
            field.text = self?.document.title
            field.clearButtonMode = .whileEditing
            field.returnKeyType = .done
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "変更", style: .default) { [weak self, weak alert] _ in
            guard let self, let text = alert?.textFields?.first?.text else { return }
            self.navigationItem(self.navigationItem, didEndRenamingWith: text)
        })
        present(alert, animated: true)
    }

    func navigationItemShouldBeginRenaming(_ navigationItem: UINavigationItem) -> Bool {
        true
    }

    // MARK: 暗記マーカーの見せる・隠す（ページごと）

    /// 画面に一番広く見えているページ（ボタンを押したとき、どのページの付箋かを決める）。
    func mostVisiblePage() -> PageCanvasView? {
        let visible = pageContainer.convert(scrollView.bounds, from: scrollView)
        func shownArea(_ page: PageCanvasView) -> CGFloat {
            let shown = page.frame.intersection(visible)
            return shown.isNull ? 0 : shown.width * shown.height
        }
        return pageViews.max(by: { shownArea($0) < shownArea($1) }) ?? pageViews.first
    }

    /// 見えているページの付箋を、隠れていれば全部見せ、見えていれば全部隠す（Dart の setStickersHidden と同じ）。
    private func toggleStickersOnMostVisiblePage() {
        guard let view = mostVisiblePage(),
              let page = document.pages.first(where: { $0.id == view.pageID }) else { return }
        let ids = page.stickers.map(\.id)
        if ids.contains(where: { !revealedStickers.contains($0) }) {
            revealedStickers.formUnion(ids)
        } else {
            revealedStickers.subtract(ids)
        }
        refreshStickerReveal()
    }

    /// 見せている集合を全ページに写し、ボタンの絵と使えるかを直す。
    private func refreshStickerReveal() {
        for page in pageViews {
            page.setRevealedStickerIDs(revealedStickers)
        }
        updateRevealButton()
    }

    private func updateRevealButton() {
        let page = mostVisiblePage().flatMap { view in document.pages.first { $0.id == view.pageID } }
        let stickers = page?.stickers ?? []
        let anyHidden = stickers.contains { !revealedStickers.contains($0.id) }
        revealItem.image = UIImage(systemName: anyHidden ? "eye" : "eye.slash")
        revealItem.isEnabled = !stickers.isEmpty
        revealItem.accessibilityValue = stickers.isEmpty ? nil : (anyHidden ? "隠れている" : "見えている")
    }

    /// ペンのボタン（ペンケースの数だけ）。長押しで色・太さ・種類・設定のメニュー。
    private func makePenItems() -> [UIBarButtonItem] {
        pens.indices.map { index in
            let item = UIBarButtonItem(
                image: UIImage(systemName: pens[index].type.symbolName),
                primaryAction: UIAction(title: "ペン\(index + 1)") { [weak self] _ in
                    guard let self else { return }
                    // 選んでいるペンをもう一度押したら、細かい設定（色・太さ・種類など）を出す。
                    if self.toolKind == .pen, self.activePen == index, self.transientPen == nil {
                        self.penBox.presentSettings(forPenAt: index)
                    } else {
                        self.selectPen(index)
                    }
                },
                menu: penBox.menu(forPenAt: index)
            )
            item.accessibilityIdentifier = "pen\(index + 1)"
            return item
        }
    }

    /// ペンの数・並びが変わった時、ツールバーのペンのボタンを作り直す。
    private func rebuildPenItems() {
        penItems = makePenItems()
        applyBarLayout()
    }

    /// 消しゴムで消し終えた時（「自動で選択解除」）。前のペンに戻る。
    private func eraserFinished() {
        guard toolKind == .eraser else { return }
        toolKind = .pen
        refreshTool()
    }

    // MARK: 元に戻す・やり直す（PencilKit の履歴を、全ページで1つ共有する）

    private func undo() {
        endTextEditing()
        guard inkUndoManager.canUndo else { return }
        inkUndoManager.undo()
        syncAfterUndoOrRedo()
    }

    private func redo() {
        endTextEditing()
        guard inkUndoManager.canRedo else { return }
        inkUndoManager.redo()
        syncAfterUndoOrRedo()
    }

    /// 元に戻す・やり直しの後、見えているページの線を読み直して保存へ回す。
    func syncAfterUndoOrRedo() {
        for page in pageViews where page.isAttached {
            page.syncStrokesFromCanvas()
        }
        updateUndoButtons()
    }

    private func updateUndoButtons() {
        undoItem.isEnabled = inkUndoManager.canUndo
        redoItem.isEnabled = inkUndoManager.canRedo
    }

    @objc private func undoManagerGroupClosed() {
        updateUndoButtons()
    }

    // MARK: 保存

    /// 内容が変わった時。更新日時を直し、保存を予定し、ボタンの状態を直す。
    func documentDidChange() {
        guard !noteWasDeleted else { return }
        if !applyingOtherWindowEdit {
            document.updatedAt = Date()
            // 別のウインドウが同じノートを書いていたら、ページごとに合わせた版を保存する。
            store.scheduleSave(openSession?.commit(document) ?? document)
            AppServices.shared?.sync.noteSaved(document.id)
            // 無限フリーボードは、書いたものが端に近づいたら広げる（少し待ってから。Editor/PageBoardController.swift）。
            pageBoards.documentDidChange()
            autoTitle.documentDidChange()
        }
        updateUndoButtons()
        if isShowingSearch {
            searchPanel?.refresh()
            applySearchHighlights()
        }
    }

    /// 暗記マーカーの付箋の変更を1つの操作として扱う（元に戻す・やり直すで、同じ仕組みで入れ替える）。
    func changeStickers(pageID: String, from before: [MarkerSticker], to after: [MarkerSticker]) {
        guard let index = document.pages.firstIndex(where: { $0.id == pageID }) else { return }
        document.pages[index].stickers = after
        pageViews.first { $0.pageID == pageID }?.setStickers(after)
        inkUndoManager.registerUndo(withTarget: remoteUndo.token(pageID: pageID, kind: .stickers)) { [weak self] _ in
            self?.changeStickers(pageID: pageID, from: after, to: before)
        }
        inkUndoManager.setActionName("暗記マーカーの変更")
        activity.did(.sticker, document, at: index)
        documentDidChange()
        updateRevealButton()
    }

    /// テキストボックスの変更を1つの操作として扱う（元に戻す・やり直すで、同じ仕組みで入れ替える）。
    func changeTextNotes(pageID: String, from before: [TextNote], to after: [TextNote]) {
        guard let index = document.pages.firstIndex(where: { $0.id == pageID }) else { return }
        document.pages[index].textNotes = after
        if let view = pageViews.first(where: { $0.pageID == pageID }), view.textNotes != after {
            view.setTextNotes(after)
        }
        inkUndoManager.registerUndo(withTarget: remoteUndo.token(pageID: pageID, kind: .textNotes)) { [weak self] _ in
            self?.changeTextNotes(pageID: pageID, from: after, to: before)
        }
        inkUndoManager.setActionName("テキストの変更")
        activity.did(.text, document, at: index)
        documentDidChange()
    }

    // MARK: PageCanvasDelegate

    /// 指で長押しした所の文字を選ぶ（前のアプリと同じ）。ページの文字（印刷・手書き）はノート内検索と同じ読み取りを使い、
    /// まだ読んでいないページは、その場で読んでから出す。
    func pageCanvas(_ page: PageCanvasView, didLongPressTextAt point: CGPoint, viewPoint: CGPoint) {
        guard let model = document.pages.first(where: { $0.id == page.pageID }) else { return }
        if let layout = textIndex.cached(model) {
            showTextSelection(layout: layout, page: page, point: point, viewPoint: viewPoint)
            return
        }
        UISelectionFeedbackGenerator().selectionChanged()
        _ = textIndex.index([model], progress: { _, _ in }, completion: { [weak self, weak page] in
            guard let self, let page, let fresh = self.document.pages.first(where: { $0.id == page.pageID }),
                  let layout = self.textIndex.cached(fresh) else { return }
            self.showTextSelection(layout: layout, page: page, point: point, viewPoint: viewPoint)
        })
    }

    private func showTextSelection(layout: PageTextLayout, page: PageCanvasView, point: CGPoint, viewPoint: CGPoint) {
        // 指した所の行（行の枠の中、無ければ近い行）。
        let slop = max(12, CGFloat(page.imageSize.width) * 0.01)
        let line = layout.lines.first(where: { $0.bounds.insetBy(dx: -slop, dy: -slop / 2).contains(point) })
            ?? layout.lines.min(by: { Self.distance($0.bounds, point) < Self.distance($1.bounds, point) })
                .flatMap { Self.distance($0.bounds, point) < slop * 4 ? $0 : nil }
        guard let line, !line.text.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // 指した文字 → その語を選んでおく。
        let chars = line.chars
        let charIndex = chars.firstIndex(where: { $0.insetBy(dx: -2, dy: -slop / 2).contains(point) })
            ?? chars.indices.min(by: { abs(chars[$0].midX - point.x) < abs(chars[$1].midX - point.x) })
        let selection: NSRange? = charIndex.flatMap { i -> NSRange? in
            let prefix = String(line.glyphs.prefix(i).joined())
            let utf16Index = (prefix as NSString).length
            return CircleRead.wordRange(in: line.text, at: utf16Index)
        }
        // 標準の文字の選択が使えない端末（Live Text の無い iPad・Mac）だけ、前の読み取り画面を出す。
        showReadSheet(line: line, selection: selection, page: page)
    }

    /// 語が何回出てくるか（大文字小文字は区別しない）。
    nonisolated private static func count(of word: String, in text: String) -> Int {
        guard !word.isEmpty else { return 0 }
        var n = 0
        var from = text.startIndex
        while let r = text.range(of: word, options: [.caseInsensitive], range: from..<text.endIndex) {
            n += 1
            from = r.upperBound
        }
        return n
    }

    /// 前の読み取り画面（標準の選択が使えない時）。
    private func showReadSheet(line: TextLine, selection: NSRange?, page: PageCanvasView) {
        let k = page.bounds.width / max(page.imageSize.width, 1)
        let lineRect = CGRect(x: line.bounds.minX * k, y: line.bounds.minY * k,
                              width: line.bounds.width * k, height: line.bounds.height * k)
        page.setSearchHighlights([line.bounds], current: line.bounds)
        CircleRead.presentResult(text: line.text, selecting: selection, from: self, sourceView: page, sourceRect: lineRect,
                                 onSearchNote: { [weak self] text in
                                     guard let self, !text.isEmpty else { return }
                                     self.searchQuery = text
                                     self.showSearch()
                                 },
                                 onSearchAll: { [weak self] text in
                                     guard let self, let services = AppServices.shared else { return }
                                     AppNavigation.presentGlobalSearch(from: self, store: self.store, cards: services.cards,
                                                                       navigation: self.navigationController, query: text)
                                 },
                                 onFinish: { [weak self, weak page] in
                                     guard let self, let page else { return }
                                     if self.isShowingSearch { self.applySearchHighlights() } else { page.setSearchHighlights([], current: nil) }
                                 })
    }

    nonisolated private static func distance(_ rect: CGRect, _ point: CGPoint) -> CGFloat {
        hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
    }

    func pageCanvas(_ page: PageCanvasView, didChangeStrokes strokes: [Stroke]) {
        guard let index = document.pages.firstIndex(where: { $0.id == page.pageID }) else { return }
        let before = document.pages[index].strokes
        document.pages[index].strokes = strokes
        activity.ink(document, at: index, from: before, to: strokes)
        documentDidChange()
    }

    func pageCanvas(_ page: PageCanvasView, didChangeImagesFrom before: [ImageNote]) {
        changeImages(pageID: page.pageID, from: before, to: page.imageNotes)
    }

    /// 画像を選んだら、ほかのページの選びを外す（選んでいるのは1つだけ）。
    func pageCanvasDidSelectImage(_ page: PageCanvasView) {
        deselectOthers(than: page)
    }

    /// 選んでいるのは全ページで1つだけ。ほかのページの画像・付箋・テキストの選びを外す。
    private func deselectOthers(than page: PageCanvasView) {
        for other in pageViews where other !== page {
            other.selectImage(nil)
            other.selectSticker(nil)
            other.endTextEditing()
            other.selectTextNote(nil)
        }
    }

    func pageCanvas(_ page: PageCanvasView, didChangeTextNotesFrom before: [TextNote]) {
        changeTextNotes(pageID: page.pageID, from: before, to: page.textNotes)
    }

    func pageCanvasDidSelectTextNote(_ page: PageCanvasView) {
        deselectOthers(than: page)
    }

    func pageCanvas(_ page: PageCanvasView, didChangeStickersFrom before: [MarkerSticker]) {
        changeStickers(pageID: page.pageID, from: before, to: page.stickers)
    }

    /// 付箋をタップしたら、その1枚だけ見せる・隠す（見せている集合は editor が持つ）。
    func pageCanvas(_ page: PageCanvasView, didToggleRevealOf stickerID: String) {
        if revealedStickers.contains(stickerID) {
            revealedStickers.remove(stickerID)
        } else {
            revealedStickers.insert(stickerID)
            activity.did(.reveal, document, at: document.pages.firstIndex { $0.id == page.pageID })
        }
        refreshStickerReveal()
    }

    /// 付箋を選んだら、ほかのページの選びを外す。
    func pageCanvasDidSelectSticker(_ page: PageCanvasView) {
        deselectOthers(than: page)
    }

    // MARK: 写真・ファイル・カメラの選択

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider,
              provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
            guard let data else { return }
            Task { @MainActor in
                self?.insertImage(data: data)
            }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            presentImageError()
            return
        }
        insertImage(data: data)
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        guard let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.95) else {
            return
        }
        insertImage(data: data)
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
    }

    // MARK: Apple Pencil のダブルタップ・スクイーズ（PencilPalette/ に任せる）

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        pencilPalette.handleTap(tap, in: interaction.view ?? view)
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        pencilPalette.handleSqueeze(squeeze, in: interaction.view ?? view)
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        pageContainer
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        updateVisiblePages()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateVisiblePages()
        updateRevealButton()
        if scrollView.isTracking || scrollView.isDecelerating {
            showPageNumber()
        }
    }

    /// 拡大が止まったら、その倍率を確定し、ページの枠を実際の大きさで並べ直す。
    /// 外側の拡大（transform）はやめて、各キャンバスは自分の zoomScale で描き直すので、線がくっきりする。
    /// 表示している場所は変えない（拡大した後の見え方と同じ位置に止める）。
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        guard abs(scale - 1) > 0.0001 else { return }
        let visibleOffset = scrollView.contentOffset
        committedZoom = min(max(committedZoom * scale, Self.minZoom), Self.maxZoom)
        // zoomScale を 1 に戻してから位置（contentOffset）を戻すまでの間は、ページの枠と位置が食い違っている。
        // ここで見えるページを決めると、いま画面にあるページが「見えない」になって背景とキャンバスを外し、
        // すぐ後で敷き直すので、拡大縮小のたびに背景が一瞬白くなっていた（12/26）。位置がそろってから1回だけ決める。
        isCommittingZoom = true
        scrollView.zoomScale = 1
        applyZoomLimits()
        relayoutPages()
        scrollView.contentOffset = visibleOffset
        isCommittingZoom = false
        updateVisiblePages()
        pageModes.zoomDidEnd()
    }

    /// 横めくり・見開きでは、指を離したら枠（1ページ・見開き）ごとに止める。
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        pageModes.snapTarget(velocity: velocity, target: targetContentOffset)
    }
}

// MARK: - ページ一覧・ページの操作

extension NoteEditorViewController: PageListDelegate {
    /// 一番広く見えているページの位置。
    var currentPageIndex: Int {
        guard let view = mostVisiblePage() else { return 0 }
        return document.pages.firstIndex { $0.id == view.pageID } ?? 0
    }

    private func showPageList() {
        endTextEditing()
        syncAfterUndoOrRedo()
        let list = PageListViewController(document: document, currentIndex: currentPageIndex, thumbnails: pageThumbnails)
        list.delegate = self
        let nav = UINavigationController(rootViewController: list)
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        pageList = list
        present(nav, animated: true)
    }

    /// そのページが画面の上に来るようにスクロールする。
    func scrollToPage(at index: Int, animated: Bool) {
        guard pageViews.indices.contains(index) else { return }
        startPageChosen = true
        view.layoutIfNeeded()
        // 横めくり・見開きは、そのページの枠へ。
        if pageModes.scroll(toPage: index, animated: animated) {
            showPageNumber(index: index)
            return
        }
        let page = pageViews[index]
        let top = page.frame.minY * scrollView.zoomScale - Self.sideInset * committedZoom
        let maxY = max(scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom, -scrollView.adjustedContentInset.top)
        let y = min(max(top - scrollView.adjustedContentInset.top, -scrollView.adjustedContentInset.top), maxY)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: animated)
        showPageNumber(index: index)
    }

    // MARK: PageListDelegate

    func pageList(_ list: PageListViewController, open index: Int) {
        list.dismiss(animated: true)
        scrollToPage(at: index, animated: false)
    }

    func pageList(_ list: PageListViewController, insertBlankAt index: Int) {
        insertTemplatePage(at: index, scroll: false)
    }

    func pageList(_ list: PageListViewController, applyTemplate style: PageTemplateStyle, to pageIDs: [String]) {
        applyTemplate(style, to: pageIDs)
    }

    func pageList(_ list: PageListViewController, restoreOriginal pageID: String) {
        changePages(actionName: "元のページに戻す") { document in
            guard let index = document.pages.firstIndex(where: { $0.id == pageID }) else { return }
            document.pages[index].restoreOriginalBackground()
        }
    }

    // MARK: テンプレート（罫線・方眼など）

    /// テンプレートのページを `index` に入れる。画像は裏で作る。`scroll` なら、そのページへ移る。
    private func insertTemplatePage(at index: Int, template: PageTemplate? = nil, scroll: Bool) {
        let template = template ?? pageTemplate
        let at = min(max(index, 0), document.pages.count)
        let neighbor = at > 0 ? document.pages[at - 1] : document.pages.first
        let width = neighbor?.imageWidth ?? StudyPage.blankWidth
        let height = neighbor?.imageHeight ?? StudyPage.blankHeight
        guard template.needsImage else {
            changePages(actionName: "ページの追加", focus: scroll ? at : nil) { document in
                document.insertPage(at: at, template: template, imageKey: nil)
            }
            return
        }
        let directory = store.images.directory
        Task {
            let key = await Task.detached(priority: .userInitiated) {
                PageTemplateRenderer.write(template, width: width, height: height, into: directory)
            }.value
            changePages(actionName: "ページの追加", focus: scroll ? at : nil) { document in
                document.insertPage(at: at, template: template, imageKey: key)
            }
        }
    }

    /// 選んだページの背景をテンプレートに替える（紙の色と間隔は、前に選んだもの）。元のページには戻せる。
    private func applyTemplate(_ style: PageTemplateStyle, to pageIDs: [String]) {
        var chosen = pageTemplate
        chosen.style = style
        let template = chosen
        let targets = document.pages.filter { pageIDs.contains($0.id) }
            .map { (id: $0.id, width: $0.imageWidth, height: $0.imageHeight) }
        guard !targets.isEmpty else { return }
        let directory = store.images.directory
        let pdf = pdfBackgrounds
        Task {
            let keys = await Task.detached(priority: .userInitiated) { [template, targets, directory] () -> [String: String] in
                var keys: [String: String] = [:]
                for target in targets {
                    keys[target.id] = PageTemplateRenderer.write(template, width: target.width, height: target.height, into: directory)
                }
                return keys
            }.value
            changePages(actionName: "テンプレートの変更") { document in
                for (id, key) in keys {
                    guard let index = document.pages.firstIndex(where: { $0.id == id }) else { continue }
                    document.pages[index].applyTemplate(template, imageKey: key, hasPDFBackground: pdf?.hasBackground(pageID: id) == true)
                }
            }
        }
    }

    /// 「ページを追加」の長押しのメニュー。種類を選ぶとそのページを足す。紙の色と間隔は選んでおくだけ。
    private func pageTemplateMenu() -> UIMenu {
        UIMenu(title: "新しいページ", children: pageTemplateMenuElements())
    }

    /// テンプレートを変えたら、メニューの印を付け直して覚える。
    private func setPageTemplate(_ change: (inout PageTemplate) -> Void) {
        change(&pageTemplate)
        pageTemplate.save()
        addPageButton.menu = pageTemplateMenu()
    }

    private func pageTemplateMenuElements() -> [UIMenuElement] {
        let current = pageTemplate
        let styles = PageTemplateStyle.allCases.map { style in
            UIAction(title: style.label, image: UIImage(systemName: style.symbolName), state: style == current.style ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.setPageTemplate { $0.style = style }
                self.addPage()
            }
        }
        let papers = PagePaper.allCases.map { paper in
            UIAction(title: paper.label, image: Self.swatch(paper.background), attributes: .keepsMenuPresented, state: paper == current.paper ? .on : .off) { [weak self] _ in
                self?.setPageTemplate { $0.paper = paper }
            }
        }
        let spacings = PageTemplate.spacingChoices.map { choice in
            UIAction(title: "\(choice.label)（\(Int(choice.mm))mm）", attributes: .keepsMenuPresented, state: choice.mm == current.spacingMm ? .on : .off) { [weak self] _ in
                self?.setPageTemplate { $0.spacingMm = choice.mm }
            }
        }
        return [
            UIMenu(title: "種類を選んで追加", options: .displayInline, children: styles),
            UIMenu(title: "紙の色", image: UIImage(systemName: "paintpalette"), options: .singleSelection, children: papers),
            UIMenu(title: "線の間隔", image: UIImage(systemName: "ruler"), options: .singleSelection, children: spacings),
        ]
    }

    func pageList(_ list: PageListViewController, duplicate pageIDs: [String]) {
        endTextEditing()
        syncAfterUndoOrRedo()
        var changed = document
        var copies: [String: String] = [:]
        // 後ろから複製すると、前の位置がずれない（今のアプリと同じ）。
        for id in pageIDs.reversed() {
            guard let index = changed.pages.firstIndex(where: { $0.id == id }),
                  let copy = changed.duplicatePage(at: index) else { continue }
            copies[copy.id] = id
        }
        // 背景の対応を先に書いておく（一覧の絵が、PDF の背景つきで描かれるように）。
        aliasPDFBackgrounds(copies)
        changePages(actionName: "ページの複製") { document in
            document = changed
        }
    }

    func pageList(_ list: PageListViewController, move pageID: String, to index: Int) {
        changePages(actionName: "ページの並べ替え") { document in
            guard let from = document.pages.firstIndex(where: { $0.id == pageID }) else { return }
            document.movePage(from: from, to: index)
        }
    }

    func pageList(_ list: PageListViewController, delete pageIDs: Set<String>) {
        changePages(actionName: "ページの削除") { document in
            document.removePages(ids: pageIDs)
        }
    }

    func pageList(_ list: PageListViewController, toggleBookmark pageID: String) {
        // しおりは元に戻す履歴に入れない（今のアプリと同じ。もう一度押せば外れる）。
        document.toggleBookmark(pageID: pageID)
        documentDidChange()
        pageList?.reload(document, currentIndex: currentPageIndex)
    }

    // MARK: ページの並びの変更（元に戻せる）

    /// ページの並びを変える。前後の並びを覚えて、元に戻す・やり直すで入れ替える。
    ///
    /// PencilKit の線の履歴は、キャンバス（ページの絵）ごとに持つ。消したページの絵は捨てずに取っておき、
    /// 元に戻すで同じページが戻ったら同じ絵を使うので、線の元に戻す履歴もそのまま続く。
    func changePages(actionName: String, focus: Int? = nil, _ change: (inout StudyDocument) -> Void) {
        endTextEditing()
        syncAfterUndoOrRedo()
        let beforePages = document.pages
        let beforeExtra = document.extra
        var changed = document
        change(&changed)
        guard changed.pages != beforePages || changed.extra != beforeExtra else { return }
        applyPages(changed.pages, extra: changed.extra, focus: focus)
        // extra は、この操作が変えたキーだけを戻す・やり直す（後でほかの所が書いた項目は消さない）。
        registerPagesUndo(
            pages: beforePages, extraPatch: ExtraUndoPatch(from: changed.extra, to: beforeExtra),
            redoPages: changed.pages, redoExtraPatch: ExtraUndoPatch(from: beforeExtra, to: changed.extra),
            actionName: actionName
        )
        if document.pages != beforePages { activity.did(.page, document, at: min(currentPageIndex, max(document.pages.count - 1, 0))) }
        updateUndoButtons()
    }

    /// ページの設定（`extra` の項目）を、元に戻す履歴に入れずに変える（無限フリーボードが広がった時）。
    /// 絵は作り直さずに当てる。当てられなければ作り直す（この時だけ、そのページの線の元に戻す履歴は続かない）。
    func changePageSettingsWithoutUndo(pageID: String, _ change: (inout StudyPage) -> Void) {
        guard let index = document.pages.firstIndex(where: { $0.id == pageID }) else { return }
        var page = document.pages[index]
        change(&page)
        guard page != document.pages[index] else { return }
        document.pages[index] = page
        if let i = pageViews.firstIndex(where: { $0.pageID == pageID }), !pageViews[i].adopt(page) {
            let old = pageViews[i]
            old.syncStrokesFromCanvas()
            document.pages[index].strokes = old.strokes
            let fresh = makePageView(for: document.pages[index])
            retire(old)
            pageViews[i] = fresh
        }
        relayoutPages()
        documentDidChange()
    }

    private func registerPagesUndo(pages: [StudyPage], extraPatch: ExtraUndoPatch, redoPages: [StudyPage], redoExtraPatch: ExtraUndoPatch, actionName: String) {
        // ページの操作は編集画面を target にする（同期で届いた変更とぶつかれば、まとめて外す）。
        remoteUndo.notePageOperation()
        inkUndoManager.registerUndo(withTarget: self) { target in
            target.endTextEditing()
            target.syncAfterUndoOrRedo()
            target.applyPages(pages, extra: extraPatch.applied(to: target.document.extra), focus: nil)
            target.registerPagesUndo(pages: redoPages, extraPatch: redoExtraPatch, redoPages: pages, redoExtraPatch: extraPatch, actionName: actionName)
        }
        inkUndoManager.setActionName(actionName)
    }

    /// ノートのページを入れ替え、ページの絵（PageCanvasView）を並びに合わせて作り直す。
    /// 中身の変わっていないページは、今の絵をそのまま使う（描いている所やスクロールの位置を保つ）。
    private func applyPages(_ pages: [StudyPage], extra: [String: FlutterJSON], focus: Int?) {
        // 見ていたページの、画面の上からの位置（並べ直した後も同じ所に見せる）。
        let anchor = mostVisiblePage()
        let anchorID = anchor?.pageID
        let anchorDelta = anchor.map { $0.frame.minY * scrollView.zoomScale - scrollView.contentOffset.y }
        document.pages = pages
        document.extra = extra
        var existing = Dictionary(pageViews.map { ($0.pageID, $0) }, uniquingKeysWith: { first, _ in first })
        var ordered: [PageCanvasView] = []
        for page in pages {
            // 今の絵か、取っておいた絵を使う。中身が違えば作り直す（古い絵は下でまとめて外す）。
            let candidate = existing.removeValue(forKey: page.id) ?? retiredPageViews.removeValue(forKey: page.id)
            // フリーボードとレイヤーの設定は、作り直さずに当てられれば当てる（adopt）。
            if let view = candidate, Self.view(view, matches: page), view.adopt(page) {
                if view.superview == nil { revive(view) }
                ordered.append(view)
            } else {
                ordered.append(makePageView(for: page))
            }
        }
        // 前の並びにあった絵で、もう使わないもの（消したページ・作り直したページ）を外して取っておく。
        for view in pageViews where !ordered.contains(where: { $0 === view }) {
            retire(view)
        }
        pageViews = ordered
        relayoutPages()
        documentDidChange()
        // 見ていたページが残っていれば、そこを見続ける。
        if let focus {
            scrollToPage(at: focus, animated: false)
        } else if let anchorID, let anchorDelta, let view = pageViews.first(where: { $0.pageID == anchorID }) {
            let top = -scrollView.adjustedContentInset.top
            let bottom = max(scrollView.contentSize.height * scrollView.zoomScale - scrollView.bounds.height + scrollView.adjustedContentInset.bottom, top)
            let y = min(max(view.frame.minY * scrollView.zoomScale - anchorDelta, top), bottom)
            scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x, y: y)
        }
        updateRevealButton()
        pageList?.reload(document, currentIndex: currentPageIndex)
    }

    private static func view(_ view: PageCanvasView, matches page: StudyPage) -> Bool {
        view.strokes == page.strokes && view.imageNotes == page.imageNotes
            && view.stickers == page.stickers && view.textNotes == page.textNotes
            && view.imageSize == CGSize(width: page.imageWidth, height: page.imageHeight)
    }

    /// 絵を並びから外して取っておく。スクロールが待つ相手（画像を動かす操作）も止める。
    private func retire(_ view: PageCanvasView) {
        view.moveGesture.isEnabled = false
        view.delegate = nil
        view.removeFromSuperview()
        view.removePDFTiles()
        retiredPageViews[view.pageID] = view
        // 取っておくのは最近の分だけ（メモリのため）。
        if retiredPageViews.count > 40, let oldest = retiredPageViews.keys.first(where: { $0 != view.pageID }) {
            retiredPageViews.removeValue(forKey: oldest)
        }
    }

    /// 取っておいた絵を、また並びに入れる。道具などは今の設定に合わせる。
    private func revive(_ view: PageCanvasView) {
        pageContainer.addSubview(view)
        view.delegate = self
        view.moveGesture.isEnabled = true
        view.eraserSettings = penBox.eraser
        view.tool = currentTool
        view.isRulerOn = appleRulerOn
        view.textStyle = textStyle
        view.setRevealedStickerIDs(revealedStickers)
        shownImageBackgrounds[view.pageID] = nil
    }

    /// PDF から作ったノートで複製したページにも、元のページと同じ PDF の背景を敷く。
    private func aliasPDFBackgrounds(_ copies: [String: String]) {
        guard !copies.isEmpty else { return }
        PDFPageMapFile.addAliases(copies, at: store.pageMapURL(noteID: document.id))
        guard let backgrounds = pdfBackgrounds else { return }
        for (newID, sourceID) in copies {
            backgrounds.addAlias(pageID: newID, sameAs: sourceID)
        }
        updateVisiblePages()
    }

    // MARK: ページ番号の表示（スクロールの間だけ）

    private func configurePageNumberBadge() {
        pageNumberBadge.translatesAutoresizingMaskIntoConstraints = false
        pageNumberBadge.alpha = 0
        view.addSubview(pageNumberBadge)
        NSLayoutConstraint.activate([
            // ページの並ぶ所の真ん中（右半分に並べて読む間は左半分の真ん中。Editor/ReadAlongPane.swift）。
            pageNumberBadge.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            pageNumberBadge.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
        ])
    }

    private func showPageNumber(index: Int? = nil) {
        guard pageViews.count > 1 else { return }
        let current = index ?? currentPageIndex
        activity.shown(document, at: current)
        let text = PageNumberText.of(current, total: pageViews.count)
        pageNumberBadge.text = text
        updatePageSubtitle(text)
        if pageNumberBadge.alpha < 1 {
            UIView.animate(withDuration: 0.15) { self.pageNumberBadge.alpha = 1 }
        }
        hidePageNumberTask?.cancel()
        hidePageNumberTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, let self else { return }
            UIView.animate(withDuration: 0.3) { self.pageNumberBadge.alpha = 0 }
        }
    }
}

/// 「3 / 12」の小さなカプセル（写真やブックの、スクロール中のページ表示と同じ見せ方）。
final class PageNumberBadge: UIView {
    private let label = UILabel()
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))

    var text: String? {
        get { label.text }
        set {
            label.text = newValue
            accessibilityLabel = newValue.map { "ページ \($0)" }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.clipsToBounds = true
        addSubview(blur)
        label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .monospacedDigitSystemFont(ofSize: 15, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(label)
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -7),
            label.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -14),
        ])
        accessibilityIdentifier = "pageNumber"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        blur.layer.cornerRadius = bounds.height / 2
        blur.layer.cornerCurve = .continuous
    }
}

// MARK: - ノート内検索

extension NoteEditorViewController: NoteSearchDelegate {
    /// 検索の画面を出す（開いていれば、検索の欄に戻る）。
    private func showSearch() {
        // 出ている時にもう一度押したら閉じる（12/23 シミュレーター確認: 押しても閉じなかった）。
        if let searchPanel, searchPanel.presentingViewController != nil {
            searchPanel.close()
            return
        }
        endTextEditing()
        let panel = NoteSearchViewController(index: textIndex, query: searchQuery)
        panel.delegate = self
        panel.modalPresentationStyle = .popover
        if let popover = panel.popoverPresentationController {
            popover.sourceItem = searchItem
            popover.delegate = panel
            // 吹き出しを出したまま、ノートをスクロール・拡大できるようにする。
            popover.passthroughViews = [scrollView]
            // iPhone では下からのシートになる。半分の高さで、上のノートも見えるようにする。
            let sheet = popover.adaptiveSheetPresentationController
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.largestUndimmedDetentIdentifier = .medium
        }
        searchPanel = panel
        isShowingSearch = true
        present(panel, animated: true)
        applySearchHighlights()
    }

    /// 全ページに、当たった所の光を付け直す。
    private func applySearchHighlights() {
        for view in pageViews {
            guard isShowingSearch, !searchQuery.isEmpty,
                  let page = document.pages.first(where: { $0.id == view.pageID }) else {
                view.setSearchHighlights([], current: nil)
                continue
            }
            let rects = NoteSearch.highlightRects(searchQuery, page: page, layout: textIndex.cached(page))
            let current = currentSearchMatch.flatMap { $0.pageID == page.id && rects.contains($0.rect) ? $0.rect : nil }
            view.setSearchHighlights(rects, current: current)
        }
    }

    func noteSearchPages(_ search: NoteSearchViewController) -> [StudyPage] {
        document.pages
    }

    func noteSearchCurrentPage(_ search: NoteSearchViewController) -> Int {
        currentPageIndex
    }

    func noteSearch(_ search: NoteSearchViewController, didChangeQuery query: String) {
        searchQuery = query
        if let match = currentSearchMatch,
           let page = document.pages.first(where: { $0.id == match.pageID }),
           !NoteSearch.highlightRects(query, page: page, layout: textIndex.cached(page)).contains(match.rect) {
            currentSearchMatch = nil
        }
        applySearchHighlights()
    }

    func noteSearch(_ search: NoteSearchViewController, show hit: NoteSearchHit, within: Int) {
        guard let index = document.pages.firstIndex(where: { $0.id == hit.pageID }), pageViews.indices.contains(index) else { return }
        let page = document.pages[index]
        let rects = NoteSearch.highlightRects(searchQuery, page: page, layout: textIndex.cached(page))
        // 文字の数え方と光の数が合わない（保存された文字だけに当たった）ときは、ページを開くだけにする。
        guard rects.indices.contains(within) else {
            currentSearchMatch = nil
            applySearchHighlights()
            scrollToPage(at: index, animated: true)
            return
        }
        let rect = rects[within]
        currentSearchMatch = (page.id, rect)
        applySearchHighlights()
        // 横めくり・見開きで拡大していなければ、ページ全体が見えるので、そのページの枠へめくるだけ。
        if pageModes.pagedLayout?.snapsToSlots == true {
            scrollToPage(at: index, animated: true)
            return
        }
        view.layoutIfNeeded()
        let pageView = pageViews[index]
        let target = pageView.convert(pageView.viewRect(for: rect), to: scrollView).insetBy(dx: -60, dy: -120)
        scrollView.scrollRectToVisible(target, animated: true)
        showPageNumber(index: index)
    }

    func noteSearchDidClose(_ search: NoteSearchViewController) {
        searchQuery = search.query
        isShowingSearch = false
        currentSearchMatch = nil
        applySearchHighlights()
    }
}

// MARK: - ペンの道具箱（Pens/PenToolbox.swift）から

extension NoteEditorViewController: PenToolboxHost {
    func penToolboxPensDidChange(_ toolbox: PenToolbox, rebuildItems: Bool) {
        activePen = min(max(activePen, 0), max(pens.count - 1, 0))
        rememberPensForNote()
        systemPicker.pensDidChange()
        if rebuildItems || penItems.count != pens.count {
            rebuildPenItems()
        } else {
            for (index, item) in penItems.enumerated() {
                item.menu = penBox.menu(forPenAt: index)
            }
        }
        refreshTool()
    }

    func penToolbox(_ toolbox: PenToolbox, selectPenAt index: Int) {
        guard pens.indices.contains(index) else { return }
        activePen = index
        transientPen = nil
        toolKind = .pen
        refreshTool()
    }

    func penToolboxEraserDidChange(_ toolbox: PenToolbox) {
        eraserItem.menu = penBox.eraserMenu()
        systemPicker.pensDidChange()
        refreshTool()
    }

    func penToolboxClearPage(_ toolbox: PenToolbox) {
        endTextEditing()
        mostVisiblePage()?.clearInk()
    }

    func penToolbox(_ toolbox: PenToolbox, barItemForPenAt index: Int) -> UIBarButtonItem? {
        // バーに出していないペン（ツールバーのカスタマイズ・狭い画面）のボタンは、画面に無いので使わない。
        penItems.indices.contains(index) && index < compactPenCount ? penItems[index] : nil
    }
}

// MARK: - ほかの機能へのつなぎ（目次・AI・履歴・ロック・単語帳・苦手・古典・Podcast・同期）

extension NoteEditorViewController {
    // MARK: 目次

    private func showToc() {
        endTextEditing()
        syncAfterUndoOrRedo()
        toc.present(from: self, currentIndex: currentPageIndex, sourceItem: pageListItem)
    }

    @objc private func goToPageKeyPressed() {
        toc.presentGoToPage(from: self, currentIndex: currentPageIndex)
    }

    // MARK: 題名のメニュー（履歴・ロック）

    private func titleMenuExtras() -> [UIMenuElement] {
        var items = NoteHistory.menuElements(
            documentStore: store,
            presenter: self,
            currentDocument: { [weak self] in self?.document ?? .blank(title: "") },
            onRestore: { [weak self] restored in self?.replaceDocument(with: restored) }
        )
        // 書き出す（本棚の長押しと同じ。Editor/EditorExportMenu.swift）。
        items.append(exportMenu())
        items.append(NoteLockFlow.menuAction(noteID: document.id, presenter: self))
        return items
    }

    /// 中身を丸ごと入れ替える（履歴から戻す・ほかの端末や秘書の変更を読み直す）。元に戻す履歴は捨てる。
    func replaceDocument(with restored: StudyDocument) {
        endTextEditing()
        inkUndoManager.removeAllActions()
        remoteUndo.reset()
        document.title = restored.title
        document.subject = restored.subject
        title = restored.title
        applyPages(restored.pages, extra: restored.extra, focus: nil)
        updateUndoButtons()
        toc.documentDidChange(currentIndex: currentPageIndex)
    }

    /// 同期・秘書がこのノートのファイルを書き換えた時。
    @objc private func noteChangedElsewhere(_ notification: Notification) {
        let changedID = (notification.userInfo?["noteID"] as? String) ?? (notification.userInfo?["id"] as? String)
        guard changedID == document.id else { return }
        if notification.userInfo?["pdf"] as? Bool == true {
            // 同期で PDF の背景（PDF か対応表）が届いた: 読み直して敷く。
            pdfBackgrounds = PDFPageBackgrounds.load(pdfURL: store.pdfURL(noteID: document.id),
                                                     pageMapURL: store.pageMapURL(noteID: document.id))
        }
        reloadAfterOutsideChange(fromSync: notification.name == .homeSyncNoteDidChange)
    }

    /// ほかの所（同期・秘書）が書いたファイルを読み直す。前のアプリの失敗（受信で書いた文字・線が消えた）から:
    /// - ペンが触れている間は入れ替えない（線が途中で消える）。手を離した少し後に読み直す。
    /// - 同期からの知らせでは、書きかけの文字を先に確定する。手元にまだ書いていない変更があれば、
    ///   読み直さずに先に書いて送る（同期が混ぜた結果を書き、もう一度知らせてくるので、その時に読む）。
    private func reloadAfterOutsideChange(fromSync: Bool) {
        guard !noteWasDeleted, isViewLoaded else { return }
        outsideReloadTask?.cancel()
        outsideReloadTask = nil
        if pageViews.contains(where: { $0.isDrawing }) {
            outsideReloadTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled, let self else { return }
                self.outsideReloadTask = nil
                self.reloadAfterOutsideChange(fromSync: fromSync)
            }
            return
        }
        if !fromSync, openSession?.isBehindOutside == true {
            adoptSecretaryEdit()
            return
        }
        if fromSync {
            endTextEditing()
            if store.hasPendingSave(id: document.id) {
                store.flush(id: document.id)
                AppServices.shared?.sync.noteSaved(document.id)
                return
            }
        }
        store.flush()
        guard let loaded = try? store.loadWithStamp(id: document.id) else { return }
        applyOutsideChange(loaded.document)
        // この画面が、届いた中身まで知ったことを同期に知らせる（次の保存の差分を、この中身から取る）。
        if let stamp = loaded.stamp { AppServices.shared?.sync.noteReloaded(document.id, stamp: stamp) }
    }

    /// 秘書の命令が書いた版を受け取る（この画面の変更と部品ごとに合わせた、いちばん新しい版）。
    /// 文字を打っている間は待つ（キーボードを閉じない）。待つ間に保存しても、秘書の変更は合わせて書かれるので消えない
    /// （OpenNoteSession.commit）。
    private func adoptSecretaryEdit() {
        if pageViews.contains(where: { $0.textLayer.isEditing }) {
            outsideReloadTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled, let self else { return }
                self.outsideReloadTask = nil
                self.reloadAfterOutsideChange(fromSync: false)
            }
            return
        }
        // 書いたばかりの線を、先にこの画面の版へ入れる（変わっていれば保存に回り、秘書の変更と合わさる）。
        syncAfterUndoOrRedo()
        guard let latest = openSession?.adoptLatest() else { return }
        applyingOtherWindowEdit = true
        applyOutsideChange(latest)
        document.group = latest.group
        document.syncEnabled = latest.syncEnabled
        document.createdAt = latest.createdAt
        document.updatedAt = latest.updatedAt
        applyingOtherWindowEdit = false
        // ファイルにはもう書いてある。同期にだけ知らせる。
        AppServices.shared?.sync.noteSaved(document.id)
    }

    /// ほかの所（同期・秘書）が書いた版を、変わったページ・部品だけに当てる（丸ごと読み直さない。
    /// 違いの求め方と、元に戻す履歴から外すものの決め方は Sync/RemoteDocumentDiff.swift）。
    /// - 画像・付箋・テキストだけが変わったページは、今の絵に差し替える（キャンバスと線の履歴・選択はそのまま）。
    /// - 線・大きさが変わったページだけ、絵を作り直す。ページの増減・並べ替えも applyPages が今の絵を使い回す。
    /// - 元に戻す履歴は、届いた変更とぶつかる操作だけを外す（ほかのページ・ほかの種類の操作は残る）。
    /// - 見ていたページの位置（applyPages が保つ）と拡大率はそのまま。
    private func applyOutsideChange(_ fresh: StudyDocument) {
        let diff = RemoteDocumentDiff.compute(old: document, new: fresh)
        guard !diff.isEmpty else { return }
        let decision = RemoteUndoPolicy.decide(diff, touched: remoteUndo.touched,
                                               hasPageOperations: remoteUndo.hasPageOperations)
        remoteUndo.prune(decision, in: inkUndoManager, pageOperationTarget: self)
        // 絵を作り直さないページは、変わった部品だけを今の絵に当てる（下の applyPages は同じ絵を使い続ける）。
        var freshPages: [String: StudyPage] = [:]
        for page in fresh.pages where freshPages[page.id] == nil { freshPages[page.id] = page }
        for change in diff.pages where !change.needsRebuild {
            guard let page = freshPages[change.pageID],
                  let view = pageViews.first(where: { $0.pageID == change.pageID }) else { continue }
            if !change.imageNotes.isEmpty { view.setImageNotes(page.imageNotes) }
            if !change.stickers.isEmpty { view.setStickers(page.stickers) }
            if !change.textNotes.isEmpty { view.setTextNotes(page.textNotes) }
        }
        let before = pageViews
        document.title = fresh.title
        document.subject = fresh.subject
        title = fresh.title
        applyPages(fresh.pages, extra: fresh.extra, focus: nil)
        // 作り直した・外した絵の線の履歴は、もう画面の線と合わないので外し、絵も取っておかない
        // （古い中身の絵を、元に戻すで使い直さないように）。
        for old in before where !pageViews.contains(where: { $0 === old }) {
            inkUndoManager.removeAllActions(withTarget: old)
            for canvas in old.inkCanvases.values {
                inkUndoManager.removeAllActions(withTarget: canvas)
            }
            if retiredPageViews[old.pageID] === old { retiredPageViews[old.pageID] = nil }
        }
        updateUndoButtons()
        toc.documentDidChange(currentIndex: currentPageIndex)
    }

    // MARK: AI

    private func showAIChat() {
        endTextEditing()
        syncAfterUndoOrRedo()
        present(NoteAI.makeChat(host: self), animated: true)
    }

    /// AI の長押しの中身。聞く ／ 頼む・作る ／ 履歴とつなぐ先 の3つ（よく使う順。docs/DESIGN-RULES.md）。
    private func aiMenuElements() -> [UIMenuElement] {
        let pageIndex = currentPageIndex
        let ask: [UIMenuElement] = [
            UIAction(title: "AIに質問", image: UIImage(systemName: "bubble.left.and.text.bubble.right")) { [weak self] _ in
                self?.showAIChat()
            },
            UIAction(title: CircleAsk.title, subtitle: "囲んだところだけ聞く（⌘⇧A）", image: CircleAsk.menuImage) { [weak self] _ in
                self?.startCircleAsk()
            },
            UIAction(title: CircleRead.title, subtitle: "印刷も手書きも。コピー・検索に", image: CircleRead.menuImage) { [weak self] _ in
                self?.startCircleRead()
            },
        ]
        let work: [UIMenuElement] = [
            UIAction(title: "エージェントに頼む", subtitle: "ノート・カード・予定を代わりに作る（⌘J）", image: UIImage(systemName: "sparkles")) { [weak self] _ in
                self?.showAgent()
            },
            UIAction(title: "AIで書き換え", image: UIImage(systemName: "wand.and.stars")) { [weak self] _ in
                guard let self else { return }
                self.endTextEditing()
                self.present(NoteAI.makeChat(host: self, editMode: true), animated: true)
            },
            UIAction(title: "AIで学ぶ", image: UIImage(systemName: "graduationcap")) { [weak self] _ in
                self?.showAIStudy()
            },
            UIAction(title: "このページを翻訳", image: UIImage(systemName: "character.bubble")) { [weak self] _ in
                guard let self, let vc = NoteAI.makePageTranslation(host: self, pageIndex: pageIndex) else { return }
                self.present(vc, animated: true)
            },
        ]
        let manage: [UIMenuElement] = [
            UIAction(title: "エージェントの履歴", image: UIImage(systemName: "clock.arrow.circlepath")) { [weak self] _ in
                self?.present(NoteAgent.makeHistory(), animated: true)
            },
            UIAction(title: "エージェントの変更を戻す", subtitle: NoteAgent.lastUndoableRequest,
                     image: UIImage(systemName: "arrow.uturn.backward"),
                     attributes: NoteAgent.lastUndoableRequest == nil ? .disabled : []) { [weak self] _ in
                self?.undoLastAgentRun()
            },
            // 開くのは「つなぐ先」（AI だけの設定の画面ではない）なので、名前も記号も設定の「つなぐ先」に合わせる。
            UIAction(title: ConnectionsEntry.menuTitle, image: UIImage(systemName: ConnectionsEntry.symbolName)) { [weak self] _ in
                self?.present(NoteAI.makeSettings(), animated: true)
            },
        ]
        return [
            UIMenu(options: .displayInline, children: ask),
            UIMenu(options: .displayInline, children: work),
            UIMenu(options: .displayInline, children: manage),
        ]
    }

    private func showAIStudy() {
        endTextEditing()
        syncAfterUndoOrRedo()
        present(AIStudyViewController.make(context: makeAIStudyContext()), animated: true)
    }

    /// このノートの AI 問題（`aiQuizzes`・`aiWritten`）を解く。
    private func showAIQuizzes() {
        endTextEditing()
        syncAfterUndoOrRedo()
        present(AIQuizPracticeViewController.make(context: makeAIStudyContext()), animated: true)
    }

    /// AI の学習の画面にこのノートを渡す口。
    private func makeAIStudyContext() -> AIStudyContext {
        let transport = HomeServerAIStudyTransport()
        let imaging = AIStudyPageRenderer(
            imageDirectory: store.images.directory,
            pdfURL: store.pdfURL(noteID: document.id),
            pageMapURL: store.pageMapURL(noteID: document.id)
        )
        let context = AIStudyContext(
            service: AIStudyService(transport: transport, imaging: imaging),
            document: { [unowned self] in self.document },
            updateDocument: { [unowned self] change in
                change(&self.document)
                self.documentDidChange()
            },
            currentPageIndex: { [unowned self] in self.currentPageIndex },
            cardStore: AppServices.shared?.cards.store,
            classQuestions: ClassQuestionStore.shared,
            openSettings: { [weak self] in self?.present(NoteAI.makeSettings(), animated: true) }
        )
        return context
    }

    // MARK: その他のメニュー

    /// 「⋯」の中身。見出しはいつも同じ順（機能を探す ／ 覚える ／ 音声（録音・Podcast）／ 古典 ／ 書き込みの設定）。
    /// 覚える: ノートの単語帳・暗記マーカーをめくる・苦手だけ・AI問題を解く・苦手を書き出す。
    private func moreMenuElements(includeFinder: Bool = true) -> [UIMenuElement] {
        let pageID = mostVisiblePage()?.pageID
        let hasStickers = document.pages.contains { !$0.stickers.isEmpty }
        let aiQuizCount = AIQuizPractice.allItems(AIStudyRecords.quizBatches(document)).count
        let memorize: [UIMenuElement] = [
            UIAction(title: "ノートの単語帳", image: UIImage(systemName: "character.book.closed")) { [weak self] _ in
                guard let self else { return }
                self.present(VocabularyViewController.make(
                    document: self.document, currentPageID: pageID, cardLibrary: AppServices.shared?.cards,
                    textIndex: self.aiTextIndex,
                    onMarkSticker: { [weak self] pageID, rect in self?.addVocabularyMarker(pageID: pageID, rect: rect) }
                ) { [weak self] entries in
                    guard let self else { return }
                    NoteVocabulary.write(entries, into: &self.document)
                    self.documentDidChange()
                }, animated: true)
            },
            UIAction(title: "暗記マーカーをめくる", image: UIImage(systemName: "rectangle.on.rectangle"),
                     attributes: hasStickers ? [] : .disabled) { [weak self] _ in self?.startStickerQuiz(weakOnly: false) },
            UIAction(title: "苦手だけめくる", image: UIImage(systemName: "exclamationmark.triangle"),
                     attributes: hasStickers ? [] : .disabled) { [weak self] _ in self?.startStickerQuiz(weakOnly: true) },
            UIAction(title: "AI問題を解く", subtitle: aiQuizCount > 0 ? "\(aiQuizCount)問" : "AIで問題を作る",
                     image: UIImage(systemName: "checklist")) { [weak self] _ in self?.showAIQuizzes() },
            UIAction(title: "苦手を書き出す", image: UIImage(systemName: "square.and.arrow.up.on.square")) { [weak self] _ in
                self?.exportWeakPoints()
            },
            WeakHeatmap.menuAction(document: document),
        ]
        let recordingHere = NoteRecorder.shared.isRecording && NoteRecorder.shared.recordingDocID == document.id
        let recording: [UIMenuElement] = [
            UIAction(title: recordingHere ? "録音を止める" : "録音を始める",
                     image: UIImage(systemName: recordingHere ? "stop.circle" : "mic")) { [weak self] _ in
                self?.recordingItems?.toggleRecording()
            },
            UIAction(title: "録音の一覧", image: UIImage(systemName: "waveform")) { [weak self] _ in
                guard let self else { return }
                self.recordingItems?.showRecordings(sourceItem: self.moreItem)
            },
        ]
        // Podcast も音声なので、録音と同じまとまりに置く（区切りを増やさない）。
        let make: [UIMenuElement] = [
            UIAction(title: "Podcastにする", image: UIImage(systemName: "waveform.badge.mic")) { [weak self] _ in
                guard let self else { return }
                PodcastViewController.present(from: self, document: self.document, store: self.store, currentPage: self.currentPageIndex)
            },
        ]
        let kobun = KobunTools.menu(
            document: document, presenter: self, store: store,
            isBusy: nil,
            pasteImage: { [weak self] data in self?.insertImage(data: data) },
            pasteText: { [weak self] text in self?.pasteKobunText(text) },
            deleteStudyGuide: { [weak self] id in self?.deleteStudyGuide(id) }
        )
        var elements: [UIMenuElement] = isCompactWidth ? compactMenuElements() : []
        if !isCompactWidth, regularBarIsNarrow {
            elements.append(UIMenu(options: .displayInline, children: [
                UIMenu(title: "ページ", image: UIImage(systemName: "square.grid.2x2"), children: pageMenuElements()),
                UIMenu(title: "AI", image: UIImage(systemName: "sparkles"), children: aiMenuElements()),
            ]))
        }
        if !isCompactWidth, let pensMenu = hiddenPenMenu() {
            elements.append(UIMenu(options: .displayInline, children: [pensMenu]))
        }
        if includeFinder {
            elements.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "機能を探す…", subtitle: "名前で探して、そのまま使う（⌘K）", image: UIImage(systemName: "magnifyingglass.circle")) { [weak self] _ in
                    self?.showFeatureFinder()
                },
                // めくり方・プレゼンテーション・解き直し（「ページ」の長押しと同じ。機能を探すには「ページ」の側だけ出す）。
                UIMenu(title: "ページの表示", image: UIImage(systemName: "book.pages"), children: pageModes.menuElements()),
            ]))
        }
        elements += [
            UIMenu(title: "覚える", options: .displayInline, children: memorize),
            UIMenu(title: "音声", options: .displayInline, children: recording + make),
            UIMenu(options: .displayInline, children: [kobun]),
            UIMenu(options: .displayInline, children: [
                fingerDrawingMenu(),
                editorTools.fingerTapMenu(),
                editorTools.inkSettingsMenu(),
                UIAction(title: "Apple Pencil の設定", image: UIImage(systemName: "applepencil")) { [weak self] _ in
                    self?.present(PencilSettingsViewController.make(), animated: true)
                },
            ]),
        ]
        return elements
    }

    /// 「＋」の中身: 紙に足すもの。画像・書類 ／ 道具（定規・図形・レーザー…）／ 貼り付け の3つ（docs/DESIGN-RULES.md）。
    private func insertMenuElements() -> [UIMenuElement] {
        let ruler = UIAction(title: "定規", image: UIImage(systemName: "ruler"), state: isRulerOn ? .on : .off) { [weak self] _ in
            self?.toggleRuler()
        }
        let sticky = UIAction(title: "しまえる付箋", subtitle: "見出しをタップで、しまう・広げる",
                              image: UIImage(systemName: "note.text.badge.plus")) { [weak self] _ in
            self?.insertFoldingSticky()
        }
        return [
            UIMenu(options: .displayInline, children: [sticky]),
            UIMenu(title: "画像・書類", options: .displayInline,
                   children: imageMenu().children + EditorInsertExtras.menuElements(for: self)),
        ] + editorTools.insertMenuElements(leadingTools: [ruler])
    }

    /// 「ページ」の長押しの中身。移動 ／ このページ（回す・フリーボード・レイヤー）／ 表示（ナイト・めくり方・プレゼン…）
    /// の3つにまとめる（docs/DESIGN-RULES.md）。
    private func pageMenuElements() -> [UIMenuElement] {
        let move: [UIMenuElement] = [
            UIAction(title: "ページ一覧", image: UIImage(systemName: "square.grid.2x2")) { [weak self] _ in self?.showPageList() },
            UIAction(title: "目次", image: UIImage(systemName: "list.bullet.indent")) { [weak self] _ in self?.showToc() },
            UIAction(title: "ページへ移動…", image: UIImage(systemName: "arrow.right.doc.on.clipboard")) { [weak self] _ in
                self?.goToPageKeyPressed()
            },
        ]
        let thisPage = editorTools.pageActionElements() + Self.inlineChildren(pageBoards.menuElements())
        let display = editorTools.pageDisplayElements() + Self.inlineChildren(pageModes.menuElements())
        return [move, thisPage, display]
            .filter { !$0.isEmpty }
            .map { UIMenu(options: .displayInline, children: $0) }
    }

    /// 題名の無い inline のまとまりをほどいて、中身だけにする（まとまりを作り直すため）。
    private static func inlineChildren(_ elements: [UIMenuElement]) -> [UIMenuElement] {
        elements.flatMap { element -> [UIMenuElement] in
            if let menu = element as? UIMenu, menu.options.contains(.displayInline), menu.title.isEmpty {
                return menu.children
            }
            return [element]
        }
    }

    // MARK: 右の並び・機能を探す

    /// 右の並び。録音の印は録音している間だけ出す（止めたら「⋯ › 録音」から）。
    private func updateTrailingItems() {
        var groups: [UIBarButtonItemGroup] = []
        if NoteRecorder.shared.isRecording, let recordItem = recordingItems?.recordItem {
            groups.append(UIBarButtonItemGroup.fixedGroup(items: [recordItem]))
        }
        if let assignmentItem = assignmentBar.barItem() {
            groups.append(UIBarButtonItemGroup.fixedGroup(items: [assignmentItem]))
        }
        // 古典のノートでは「文法書のページを貼る」をすぐ押せる所に置く（今のアプリのツールバーと同じ）。
        if KobunTools.isClassical(document) {
            let refBook = KobunTools.refBookBarButtonItem(
                document: document, presenter: self, store: store,
                pasteImage: { [weak self] data in self?.insertImage(data: data) }
            )
            refBook.accessibilityIdentifier = "refBook"
            groups.append(UIBarButtonItemGroup.fixedGroup(items: [refBook]))
        }
        // タブと道具を隠す・出す（書くことだけに集中する）。
        let hidden = NoteTabsSettings.chromeHidden()
        let chrome = UIBarButtonItem(image: UIImage(systemName: hidden ? "eye" : "eye.slash"), primaryAction: UIAction { _ in
            NoteTabsSettings.setChromeHidden(!NoteTabsSettings.chromeHidden())
        })
        chrome.accessibilityLabel = hidden ? "タブと道具を出す" : "タブと道具を隠す"
        chrome.title = chrome.accessibilityLabel
        moreItem.title = "その他"
        if isCompactWidth {
            // 狭い画面: 検索・ページ・AI・タブと道具を隠す は「⋯」の上に入れる（compactMenuElements）。
            // 目のボタンもバーに置くと、iPhone では右の2つがまとめて名前のない「⋯」に畳まれていた（12/23 シミュレーター確認）。
            groups.append(UIBarButtonItemGroup.fixedGroup(items: [moreItem]))
        } else {
            groups.append(UIBarButtonItemGroup.fixedGroup(items: [chrome]))
            // アウトライン（目次としおり）は前のアプリのツールバーと同じく、すぐ押せる所に置く（12/22。今までは
            // ページ一覧の長押しのメニューの中だけで、見つからなかった）。
            let items = regularBarIsNarrow ? [searchItem, tocItem, moreItem]
                                           : [searchItem, tocItem, pageListItem, aiItem, moreItem]
            groups.append(UIBarButtonItemGroup.fixedGroup(items: items))
        }
        navigationItem.trailingItemGroups = groups
    }

    @objc private func recorderStateChanged() {
        updateTrailingItems()
    }

    @objc private func featureFinderKeyPressed() {
        showFeatureFinder()
    }

    /// この画面のボタンとメニューを全部集めて、名前で探せるようにする。
    private func showFeatureFinder() {
        endTextEditing()
        let barActions = [undoItem, redoItem, eraserItem, lassoItem, textItem, markerItem, revealItem, searchItem, pageListItem, aiItem]
            .compactMap(\.primaryAction)
        var entries = FeatureFinder.entries(from: barActions, place: ["上のバー"])
        entries += FeatureFinder.entries(from: insertMenuElements(), place: ["＋"])
        entries += FeatureFinder.entries(from: pageMenuElements(), place: ["ページ（長押し）"])
        entries += FeatureFinder.entries(from: aiMenuElements(), place: ["AI（長押し）"])
        entries += FeatureFinder.entries(from: moreMenuElements(includeFinder: false), place: ["⋯"])
        entries += FeatureFinder.entries(from: titleMenuExtras(), place: ["題名"])
        entries += FeatureFinder.entries(from: pageTemplateMenuElements(), place: ["ページを追加（長押し）"])
        FeatureFinder.present(from: self, entries: entries)
    }

    private func startStickerQuiz(weakOnly: Bool) {
        endTextEditing()
        syncAfterUndoOrRedo()
        store.flush()
        let onAnswer: (String, String, ReviewGrade) -> Void = { [weak self] pageID, stickerID, grade in
            guard let self else { return }
            NoteStickerReview.record(&self.document, pageID: pageID, stickerID: stickerID, grade: grade)
            if let page = self.document.pages.first(where: { $0.id == pageID }) {
                self.pageViews.first { $0.pageID == pageID }?.setStickers(page.stickers)
            }
            self.documentDidChange()
        }
        // すべて: 続きから・前回×だった付箋だけを選ぶシート（StickerQuizStart）。
        if !weakOnly, StickerQuizStart.present(from: self, sourceItem: moreItem, document: document, store: store,
                                               onAnswer: onAnswer, push: { [weak self] quiz in
                                                   self?.navigationController?.pushViewController(quiz, animated: true)
                                               }) {
            return
        }
        guard let quiz = StickerQuizViewController.forNote(document, weakOnly: weakOnly, store: store, onAnswer: onAnswer) else {
            let alert = UIAlertController(title: weakOnly ? "苦手な暗記マーカーはありません" : "暗記マーカーがありません",
                                          message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "閉じる", style: .default))
            present(alert, animated: true)
            return
        }
        navigationController?.pushViewController(quiz, animated: true)
    }

    private func exportWeakPoints() {
        endTextEditing()
        let title = document.title
        let subject = document.subject
        let pages = WeakPage.collect(document)
        let imageDirectory = store.images.directory
        let pdfDirectory = store.pdfDirectory
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("苦手の記録", isDirectory: true)
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                try? WeakPointExporter.export(title: title, subject: subject, pages: pages, cards: [],
                                              imageDirectory: imageDirectory, pdfDirectory: pdfDirectory, base: base)
            }.value
            guard let export = result ?? nil else {
                let alert = UIAlertController(title: "書き出す苦手がありません", message: "暗記マーカーで間違えた所があると、ここから書き出せます。", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "閉じる", style: .default))
                present(alert, animated: true)
                return
            }
            present(WeakPointExportViewController.make(export: export), animated: true)
        }
    }

    // MARK: 古典

    /// 文法の表を文字で貼る（いちばん広く見えているページの、見えている所の中心）。
    private func pasteKobunText(_ text: String) {
        guard let page = mostVisiblePage() else { return }
        let visible = pageContainer.convert(scrollView.bounds, from: scrollView)
        let shown = page.frame.intersection(visible)
        let center = shown.isNull ? CGPoint(x: page.frame.midX, y: page.frame.midY) : CGPoint(x: shown.midX, y: shown.midY)
        let k = page.imageSize.width / page.frame.width
        let size = page.imageSize
        let point = CGPoint(
            x: min(max((center.x - page.frame.minX) * k, 0), size.width),
            y: min(max((center.y - page.frame.minY) * k, 0), size.height)
        )
        guard let index = document.pages.firstIndex(where: { $0.id == page.pageID }) else { return }
        let note = KobunPaste.textNote(text: text, center: point, pageSize: size, fontSize: TextStyleSettings.sizePresets[1].size)
        let before = document.pages[index].textNotes
        changeTextNotes(pageID: page.pageID, from: before, to: before + [note])
    }

    private func deleteStudyGuide(_ id: String) {
        document = StudyGuide.removing(id, from: document)
        documentDidChange()
    }
}

// MARK: - AI の画面から（AI/NoteAI.swift）

extension NoteEditorViewController: NoteAIHost {
    var aiDocument: StudyDocument { document }
    var aiCurrentPageIndex: Int { currentPageIndex }
    var aiTextIndex: PageTextIndex? { textIndex }
    var aiImageRenderer: AIPageImageRenderer {
        AIPageImageRenderer(
            imageDirectory: store.images.directory,
            pdfURL: store.pdfURL(noteID: document.id),
            pageMapURL: store.pageMapURL(noteID: document.id)
        )
    }
    var aiImageDirectory: URL? { store.images.directory }

    func aiSaveChatHistory(_ messages: [AIChatMessage]) {
        document.chatHistory = messages
        documentDidChange()
    }

    func aiApplyDocumentChange(actionName: String, _ change: (inout StudyDocument) -> Void) {
        ActivityScope.by(.ai) { changePages(actionName: actionName) { change(&$0) } }
        if title != document.title { title = document.title }
    }

    /// 自動の名前づけが読む PDF（読み込んだプリントの元の PDF。無いノートもある）。
    var autoTitlePDFURL: URL { store.pdfURL(noteID: document.id) }

    /// 自動の名前づけに見せる1ページ目の絵（本棚のサムネイルと同じ描き方。最初にできた1枚だけ渡す）。
    func autoTitleFirstPageImage(_ completion: @escaping @MainActor @Sendable (UIImage?) -> Void) {
        guard !document.pages.isEmpty else { completion(nil); return }
        let renderer = LibraryController.sharedThumbnails(for: store)
        let once = AutoTitleOnce()
        renderer.render(document, fetchIfMissing: false) { image in
            guard once.take() else { return }
            completion(image)
        }
    }

    func aiRename(to title: String) {
        navigationItem(navigationItem, didEndRenamingWith: title)
    }

    func aiUndoLastEdit(actionName: String) -> Bool {
        guard inkUndoManager.canUndo, inkUndoManager.undoActionName == actionName else { return false }
        inkUndoManager.undo()
        syncAfterUndoOrRedo()
        return true
    }

    /// AI が作ったカードは、学びのたねと同じ束（chat-<ノートのid>）に入れる。
    func aiAddCards(_ cards: [AIChatCardDraft], document: StudyDocument) async throws -> Int {
        guard let store = AppServices.shared?.cards.store else {
            throw AIError.failed("単語帳を開けませんでした")
        }
        let drafts = cards.map { AICardDraft(front: $0.front, back: $0.back, point: $0.point, kind: $0.kind, choices: $0.choices) }
        let result = AICardDeck.add(drafts, noteID: document.id, noteTitle: document.title, subject: document.subject, to: store)
        return result.ids.count
    }
}

// MARK: - Apple Pencil を握ったときのパレット（PencilPalette/）
extension NoteEditorViewController: PencilPaletteHost {
    var pencilCurrentTool: PencilToolID {
        switch toolKind {
        case .pen:
            if let transientPen { .pen(transientPen.id) }
            else if pens.indices.contains(activePen) { .pen(pens[activePen].id) }
            else { .eraser }
        case .eraser: .eraser
        case .lasso: .lasso
        case .marker: .marker
        case .text: .text
        }
    }
    var pencilPens: [PencilPenItem] {
        pens.map { PencilPenItem(id: $0.id, name: $0.type.label, color: $0.color, symbolName: $0.type.symbolName) }
    }
    var pencilMarkerColor: Int { markerColor }
    func pencilSelectTool(_ tool: PencilToolID) {
        switch tool {
        case .pen(let id): if let index = penBox.index(ofPen: id) { selectPen(index) }
        case .eraser: selectEraser()
        case .lasso: selectLasso()
        case .marker: selectMarker()
        case .text: selectText()
        }
    }
    var pencilCanUndo: Bool { inkUndoManager.canUndo }
    var pencilCanRedo: Bool { inkUndoManager.canRedo }
    func pencilUndo() { undo() }
    func pencilRedo() { redo() }
    var pencilCanCircleAsk: Bool { true }
    func pencilStartCircleAsk() { startCircleAsk() }
    var pencilInkAttributes: PencilInkAttributes? {
        guard pens.indices.contains(activePen) else { return nil }
        let pen = pens[activePen]
        return PencilInkAttributes(size: pen.size, opacity: pen.opacity, hasOpacity: pen.type.hasOpacity,
                                   presetSizes: penBox.presets.sizes(for: pen.type), color: pen.color)
    }
    func pencilSetPenSize(_ size: Double) {
        penBox.updatePen(at: activePen) { $0.size = min(max(size, PenSettings.minSize), PenSettings.maxSize) }
    }
    func pencilSetPenOpacity(_ opacity: Double) {
        penBox.updatePen(at: activePen) { $0.opacity = min(max(opacity, PenSettings.minOpacity), 1) }
    }
    func pencilPaletteWillShow() { endTextEditing() }
}

// MARK: - エージェント（Agent/）
extension NoteEditorViewController {
    @objc fileprivate func agentKeyPressed() { showAgent() }

    fileprivate func showAgent() {
        endTextEditing()
        syncAfterUndoOrRedo()
        store.flushAndWait()
        let context = AgentContext(noteID: document.id, pageIndex: currentPageIndex, selectedText: nil,
                                   prepare: { [weak self] in self?.store.flushAndWait() })
        present(NoteAgent.make(context: context), animated: true)
    }

    fileprivate func undoLastAgentRun() {
        endTextEditing()
        store.flushAndWait()
        do { _ = try NoteAgent.undoLast() } catch {
            let alert = UIAlertController(title: "元に戻せませんでした", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }
}

// MARK: - 囲んで質問（CircleAsk/）
extension NoteEditorViewController: CircleAskHost {
    @objc fileprivate func circleAskKeyPressed() { startCircleAsk() }

    func startCircleAsk() {
        pencilPalette.dismiss(animated: true)
        endTextEditing()
        syncAfterUndoOrRedo()
        // 「Siriではなく、このアプリのAIに聞きたい」（12/20）: 送り先が Siri になっていたら、一度だけ AI に戻す。
        let resetKey = "circleAsk.routeResetToNoteAI.v1"
        if !UserDefaults.standard.bool(forKey: resetKey) {
            UserDefaults.standard.set(true, forKey: resetKey)
            var preferences = AIAnswerPreferences.load()
            if preferences.circleAskRoute != .noteAI {
                preferences.circleAskRoute = .noteAI
                AIAnswerPreferences.save(preferences)
            }
        }
        CircleAsk.begin(in: view, host: self)
    }

    /// 囲んで文字を読む（印刷も手書きも）。読んだ文字はコピー・このノートで探す・全部のノートで探す（CircleAsk/CircleRead.swift）。
    func startCircleRead() {
        pencilPalette.dismiss(animated: true)
        endTextEditing()
        syncAfterUndoOrRedo()
        CircleRead.begin(in: view, host: self, onSearchNote: { [weak self] text in
            guard let self, !text.isEmpty else { return }
            self.searchQuery = text
            self.showSearch()
        }, onSearchAll: { [weak self] text in
            guard let self, let services = AppServices.shared else { return }
            AppNavigation.presentGlobalSearch(from: self, store: self.store, cards: services.cards,
                                              navigation: self.navigationController, query: text)
        })
    }

    var circleAskNoteID: String { document.id }
    var circleAskPresenter: UIViewController { self }

    func circleAskLocate(_ point: CGPoint, in view: UIView) -> CircleAskPageHit? {
        let slop = Self.pageGap * committedZoom + 24
        var best: (page: PageCanvasView, local: CGPoint, distance: CGFloat)?
        for pageView in pageViews where pageView.bounds.width > 0 {
            let local = pageView.convert(point, from: view)
            let b = pageView.bounds
            let distance = hypot(max(b.minX - local.x, 0, local.x - b.maxX), max(b.minY - local.y, 0, local.y - b.maxY))
            if distance <= slop, distance < (best?.distance ?? .greatestFiniteMagnitude) { best = (page: pageView, local: local, distance: distance) }
        }
        guard let best else { return nil }
        let k = best.page.bounds.width / best.page.imageSize.width
        guard k > 0 else { return nil }
        return CircleAskPageHit(pageID: best.page.pageID, point: CGPoint(x: best.local.x / k, y: best.local.y / k), pageSize: best.page.imageSize)
    }

    func circleAskPageSize(pageID: String) -> CGSize? {
        document.pages.first { $0.id == pageID }.map { CGSize(width: $0.imageWidth, height: $0.imageHeight) }
    }

    func circleAskPageImage(pageID: String, rect: CGRect, maxPixel: Int) async -> CircleAskImageBox? {
        guard let page = document.pages.first(where: { $0.id == pageID }) else { return nil }
        let renderer = CircleAskPageRenderer(imageDirectory: store.images.directory,
                                             pdfURL: store.pdfURL(noteID: document.id),
                                             pageMapURL: store.pageMapURL(noteID: document.id))
        return await renderer.image(page: page, rect: rect, maxPixel: maxPixel)
    }

    func circleAskTextInRect(pageID: String, rect: CGRect) -> String {
        guard let page = document.pages.first(where: { $0.id == pageID }) else { return "" }
        return CircleAskText.collect(page: page, rect: rect, layout: textIndex.cached(page))
    }

    func circleAskPageContext(pageID: String) -> CircleAskPageContext {
        let layout = document.pages.first(where: { $0.id == pageID }).flatMap { textIndex.cached($0) }
        return CircleAskText.pageContext(document: document, pageID: pageID, layout: layout)
    }

    func circleAskInsertTextBox(pageID: String, nextTo rect: CGRect, text: String) -> Bool {
        guard let page = document.pages.first(where: { $0.id == pageID }) else { return false }
        let size = CGSize(width: page.imageWidth, height: page.imageHeight)
        let fontSize = TextStyleSettings.sizePresets[0].size * page.imageWidth / StudyPage.blankWidth
        var note = TextNote(id: NoteID.make(), rect: CircleAskGeometry.textBoxRect(nextTo: rect, pageSize: size, fontSize: fontSize),
                            text: text, color: TextNote.defaultColor, fontSize: fontSize)
        note.boxStyle = 1
        note.editedAt = Int(Date().timeIntervalSince1970 * 1000)
        note = TextNoteDrawing.fitted(note)
        changeTextNotes(pageID: pageID, from: page.textNotes, to: page.textNotes + [note])
        return true
    }

    /// しまえる付箋を自分で貼る: 見えているページの真ん中あたりに置き、すぐ打てるようにする。
    /// 何も打たずに終えたら、付箋は残らない（テキストの箱と同じ）。
    func insertFoldingSticky() {
        guard let pageView = mostVisiblePage(),
              let page = document.pages.first(where: { $0.id == pageView.pageID }),
              pageView.bounds.width > 0, page.imageWidth > 0 else { return }
        endTextEditing()
        let k = pageView.bounds.width / CGFloat(page.imageWidth)
        let visible = pageContainer.convert(scrollView.bounds, from: scrollView)
        let shown = pageView.frame.intersection(visible)
        let centerInPage = shown.isNull
            ? CGPoint(x: pageView.bounds.midX, y: pageView.bounds.midY)
            : CGPoint(x: shown.midX - pageView.frame.minX, y: shown.midY - pageView.frame.minY)
        let size = CGSize(width: page.imageWidth, height: page.imageHeight)
        let fontSize = TextStyleSettings.sizePresets[0].size * page.imageWidth / StudyPage.blankWidth
        let width = min(size.width * 0.45, max(fontSize * 12, size.width * 0.3))
        let x = min(max(0, centerInPage.x / k - width / 2), max(0, size.width - width))
        let y = min(max(0, centerInPage.y / k - fontSize * 2), max(0, size.height - fontSize * 4))
        let note = TextNote.foldingSticky(rect: CGRect(x: x, y: y, width: width, height: fontSize * 2),
                                          title: "", text: "", fontSize: fontSize, folded: false)
        changeTextNotes(pageID: page.id, from: page.textNotes, to: page.textNotes + [note])
        pageView.beginEditingTextNote(note.id)
    }

    func circleAskInsertFoldingSticky(pageID: String, nextTo rect: CGRect, title: String, text: String) -> Bool {
        guard let page = document.pages.first(where: { $0.id == pageID }) else { return false }
        let size = CGSize(width: page.imageWidth, height: page.imageHeight)
        let fontSize = TextStyleSettings.sizePresets[0].size * page.imageWidth / StudyPage.blankWidth
        let frame = CircleAskGeometry.textBoxRect(nextTo: rect, pageSize: size, fontSize: fontSize)
        let note = TextNote.foldingSticky(rect: frame, title: title, text: text, fontSize: fontSize, folded: true)
        changeTextNotes(pageID: pageID, from: page.textNotes, to: page.textNotes + [note])
        return true
    }

    func circleAskAddCard(front: String, back: String, pageID: String) async throws {
        guard let store = AppServices.shared?.cards.store else { throw AIError.failed("単語帳を開けませんでした") }
        let result = AICardDeck.add([AICardDraft(front: front, back: back)], noteID: document.id,
                                    noteTitle: document.title, subject: document.subject, to: store)
        if result.ids.isEmpty { throw AIError.failed("同じ表のカードがもうあります") }
    }
}

// MARK: - Apple標準の道具パレット（握ったときのフリーボードと同じ弧。PencilPalette/SystemToolPicker.swift）
extension NoteEditorViewController: SystemToolPickerHost {
    /// 設定（握ったときの動き）と iPad の版に合わせて、Apple標準のパレットか自前のパレットかを決める。
    fileprivate func applyPencilMode() {
        // 握る Apple Pencil の無い iPhone・Mac では、Apple標準のパレットをつながない。
        let useSystem = SystemToolPickerBridge.isSupported && PencilPaletteSettings.load().squeeze == .freeform
            && DevicePlatform.kind == .pad
        if useSystem {
            pencilInteraction?.delegate = tapOnlyPencilDelegate
            pencilPalette.dismiss(animated: false)
            if view.window != nil { systemPicker.activate() }
        } else {
            pencilInteraction?.delegate = self
            systemPicker.deactivate()
        }
    }

    @objc fileprivate func pencilSettingsChanged() { applyPencilMode() }

    /// 弧やキーボードから元に戻した・やり直した時も、見えているページの線を読み直す。
    @objc fileprivate func inkUndoManagerDidUndoOrRedo() { syncAfterUndoOrRedo() }

    var systemPickerResponder: UIResponder { self }
    var systemPickerPens: [PenSettings] { pens }
    var systemPickerTransientPen: PenSettings? { transientPen }
    var systemPickerEraser: EraserSettings { penBox.eraser }
    var systemPickerPageWidth: Double { mostVisiblePage().map { Double($0.imageSize.width) } ?? StudyPage.blankWidth }
    var systemPickerRulerOn: Bool { isRulerOn }

    func systemPickerSelectPen(id: String) {
        if let index = penBox.index(ofPen: id) { selectPen(index) }
    }

    func systemPickerUse(transientPen pen: PenSettings) {
        transientPen = pen
        toolKind = .pen
        refreshTool()
    }

    func systemPickerUpdatePen(id: String, color: Int, opacity: Double?, size: Double) {
        guard let index = penBox.index(ofPen: id) else { return }
        penBox.updatePen(at: index) { pen in
            pen.color = color
            if let opacity { pen.opacity = opacity }
            pen.size = size
        }
    }

    func systemPickerSelectEraser(type: EraserType?) {
        if let type, type != penBox.eraser.type {
            penBox.updateEraser { $0.type = type }
        }
        selectEraser()
    }

    func systemPickerSelectLasso() { selectLasso() }

    func systemPickerSetRuler(_ on: Bool) {
        guard isRulerOn != on else { return }
        toggleRuler()
    }

    func systemPickerCircleAsk() { startCircleAsk() }
    var systemPickerMarkerColor: Int { markerColor }
    func systemPickerSelectMarker() { selectMarker() }
    func systemPickerInsertFoldingSticky() { insertFoldingSticky() }
}

// MARK: - 別のウインドウ（iPad の複数ウインドウ）

extension NoteEditorViewController {
    /// 開いた時に、共通の版に登録する。別のウインドウが先に開いていれば、その最新の版から始める。
    private func startOpenNoteSession() {
        guard openSession == nil else { return }
        let session = OpenNoteSession(document: document)
        session.onOtherWindowChange = { [weak self] in self?.adoptOtherWindowEdit() }
        openSession = session
        document = session.document
    }

    /// 別のウインドウが同じノートを書いた: 最新の版を読み直す（元に戻す履歴は捨てる）。
    private func adoptOtherWindowEdit() {
        guard !noteWasDeleted, isViewLoaded else { return }
        // 秘書の変更と合わさった時は、ペンを離してから、変わった所だけを当てる。
        if openSession?.isBehindOutside == true {
            reloadAfterOutsideChange(fromSync: false)
            return
        }
        // 書きかけの文字は、先にこの画面の変更として確定する（合わせてから読み直す）。
        endTextEditing()
        guard let latest = openSession?.adoptLatest() else { return }
        applyingOtherWindowEdit = true
        defer { applyingOtherWindowEdit = false }
        replaceDocument(with: latest)
        // replaceDocument が入れ替えない項目も、最新の版にそろえる。
        document.group = latest.group
        document.syncEnabled = latest.syncEnabled
        document.createdAt = latest.createdAt
        document.updatedAt = latest.updatedAt
    }

    /// 別のウインドウ・同期などでこのノートが消された: 保存をやめて、この画面を閉じる。
    @objc private func noteWasDeletedElsewhere(_ notification: Notification) {
        guard (notification.userInfo?["noteID"] as? String) == document.id, !noteWasDeleted else { return }
        noteWasDeleted = true
        openSession?.close()
        OpenNoteRegistry.shared.forget(document.id)
        if presentedViewController != nil { dismiss(animated: false) }
        guard let navigation = navigationController,
              let index = navigation.viewControllers.firstIndex(of: self), index > 0 else { return }
        navigation.setViewControllers(Array(navigation.viewControllers.prefix(index)), animated: true)
    }

    /// ウインドウが裏へ回る時: 書きかけの文字を確定して、保存の予定に入れる。
    func commitPendingEdits() {
        guard isViewLoaded else { return }
        // 右半分に並べたもう1つの画面も（同じノートなら、見ていたページはこの画面のものを残す）。
        pageModes.commitReadAlongEdits()
        endTextEditing()
        rememberCurrentPage()
    }

    /// 前に見ていたページへ移す（LastPageMemory。1ページ目・覚えていない時は動かさない）。
    fileprivate func restoreLastPage() {
        guard !startPageChosen, !noteWasDeleted else { return }
        startPageChosen = true
        // 前に見ていた大きさ（拡大率）に戻してから、ページへ移る。
        if let zoom = NoteZoomMemory.zoom(for: document.id), abs(zoom - committedZoom) > 0.01, scrollView.zoomScale == 1 {
            committedZoom = min(max(zoom, Self.minZoom), Self.maxZoom)
            relayoutPages()
        }
        guard let index = LastPageMemory.startIndex(
            pageIDs: document.pages.map(\.id),
            remembered: LastPageMemory.pageID(for: document.id)
        ) else { return }
        scrollToPage(at: index, animated: false)
        updatePageSubtitle(PageNumberText.of(index, total: max(pageViews.count, 1)))
    }

    /// 今見ているページを覚える（閉じる時・裏へ回る時）。
    fileprivate func rememberCurrentPage() {
        guard isViewLoaded, !noteWasDeleted, !document.pages.isEmpty else { return }
        let index = currentPageIndex
        guard document.pages.indices.contains(index) else { return }
        LastPageMemory.save(noteID: document.id, pageID: document.pages[index].id, isFirstPage: index == 0)
        NoteZoomMemory.save(noteID: document.id, zoom: committedZoom)
    }
}

// MARK: - iPhone・Mac（狭い画面の道具・指で描く。決まりは Platform/CompactLayout.swift）

extension NoteEditorViewController {
    /// 横が狭いか（iPhone・Slide Over・狭い Split View）。
    fileprivate var isCompactWidth: Bool { traitCollection.horizontalSizeClass == .compact }

    /// 道具の並べ方を幅に合わせる。広い時は今までどおりナビゲーションバーの真ん中に、
    /// 狭い時は書く道具を下のツールバーへ移し、右の検索・ページ・AI は「⋯」の上に入れる。
    /// 真ん中の道具の並び・ペンの本数は、ツールバーのカスタマイズ（EditorTools/EditorToolbarLayout.swift）に従う。
    func applyBarLayout() {
        let layout = EditorToolbarLayout.load()
        let shownPens = layout.visiblePenCount(total: penItems.count)
        // 並びの順に、道具のボタンを並べる（ペンは本数ぶん）。
        func row(_ ids: [EditorToolbarItemID], pens: Int) -> [UIBarButtonItem] {
            ids.flatMap { id -> [UIBarButtonItem] in
                switch id {
                case .pens: Array(penItems.prefix(pens))
                case .eraser: [eraserItem]
                case .lasso: [lassoItem, circleAskItem]
                case .text: [textItem]
                case .marker: [markerItem]
                case .reveal: [revealItem]
                case .ruler: [rulerItem]
                case .image: [imageItem]
                case .shape, .laser, .question, .select: id.overlayTool.map { [editorTools.barItem(for: $0)] } ?? []
                }
            }
        }
        if isCompactWidth {
            navigationItem.centerItemGroups = []
            // 見せる・隠すは、狭い画面では「⋯」の上に入れる。
            let compactIDs = layout.items.filter { $0 != .reveal }
            let fixedTools = row(compactIDs, pens: 0).count + 1
            compactToolbarWidth = view.bounds.width
            compactPenCount = min(shownPens, EditorCompactToolbar.visiblePenCount(
                totalPens: penItems.count, fixedTools: fixedTools, width: view.bounds.width
            ))
            let items = row(compactIDs, pens: compactPenCount) + [insertItem]
            setToolbarItems(NoteTabsSettings.chromeHidden() ? nil
                            : EditorCompactToolbar.spaced(items) { UIBarButtonItem.flexibleSpace() }, animated: false)
        } else {
            compactToolbarWidth = 0
            setToolbarItems(nil, animated: false)
            // 幅が足りない時（iPad の縦など）は、右の並びを短くし、真ん中に入るだけのペンを出す。
            // 入りきらないペンは「⋯ › ペン」から選ぶ（hiddenPenMenu）。道具がバーの「»」に隠れないようにするため。
            let width = view.bounds.width
            regularBarIsNarrow = width < 1180
            let shownIDs = layout.items.filter { $0 != .pens || shownPens > 0 }
            let groupedIDs = EditorToolbarLayout.groups(of: shownIDs)
            let otherCount = groupedIDs.map { row($0, pens: 0).count }.reduce(0, +) + 1
            let trailingCount = (regularBarIsNarrow ? 4 : 6) + (KobunTools.isClassical(document) ? 1 : 0)
            let pens = width > 0
                ? Self.toolRowPenCount(totalPens: shownPens, otherItems: otherCount, groups: groupedIDs.count + 1,
                                       width: width - CGFloat(2 + trailingCount) * 52 - 120)
                : shownPens
            compactPenCount = pens
            toolRowLaidOutWidth = width
            let rows = groupedIDs
                .map { row($0, pens: pens) }
                .filter { !$0.isEmpty } + [[insertItem]]
            // 入りきらずにバーの「»」へ回った時も、アイコンだけでなく名前が出るようにする。
            for item in rows.joined() where item.title == nil && item.image != nil {
                item.title = item.accessibilityLabel
            }
            if NoteTabsSettings.chromeHidden() {
                // タブと道具を隠すモード: 道具は出さない（右上の目のボタンで戻す）。
                navigationItem.centerItemGroups = []
                toolRow.isHidden = true
            } else {
                // 道具はバーの真ん中に1列で並べる（タブが上の時も。前のアプリと同じく、タブの段の下はバー1段だけ）。
                // 幅が足りない時は、バーが入りきらない道具を右の「»」にまとめる。
                toolRow.isHidden = true
                navigationItem.centerItemGroups = rows.map { UIBarButtonItemGroup.fixedGroup(items: $0) }
            }
        }
        if isCompactWidth { toolRow.isHidden = true }
        updateTrailingItems()
        if view.window != nil, navigationController?.topViewController === self {
            navigationController?.setToolbarHidden(!isCompactWidth || NoteTabsSettings.chromeHidden(), animated: false)
        }
    }

    /// 道具の段に入るペンの数。ボタン1つ 56pt・まとまりの間 18pt・左右の余白 48pt のめやすで、
    /// ペン以外の道具は必ず出し、残りにペンを詰める（ペンが1本以上あれば1本は出す）。
    nonisolated static func toolRowPenCount(totalPens: Int, otherItems: Int, groups: Int, width: CGFloat) -> Int {
        guard totalPens > 0 else { return 0 }
        let slot: CGFloat = 56
        let usable = max(width, 320) - 48 - CGFloat(max(groups - 1, 0)) * 18
        let slots = Int((usable / slot).rounded(.down)) - otherItems
        return min(totalPens, max(1, slots))
    }

    /// タブをいちばん上に置く時の、道具の段（ナビゲーションバーのすぐ下）。
    fileprivate func installToolRowIfNeeded() {
        guard toolRow.superview == nil else { return }
        toolRow.translatesAutoresizingMaskIntoConstraints = false
        toolRow.isHidden = true
        let appearance = UIToolbarAppearance()
        appearance.configureWithDefaultBackground()
        toolRow.standardAppearance = appearance
        toolRow.scrollEdgeAppearance = appearance
        view.addSubview(toolRow)
        NSLayoutConstraint.activate([
            toolRow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolRow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolRow.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            toolRow.heightAnchor.constraint(equalToConstant: NoteTabStripView.height),
        ])
    }

    /// 狭い画面で「⋯」の上に足すもの: バーに出しきれない検索・ページ・AI・見せる隠す・下に入らなかったペン。
    fileprivate func compactMenuElements() -> [UIMenuElement] {
        var tools: [UIMenuElement] = [
            UIAction(title: "ノート内を検索", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
                self?.showSearch()
            },
            UIAction(title: "アウトライン", image: UIImage(systemName: "list.bullet.indent")) { [weak self] _ in self?.showToc() },
            UIMenu(title: "ページ", image: UIImage(systemName: "square.grid.2x2"), children: pageMenuElements()),
            UIMenu(title: "AI", image: UIImage(systemName: "sparkles"), children: aiMenuElements()),
            UIAction(title: NoteTabsSettings.chromeHidden() ? "タブと道具を出す" : "タブと道具を隠す",
                     image: UIImage(systemName: NoteTabsSettings.chromeHidden() ? "eye" : "eye.slash")) { _ in
                NoteTabsSettings.setChromeHidden(!NoteTabsSettings.chromeHidden())
            },
            UIAction(title: "暗記マーカーを見せる・隠す", image: revealItem.image,
                     attributes: revealItem.isEnabled ? [] : .disabled) { [weak self] _ in
                self?.toggleStickersOnMostVisiblePage()
            },
        ]
        if let pensMenu = hiddenPenMenu() { tools.append(pensMenu) }
        return [UIMenu(options: .displayInline, children: tools)]
    }

    /// バーに出しきれない・出さないことにしたペンがある時の「⋯ › ペン」。
    fileprivate func hiddenPenMenu() -> UIMenu? {
        guard compactPenCount < pens.count else { return nil }
        let penActions: [UIMenuElement] = pens.indices.map { index in
            UIAction(title: "ペン\(index + 1)", image: UIImage(systemName: pens[index].type.symbolName),
                     state: toolKind == .pen && activePen == index ? .on : .off) { [weak self] _ in
                self?.selectPen(index)
            }
        }
        return UIMenu(title: "ペン", image: UIImage(systemName: "pencil.tip"), children: penActions)
    }

    /// 「⋯」の「指で描く」（Mac では「マウス・トラックパッドで描く」）。自動・オン・オフ。
    fileprivate func fingerDrawingMenu() -> UIMenu {
        let kind = DevicePlatform.kind
        let current = FingerDrawingSettings.load()
        let actions: [UIMenuElement] = FingerDrawingMode.allCases.map { mode in
            UIAction(title: FingerDrawingSettings.label(for: mode), state: mode == current ? .on : .off) { _ in
                FingerDrawingSettings.save(mode)
            }
        }
        return UIMenu(title: FingerDrawingSettings.title(on: kind),
                      image: UIImage(systemName: kind == .mac ? "computermouse" : "hand.draw"),
                      children: actions)
    }

    /// 指（Mac ではマウス）で描くかを、ページとスクロールに当てる。
    /// 描く時は、iPhone・iPad は指1本で描いて2本でスクロール、Mac はマウスで描いてトラックパッド・ホイールでスクロール。
    fileprivate func applyFingerDrawing() {
        let testing = Self.fingerInkForTesting
        fingerDrawingOn = testing || FingerDrawingSettings.allowsFinger
        let plan = InkScrollPlan.make(fingerDraws: fingerDrawingOn, kind: DevicePlatform.kind, testing: testing)
        scrollView.isScrollEnabled = plan.isScrollEnabled
        scrollView.panGestureRecognizer.allowedTouchTypes = plan.panTouchTypes.map { NSNumber(value: $0.rawValue) }
        scrollView.panGestureRecognizer.minimumNumberOfTouches = plan.minimumTouches
        for page in pageViews { page.acceptsFingerInk = fingerDrawingOn }
        for page in retiredPageViews.values { page.acceptsFingerInk = fingerDrawingOn }
    }

    @objc fileprivate func fingerDrawingSettingChanged() { applyFingerDrawing() }
}
