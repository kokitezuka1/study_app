import PencilKit
import UIKit
#if !targetEnvironment(macCatalyst)
@preconcurrency import VisionKit
#endif

// ペンの設定（PenSettings）は Pens/PenSettings.swift。

/// いまの道具。
enum InkTool: Equatable, Sendable {
    case pen(PenSettings)
    case eraser
    /// 投げ縄（囲んだ線を選んで、動かす・コピー・削除。PencilKit の標準の操作）。
    case lasso
    /// 暗記マーカー（ペンでなぞると、その色の帯の付箋になる。線は描かない）。
    case marker(color: Int)
    /// テキスト（タップした所に箱を作って打つ。箱をタップすると打ち直す）。
    case text
    /// 道具の面が受け持つ道具（レーザーペン・図形・あとで質問・囲んで選ぶ。EditorTools/）。キャンバスは触れない。
    case overlay
}

@MainActor
protocol PageCanvasDelegate: AnyObject {
    /// 何も無い所を指で長押しした（前のアプリと同じく、そこの文字を選ぶ）。point はページの画像座標、viewPoint はこの view の座標。
    func pageCanvas(_ page: PageCanvasView, didLongPressTextAt point: CGPoint, viewPoint: CGPoint)
    /// 線が変わった時（書き終わった時、消しゴムの操作が終わった時、元に戻す・やり直した時）に呼ぶ。
    func pageCanvas(_ page: PageCanvasView, didChangeStrokes strokes: [Stroke])
    /// 画像が変わった時（動かした・大きさを変えた・消した・前後を変えた・貼った）に呼ぶ。
    /// before は変わる前。変わった後の値は page.imageNotes。
    func pageCanvas(_ page: PageCanvasView, didChangeImagesFrom before: [ImageNote])
    /// 画像を選んだ時（ほかのページの選択は外してほしい）。
    func pageCanvasDidSelectImage(_ page: PageCanvasView)
    /// 暗記マーカーの付箋が変わった時（作った・消した・色を変えた・前後）。before は変わる前。
    func pageCanvas(_ page: PageCanvasView, didChangeStickersFrom before: [MarkerSticker])
    /// 付箋をタップして、中身を見せる／隠すを切り替える時（見せている集合は editor が持つ）。
    func pageCanvas(_ page: PageCanvasView, didToggleRevealOf stickerID: String)
    /// 付箋を選んだ時（ほかのページの選択は外してほしい）。
    func pageCanvasDidSelectSticker(_ page: PageCanvasView)
    /// テキストボックスが変わった時（作った・打った・動かした・幅・見た目・消した）。before は変わる前。
    func pageCanvas(_ page: PageCanvasView, didChangeTextNotesFrom before: [TextNote])
    /// テキストボックスを選んだ・打ち始めた時（ほかのページの選択は外してほしい）。
    func pageCanvasDidSelectTextNote(_ page: PageCanvasView)
}

extension PageCanvasDelegate {
    func pageCanvas(_ page: PageCanvasView, didLongPressTextAt point: CGPoint, viewPoint: CGPoint) {}
}

/// PencilKit の描く面。元に戻す履歴は、ノート全体で1つの UndoManager を共有する
/// （ページをまたいで、描いた順に戻れるように）。
final class InkCanvasView: PKCanvasView {
    var sharedUndoManager: UndoManager?

    override var undoManager: UndoManager? {
        sharedUndoManager ?? super.undoManager
    }
}

/// 指のドラッグ。どこから始まったか（始めの点）を覚えておき、画像をつかんだかを判断する。
final class ImagePanGestureRecognizer: UIPanGestureRecognizer {
    private(set) var startLocation: CGPoint = .zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        if let touch = touches.first, let view {
            startLocation = touch.location(in: view)
        }
    }
}

/// 画像の読み込みで、CGImage / UIImage を裏から表に運ぶための箱。
private struct LoadedImage: @unchecked Sendable {
    let image: UIImage
}

/// 1ページ分の枠。線は PencilKit のキャンバス（InkCanvasView）に描かせる。
///
/// - キャンバスは、そのページが画面に見えている間だけ載せる（見えないページは作らない）。
/// - 元に戻す／やり直しの対象になったページは、キャンバスを捨てない（PencilKit の履歴の指す先を消さないため）。
///   見えなくなったら画面から下ろすだけにして（parked）、描く面の分のメモリを返す。履歴が空になれば捨てる。
/// - 線の正は、キャンバスの線（PKDrawing）を Stroke に直したもの。変わったら delegate に知らせる。
/// - 画像は線の下に置く（線は画像の上に描ける）。画像の操作（選ぶ・動かす・大きさ・長押しメニュー）は指だけ。
///   画像を選んだ時だけ、角とドラッグで動かせる。ペンシルで描く線は、いつも通りキャンバスへ行く。
@MainActor
final class PageCanvasView: UIView, PKCanvasViewDelegate {
    /// 画像の角をつかめる半径（画面の pt）。
    static let cornerGrabRadius: CGFloat = 28
    /// 画像の大きさの最小（画像座標）。
    static let minImageWidth: CGFloat = 24

    /// 暗記マーカーの帯の太さ（ページの幅に対する割合。Dart の markerStickerWidth と同じ 0.022）。
    static let markerWidthRatio: Double = 0.022
    /// 帯を作るのに要る、画面上の最短の長さ（pt）。これより短いなぞりは帯にしない（Dart と同じ）。
    static let minMarkerLength: CGFloat = 6
    /// 付箋の上で指がどれだけ近ければ触れたとみなすか（pt）。
    static let stickerTouchSlop: CGFloat = 6

    let pageID: String
    let imageSize: CGSize
    private(set) var strokes: [Stroke]
    var tool: InkTool {
        didSet {
            canvas?.tool = makePKTool()
            // 暗記マーカーのときは、ペンシルをキャンバスに渡さない（帯は下の指とペンシルの動きで作る）。
            // ロックしたレイヤー・書くレイヤー以外のキャンバスも触れない（PageCanvasView+Board.swift）。
            updateCanvasInteraction()
            if !isTextTool { textLayer.endEditing() }
        }
    }
    var isTextTool: Bool {
        if case .text = tool { return true }
        return false
    }
    /// 次に作るテキストボックスの見た目（editor が持つ値を受け取る）。
    var textStyle = TextStyleSettings()
    /// テキストボックスの層（線の上、付箋の下）。
    let textLayer = TextNotesView()
    var textNotes: [TextNote] { textLayer.notes }
    /// テキストの道具で、タップ（指とペンシル）した所に箱を作る・打ち直す。
    private(set) var textTapGesture: UITapGestureRecognizer!
    private var plainTapGesture: UITapGestureRecognizer!
    /// 指のドラッグがテキストボックスを動かしているか（画像ではなく）。
    private var isDraggingText = false
    var isMarkerTool: Bool {
        if case .marker = tool { return true }
        return false
    }
    /// 定規（PencilKit の isRulerActive）。載せるキャンバスにも、載せた後の切り替えにも効く。
    var isRulerOn = false {
        didSet { canvas?.isRulerActive = isRulerOn }
    }
    /// 指（Mac ではマウス）の動きも描く。iPhone・Mac と「指で描く」の設定、UI テストの -UITestFingerInk で true にする。
    /// 暗記マーカーのなぞりも、指で受けるようにする。載せているキャンバスにもすぐ当てる。
    var acceptsFingerInk = false {
        didSet {
            let types: [UITouch.TouchType] = acceptsFingerInk ? [.pencil, .direct] : [.pencil]
            markerGesture?.allowedTouchTypes = types.map { NSNumber(value: $0.rawValue) }
            shapeSnapper?.setAcceptsFinger(acceptsFingerInk)
            for canvas in inkCanvases.values {
                canvas.drawingPolicy = acceptsFingerInk ? .anyInput : .pencilOnly
            }
        }
    }
    /// 消しゴムの種類と大きさ（editor が持つ値を受け取る）。
    var eraserSettings = EraserSettings() {
        didSet {
            if case .eraser = tool { canvas?.tool = makePKTool() }
        }
    }
    /// 消しゴムで消し終えた時（「自動で選択解除」がオンのときだけ呼ぶ）。
    var onEraserFinished: (() -> Void)?
    /// 描いて止めると図形に直す（Pens/StrokeSnapper.swift）。
    private(set) var shapeSnapper: StrokeSnapper!
    /// 画像のファイルを置いてある場所（読み込みに使う）。
    var imageStore: ImageStore? {
        // 作った後で渡されるので、渡された時に、まだ読んでいない画像を読む（init の時は読めない）。
        didSet { syncImageViews() }
    }
    weak var delegate: PageCanvasDelegate?

    /// 元に戻す／やり直しの対象になったページ（元に戻す履歴が空になるまで、キャンバスを捨てない）。
    private(set) var isPinned = false
    /// 捨てられないキャンバスを、画面から下ろしている（見えないページ）。線の読み書き・元に戻すはそのまま効く。
    /// 次に見えた時（attachCanvas）に、もう一度載せる。
    private(set) var isParked = false
    /// 部分消しの途中で、線の読み直しを待っている（消し終わりにまとめて読む）。
    private var needsStrokeSync = false
    /// 待っている読み直しの、念のための読み直しを予定してあるか。
    private var strokeSyncScheduled = false
    /// いま書くレイヤーのキャンバス（ほかのレイヤーのキャンバスは触れない。PageCanvasView+Board.swift）。
    var canvas: InkCanvasView? { inkCanvases[layerSettings.activeInkLayerID] }
    /// 手書きのレイヤーごとのキャンバス（レイヤーの id → キャンバス）。載せている間だけある。
    /// 外から入れ替えない（attachCanvas・detachCanvas・adopt だけが変える）。
    var inkCanvases: [String: InkCanvasView] = [:]
    /// ページの外に広げた範囲（画像座標。広げていなければページそのもの。Model/PageBoard.swift）。
    /// 外から入れ替えない（configureBoardAndLayers・adopt を使う）。
    var boardRect: CGRect
    /// 無限フリーボードか（キャンバスに広がる分の余白を先に持たせる）。
    var isInfiniteBoard = false
    /// キャンバスが受け持つ範囲（画像座標）。キャンバスを載せている間は変えない（元に戻す履歴の線がこの座標で残るため）。
    var inkRegion: CGRect
    /// レイヤーの設定（Model/PageLayers.swift）。外から入れ替えない（configureBoardAndLayers・adopt を使う）。
    var layerSettings = PageLayerSettings()
    /// ページの外に広げた所の紙（ページの下に敷く）と、ページの縁の線。
    let boardBackdrop = UIView()
    let paperOutline = UIView()
    /// キャンバスの中の座標 ＝ ページの画像の座標 × inkScale（載せた時の画面の大きさ ÷ 画像の大きさ）。
    ///
    /// PencilKit は zoomScale が 1 より小さいと線を粗く描く（拡大した画面は Notes と同じくきれい）。
    /// 画像の座標のまま縮小して見せると、ページ全体を見ている時の線がぼやけるので、
    /// 線を画面の大きさに近い座標で持たせ、zoomScale が 1 前後になるようにする。保存の線は画像の座標のまま。
    /// 元に戻す履歴の線がこの座標で残るので、キャンバスを載せている間は変えない。
    private(set) var inkScale: CGFloat = 1
    var isAttached: Bool { !inkCanvases.isEmpty }
    /// ペンシルで描いている・消している最中か（フリーボードを広げるのを待つ）。
    var isDrawing: Bool { isUsingTool }
    /// 解き直し（自分の書き込みを隠す。Editor/PageModeController.swift）。線・貼った画像・テキスト・暗記マーカーを隠し、
    /// 背景（プリント・PDF）だけを見せる。隠している間はページに触れても何もしない（スクロール・拡大・レーザーは外側が受ける）。
    var hidesOwnWriting = false {
        didSet {
            guard hidesOwnWriting != oldValue else { return }
            // 隠す・見せるは、レイヤーの表示と合わせて決める（PageCanvasView+Board.swift）。
            applyLayerVisibility()
            isUserInteractionEnabled = !hidesOwnWriting
        }
    }

    private(set) var imageNotes: [ImageNote]
    private(set) var selectedImageID: String?
    /// 画像の移動・大きさ変えの途中（終わったら1回の変更として知らせる）。
    private var imageDrag: ImageDrag?

    /// 暗記マーカーの付箋（後ろほど前面）。
    private(set) var stickers: [MarkerSticker]
    /// 中身を見せている付箋（editor が持つ集合の写し）。
    private(set) var revealedStickerIDs: Set<String> = []
    private(set) var selectedStickerID: String?
    /// 付箋の層（線の上。触れない）。帯・四角形の見た目、選んだ付箋の光、なぞり途中の帯を載せる。
    let stickerLayer = UIView()
    private let selectionGlowLayer = CAShapeLayer()
    private let markerDraftLayer = CAShapeLayer()
    private var stickerShapes: [CAShapeLayer] = []
    /// 付箋ごとの触れる範囲（確かめ用の accessibility。見た目は CAShapeLayer）。
    private var stickerAccessibilityViews: [String: UIView] = [:]
    /// 暗記マーカーでなぞっている途中の点（画像座標）。
    private var markerDraft: [CGPoint]?
    /// いまのなぞりが四角（MarkerShapeMode.rectangle）か。なぞり始めに設定から決める。
    private var markerDraftIsRectangle = false
    /// 長押しのメニューが何の操作か（画像か付箋か）。
    private enum MenuTarget { case image, sticker, text }
    private var menuTarget: MenuTarget = .image
    /// 暗記マーカーのなぞり（ペンシルは線にならず、ここで帯になる）。
    private(set) var markerGesture: ImagePanGestureRecognizer!

    /// 画像を載せる層（線の下）。
    let imageLayer = UIView()
    /// PDF から作ったページの背景（一番下。画像・線・付箋はこの上）。
    let backgroundView = UIImageView()
    /// いま敷いている背景の細かさ（PDF の1点あたりのピクセル数）。背景が無ければ nil。
    private(set) var backgroundPixelsPerPoint: Double?
    /// いま敷いている背景の画像（テストで確かめる用）。
    var backgroundImage: CGImage? { backgroundView.image?.cgImage }
    /// ページとして見せる（支援技術・UI テスト用）。枠の中の一番下に置く。
    /// 枠そのものを accessibility の要素にすると、中の画像が見えなくなるので、ここに分けて持つ。
    private let pageAccessibility = UIView()
    private var imageViews: [String: UIImageView] = [:]
    /// 画像の見える部分に読んだ（読んでいる）画像のキー（切り抜きでキーが変わったら読み直す）。
    private var imageViewKeys: [String: String] = [:]
    /// 苦手ヒートマップ（付箋の下・線の上。触れない）。WeakHeatmap.isOn のときだけ出す。
    let heatmapView = WeakHeatmapView()
    /// 選んだ画像の枠と角（線の上。触れない）。
    private let selectionFrame = UIView()
    /// ノート内検索で当たった所の光（テキストボックスの上、付箋の下。触れない）。
    private let searchView = UIView()
    private let searchLayer = CAShapeLayer()
    private let searchCurrentLayer = CAShapeLayer()
    /// 光らせている枠（画像座標）。
    private(set) var searchHighlights: [CGRect] = []
    /// いま見ている一致（ほかより濃く出す）。
    private(set) var currentSearchHighlight: CGRect?

    /// 指で画像を動かす（ページの外側のスクロールより先に扱う。editor 側で require(toFail:) を張る）。
    private(set) var moveGesture: ImagePanGestureRecognizer!
    /// 暗記マーカー・画像・テキストの長押し（その物のメニューを出す）。
    private var itemPressGesture: UILongPressGestureRecognizer?
    private var textPressGesture: UILongPressGestureRecognizer?
    #if !targetEnvironment(macCatalyst)
    /// iOS 標準の文字の選択（下の extension）。
    fileprivate var liveText: ImageAnalysisInteraction?
    fileprivate var liveTextImage: CGImage?
    /// 自分で付けた手の認識（標準の選択が付けたものと分けるため）。
    fileprivate var ownGestures: Set<ObjectIdentifier> = []
    /// ペンを近づけている間は、標準の選択を止める。
    fileprivate var pencilHovering = false
    /// 読むたびに増やす（古い読み取りの結果を当てない）。
    fileprivate var liveTextToken = 0
    #endif
    private var editMenu: UIEditMenuInteraction?

    private var isUsingTool = false
    private let bridge = InkBridge()

    private struct ImageDrag {
        enum Mode {
            case move
            case resize(ImageGeometry.Corner)
        }
        let noteID: String
        let mode: Mode
        let before: [ImageNote]
        let startRect: CGRect
    }

    init(pageID: String, imageSize: CGSize, strokes: [Stroke], tool: InkTool, imageNotes: [ImageNote] = [], stickers: [MarkerSticker] = [], textNotes: [TextNote] = []) {
        self.pageID = pageID
        self.imageSize = imageSize
        self.strokes = strokes
        self.tool = tool
        self.imageNotes = imageNotes
        self.stickers = stickers
        self.boardRect = CGRect(origin: .zero, size: imageSize)
        self.inkRegion = CGRect(origin: .zero, size: imageSize)
        super.init(frame: .zero)

        backgroundColor = .white
        // 紙のページは、薄い影で台から浮かせる（プレビューやファイルのページと同じ。枠線は引かない）。
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 1)
        // ページの外に広げた所（広げていなければ隠す）。ページの縁は細い線で見せる。
        boardBackdrop.backgroundColor = .white
        boardBackdrop.isUserInteractionEnabled = false
        boardBackdrop.isAccessibilityElement = false
        boardBackdrop.isHidden = true
        addSubview(boardBackdrop)
        paperOutline.backgroundColor = .clear
        paperOutline.layer.borderColor = UIColor.black.withAlphaComponent(0.12).cgColor
        paperOutline.layer.borderWidth = 1
        paperOutline.isUserInteractionEnabled = false
        paperOutline.isAccessibilityElement = false
        paperOutline.isHidden = true
        addSubview(paperOutline)
        backgroundView.contentMode = .scaleToFill
        backgroundView.isUserInteractionEnabled = false
        backgroundView.isAccessibilityElement = false
        backgroundView.isHidden = true
        addSubview(backgroundView)
        pageAccessibility.isAccessibilityElement = true
        pageAccessibility.accessibilityLabel = "ページ"
        pageAccessibility.accessibilityIdentifier = "page"
        pageAccessibility.accessibilityValue = "\(strokes.count)"
        pageAccessibility.isUserInteractionEnabled = false
        addSubview(pageAccessibility)

        imageLayer.isUserInteractionEnabled = false
        addSubview(imageLayer)
        stickerLayer.isUserInteractionEnabled = false
        stickerLayer.layer.addSublayer(selectionGlowLayer)
        selectionGlowLayer.fillColor = nil
        selectionGlowLayer.lineCap = .round
        selectionGlowLayer.lineJoin = .round
        selectionGlowLayer.isHidden = true
        markerDraftLayer.fillColor = nil
        markerDraftLayer.lineCap = .round
        markerDraftLayer.lineJoin = .round
        markerDraftLayer.compositingFilter = "multiplyBlendMode"
        markerDraftLayer.strokeColor = UIColor.black.withAlphaComponent(0.45).cgColor
        stickerLayer.layer.addSublayer(markerDraftLayer)
        addSubview(textLayer)
        textLayer.setNotes(textNotes)
        textLayer.onChange = { [weak self] before in
            guard let self else { return }
            self.delegate?.pageCanvas(self, didChangeTextNotesFrom: before)
        }
        textLayer.onSelect = { [weak self] in
            guard let self else { return }
            if self.selectedImageID != nil { self.selectImage(nil) }
            if self.selectedStickerID != nil { self.selectSticker(nil) }
            self.delegate?.pageCanvasDidSelectTextNote(self)
        }
        searchView.isUserInteractionEnabled = false
        searchView.accessibilityIdentifier = "searchHighlights"
        for shape in [searchLayer, searchCurrentLayer] {
            shape.compositingFilter = "multiplyBlendMode"
            searchView.layer.addSublayer(shape)
        }
        searchLayer.fillColor = UIColor.systemYellow.withAlphaComponent(0.45).cgColor
        searchCurrentLayer.fillColor = UIColor.systemOrange.withAlphaComponent(0.6).cgColor
        addSubview(searchView)
        addSubview(heatmapView)
        addSubview(stickerLayer)
        selectionFrame.isUserInteractionEnabled = false
        selectionFrame.layer.borderColor = UIColor.systemBlue.cgColor
        selectionFrame.layer.borderWidth = 1.5
        selectionFrame.isHidden = true
        addSubview(selectionFrame)
        syncImageViews()

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        plainTapGesture = tap
        addGestureRecognizer(makeGesture(tap))
        let textTap = UITapGestureRecognizer(target: self, action: #selector(handleTextTap(_:)))
        textTap.delegate = self
        textTapGesture = textTap
        addGestureRecognizer(makeGesture(textTap, touches: [.direct, .pencil]))
        let pan = ImagePanGestureRecognizer(target: self, action: #selector(handleImagePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        moveGesture = pan
        addGestureRecognizer(makeGesture(pan))
        // 暗記マーカーのなぞり。ペンシルで描く（指は、テスト用の -UITestFingerInk のときだけ）。
        let marker = ImagePanGestureRecognizer(target: self, action: #selector(handleMarkerPan(_:)))
        marker.maximumNumberOfTouches = 1
        marker.delegate = self
        markerGesture = marker
        addGestureRecognizer(makeGesture(marker, touches: [.pencil]))
        let press = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        press.minimumPressDuration = 0.5
        press.allowableMovement = 12
        press.delegate = self
        itemPressGesture = press
        addGestureRecognizer(makeGesture(press))
        // 何も無い所を指で長押し → そこの語を、iOS 標準の文字の選択（青いつまみ・コピー・調べる・翻訳のメニュー）で選ぶ。
        // 標準の選択（ImageAnalysisInteraction）はページに置きっぱなしにすると、ペンの線まで取ってしまい書けなくなった
        // （12/21）。そのため、ふだんは置かず、指の長押しの時だけ置いて、選択が終わったら外す（下の extension）。
        let textPress = UILongPressGestureRecognizer(target: self, action: #selector(handleTextPress(_:)))
        textPress.minimumPressDuration = 0.5
        textPress.allowableMovement = 12
        textPress.delegate = self
        textPressGesture = textPress
        addGestureRecognizer(makeGesture(textPress))
        // 標準の文字の選択は、ページが画面に近づいた時（attachCanvas）に付ける。数百ページのテキストを開くたびに
        // 全部のページに付けると、開くのが遅くなる（12/26）。
        let menu = UIEditMenuInteraction(delegate: self)
        addInteraction(menu)
        editMenu = menu
        let snapper = StrokeSnapper(page: self)
        shapeSnapper = snapper
        addGestureRecognizer(snapper.holdGesture)
        NotificationCenter.default.addObserver(self, selector: #selector(weakHeatmapDidChange), name: WeakHeatmap.didChange, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// 指だけを受ける（Apple Pencil は PencilKit に渡す）。暗記マーカーのなぞりだけは、ペンシルを受ける。
    private func makeGesture<G: UIGestureRecognizer>(_ gesture: G, touches: [UITouch.TouchType] = [.direct]) -> G {
        gesture.allowedTouchTypes = touches.map { NSNumber(value: $0.rawValue) }
        return gesture
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pageAccessibility.frame = bounds
        // 影は、ページの外に広げた所まで含めて付ける。
        layer.shadowPath = UIBezierPath(rect: viewRect(for: boardRect)).cgPath
        boardBackdrop.frame = viewRect(for: boardRect)
        paperOutline.frame = bounds.insetBy(dx: -1, dy: -1)
        backgroundView.frame = bounds
        imageLayer.frame = bounds
        selectionFrame.frame = bounds
        stickerLayer.frame = bounds
        heatmapView.frame = bounds
        searchView.frame = bounds
        textLayer.frame = bounds
        textLayer.layout(scale: pointsPerImageUnit)
        layoutCanvas()
        layoutImages()
        layoutStickers()
        layoutSearchHighlights()
    }

    // MARK: ノート内検索の光

    /// 当たった所を光らせる（画像座標の枠。空で消す）。`current` は今見ている一致。
    func setSearchHighlights(_ rects: [CGRect], current: CGRect?) {
        searchHighlights = rects
        currentSearchHighlight = current
        searchView.isAccessibilityElement = !rects.isEmpty
        searchView.accessibilityLabel = rects.isEmpty ? nil : "検索で見つかった所 \(rects.count)か所"
        layoutSearchHighlights()
    }

    private func layoutSearchHighlights() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        func path(_ rects: [CGRect]) -> CGPath {
            let path = CGMutablePath()
            for rect in rects {
                let r = viewRect(for: rect).insetBy(dx: -2, dy: -1.5)
                path.addRoundedRect(in: r, cornerWidth: min(4, r.width / 2), cornerHeight: min(4, r.height / 2))
            }
            return path
        }
        searchLayer.frame = searchView.bounds
        searchCurrentLayer.frame = searchView.bounds
        searchLayer.path = path(searchHighlights.filter { $0 != currentSearchHighlight })
        searchCurrentLayer.path = path(currentSearchHighlight.map { [$0] } ?? [])
        CATransaction.commit()
    }

    // MARK: PDF の背景

    /// PDF の背景を敷く（nil で外す）。ページの枠いっぱいに引き伸ばして出す
    /// （PDF のページの縦横比とページの縦横比は、読み込み時に同じにしてある）。
    func setBackground(_ rendered: RenderedBackground?) {
        guard let rendered else {
            backgroundView.image = nil
            backgroundView.isHidden = true
            backgroundPixelsPerPoint = nil
            #if !targetEnvironment(macCatalyst)
            analyzeLiveText(nil)
            #endif
            return
        }
        backgroundView.image = UIImage(cgImage: rendered.image)
        #if !targetEnvironment(macCatalyst)
        // 背景が変わったら、文字を読み直す（読み終われば、指で標準のとおり選べる）。
        if liveTextImage !== rendered.image { analyzeLiveText(rendered.image) }
        #endif
        // 元ページの層を隠している時は、敷いても見せない。
        backgroundView.isHidden = !layerSettings.isVisible(.background)
        backgroundPixelsPerPoint = rendered.pixelsPerPoint
    }

    // MARK: キャンバスの出し入れ

    /// キャンバスを載せ、保存されている線を読み込む。読み込みは元に戻す履歴に入れない。
    /// 手書きのレイヤーごとに1枚ずつ載せ、書くレイヤーのキャンバスだけを触れるようにする。
    func attachCanvas(undoManager: UndoManager) {
        #if !targetEnvironment(macCatalyst)
        installLiveText()
        #endif
        guard inkCanvases.isEmpty else {
            // 画面から下ろしていたキャンバスは、そのまま載せ直す（線も元に戻す履歴もそのまま）。
            if isParked { unparkCanvases() }
            return
        }
        isParked = false

        inkScale = Self.inkScale(viewWidth: bounds.width, imageWidth: imageSize.width)
        inkRegion = PageBoardLayout.inkRegion(board: boardRect, infinite: isInfiniteBoard, imageWidth: Double(imageSize.width))
        for layer in layerSettings.inkLayers {
            let canvas = makeInkCanvas(undoManager: undoManager)
            let loaded = layerSettings.strokes(strokes, inLayer: layer.id)
            undoManager.disableUndoRegistration()
            canvas.drawing = canvasDrawing(from: loaded)
            undoManager.enableUndoRegistration()
            // 読み込んだ線を覚える（書き出しで、変わった線だけを直すため）。
            bridge.remember(layerID: layer.id, canvasStrokes: canvas.drawing.strokes, loaded: loaded)
            // 読み込みは知らせない（前と同じく、線を読んでから delegate を付ける）。
            canvas.delegate = self
            // 線は画像の上、テキストと付箋の下（付箋は線の上に載る）。下のレイヤーから順に、テキストのすぐ下へ入れる。
            insertSubview(canvas, belowSubview: textLayer)
            inkCanvases[layer.id] = canvas
        }

        canvas?.tool = makePKTool()
        canvas?.isRulerActive = isRulerOn
        updateCanvasInteraction()
        applyLayerVisibility()
        bringSubviewToFront(selectionFrame)
        layoutCanvas()
    }

    /// キャンバスを外す。描いている最中のページは外さない。
    ///
    /// 元に戻す・やり直しの対象になったページ（isPinned）は、元に戻す履歴が PencilKit のキャンバスを指しているので、
    /// キャンバスを捨てると元に戻せなくなる（指す先が無くなる）。履歴が空でなければ、画面から下ろすだけにする（parkCanvases）。
    /// 履歴が空なら（ノートを読み直した・何もしていない）、もう指されていないので捨てる。
    func detachCanvas() {
        guard !isUsingTool, !inkCanvases.isEmpty else { return }
        // 待っている読み直しを先に済ませる（消した線を落とさない。読み直しでページが isPinned になることもある）。
        flushPendingStrokeSync()
        if isPinned {
            let undo = inkCanvases.values.first?.sharedUndoManager
            let historyIsEmpty = undo.map { !$0.canUndo && !$0.canRedo } ?? false
            guard historyIsEmpty else {
                parkCanvases()
                return
            }
        }
        for canvas in inkCanvases.values {
            canvas.delegate = nil
            canvas.removeFromSuperview()
        }
        inkCanvases = [:]
        isPinned = false
        isParked = false
        bridge.forgetAll()
    }

    /// 捨てられないキャンバスを画面から下ろす（線・元に戻す履歴・delegate はそのまま。描く面の分のメモリを返す）。
    private func parkCanvases() {
        guard !isParked else { return }
        flushPendingStrokeSync()
        for canvas in inkCanvases.values {
            canvas.removeFromSuperview()
        }
        isParked = true
    }

    /// 下ろしていたキャンバスを、レイヤーの順（下から上）にテキストのすぐ下へ載せ直す。
    private func unparkCanvases() {
        isParked = false
        for layer in layerSettings.inkLayers {
            if let view = inkCanvases[layer.id] { insertSubview(view, belowSubview: textLayer) }
        }
        canvas?.tool = makePKTool()
        canvas?.isRulerActive = isRulerOn
        updateCanvasInteraction()
        applyLayerVisibility()
        bringSubviewToFront(selectionFrame)
        layoutCanvas()
    }

    /// キャンバスの今の線を読み、変わっていれば知らせる（描き終わり・元に戻す・やり直しの後に呼ぶ）。
    /// 線はレイヤーごとのキャンバスから読み、レイヤーの順（下から上）につないで持つ。
    /// 前に読んだ線を覚えておき、変わった線だけを直す（InkBridge。ペンを離すたびに全部の線を直さない）。
    func syncStrokesFromCanvas() {
        needsStrokeSync = false
        guard !inkCanvases.isEmpty else { return }
        var exported: [String: [Stroke]] = [:]
        let settings = layerSettings
        for layer in settings.inkLayers {
            guard let canvas = inkCanvases[layer.id] else { continue }
            let previous = settings.strokes(strokes, inLayer: layer.id)
            let layerID = layer.id
            exported[layer.id] = bridge.strokes(
                layerID: layerID, canvasStrokes: canvas.drawing.strokes, previous: previous,
                toImage: { self.imageStroke($0) },
                finish: { settings.tagged($0, layerID: layerID) }
            )
        }
        let merged = layerSettings.merged(exported, previous: strokes)
        guard merged != strokes else { return }
        isPinned = true
        strokes = merged
        pageAccessibility.accessibilityValue = "\(strokes.count)"
        delegate?.pageCanvas(self, didChangeStrokes: strokes)
    }

    /// そのレイヤーのキャンバスの線ごとの、ページの線の本数（部分消しで分かれた線は2以上）。分からなければ nil。
    func inkPieceCounts(layerID: String) -> [Int]? {
        bridge.pieceCounts(layerID: layerID)
    }

    /// 待っている読み直し（部分消しの途中）があれば、今読む。
    func flushPendingStrokeSync() {
        guard needsStrokeSync else { return }
        syncStrokesFromCanvas()
    }

    /// 部分消しの途中の知らせ。消し終わり（canvasViewDidEndUsingTool）でまとめて読む。
    /// 消し終わりの知らせが来ない時のため、少し後にも読む（長く消している間も、0.4 秒に1回までにまとめる）。
    private func deferStrokeSync() {
        needsStrokeSync = true
        guard !strokeSyncScheduled else { return }
        strokeSyncScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self else { return }
            self.strokeSyncScheduled = false
            self.flushPendingStrokeSync()
        }
    }

    // MARK: キャンバスの座標と画像の座標

    /// 載せる時の inkScale。画面の大きさが分からない時は 1（今までと同じ）。
    nonisolated static func inkScale(viewWidth: CGFloat, imageWidth: CGFloat) -> CGFloat {
        guard viewWidth > 0, imageWidth > 0 else { return 1 }
        return min(max(viewWidth / imageWidth, 0.1), 8)
    }

    /// 画像の座標 → キャンバスの座標（キャンバスの受け持つ範囲の左上を原点にして、inkScale を掛ける）。
    /// ページの外に広げていなければ、受け持つ範囲の左上はページの左上（今までどおり inkScale を掛けるだけ）。
    var canvasTransform: CGAffineTransform {
        CGAffineTransform(translationX: -inkRegion.minX, y: -inkRegion.minY)
            .concatenating(CGAffineTransform(scaleX: inkScale, y: inkScale))
    }

    /// 画像の座標の線 → キャンバスに載せる絵（線ごとの transform で座標を直す。点はそのまま）。
    func canvasDrawing(from strokes: [Stroke]) -> PKDrawing {
        let pkStrokes = bridge.makePKStrokes(strokes)
        let forward = canvasTransform
        guard !forward.isIdentity else { return PKDrawing(strokes: pkStrokes) }
        return PKDrawing(strokes: pkStrokes.map { stroke in
            var stroke = stroke
            stroke.transform = stroke.transform.concatenating(forward)
            return stroke
        })
    }

    /// キャンバスの絵 → 画像の座標の絵（読み込んだままの線は transform が元の単位行列に戻り、点も変わらない）。
    func imageDrawing(_ drawing: PKDrawing) -> PKDrawing {
        guard !canvasTransform.isIdentity else { return drawing }
        return PKDrawing(strokes: drawing.strokes.map { imageStroke($0) })
    }

    /// キャンバスの線1本 → 画像の座標の線。
    func imageStroke(_ stroke: PKStroke) -> PKStroke {
        let forward = canvasTransform
        guard !forward.isIdentity else { return stroke }
        var stroke = stroke
        let back = forward.inverted()
        stroke.transform = Self.snapped(stroke.transform.concatenating(back))
        return stroke
    }

    /// 画像の座標の点 → キャンバスの座標の点。
    func canvasPoint(_ point: CGPoint) -> CGPoint {
        point.applying(canvasTransform)
    }

    /// キャンバスの座標の点 → 画像の座標の点。
    func imagePoint(fromCanvas point: CGPoint) -> CGPoint {
        point.applying(canvasTransform.inverted())
    }

    /// 掛けて戻しただけの transform（計算の誤差だけ単位行列からずれる）は、単位行列にそろえる。
    /// 線の点が変わらないので、保存の線の id と「変わっていない」の判断がそのまま使える。
    nonisolated static func snapped(_ t: CGAffineTransform) -> CGAffineTransform {
        let near = abs(t.a - 1) < 1e-9 && abs(t.b) < 1e-9 && abs(t.c) < 1e-9 && abs(t.d - 1) < 1e-9
            && abs(t.tx) < 1e-6 && abs(t.ty) < 1e-6
        return near ? .identity : t
    }

    // MARK: 配置

    /// キャンバスを、ページの枠と同じ大きさに置く。
    ///
    /// キャンバスの座標はページの画像の座標（imageSize）のまま。拡大は transform で掛けず、
    /// キャンバス自身の zoomScale（＝画面の大きさ ÷ 画像の大きさ）で掛ける。
    /// こうすると PencilKit が今の拡大率で線を描き直すので、拡大しても線の縁がぼやけない。
    /// ページの外に広げたページでは、キャンバスは受け持つ範囲（inkRegion）の大きさで、ページの枠の外まで置く。
    func layoutCanvas() {
        guard !inkCanvases.isEmpty, bounds.width > 0 else { return }
        let k = bounds.width / imageSize.width / inkScale
        let frame = viewRect(for: inkRegion)
        let content = CGSize(width: inkRegion.width * inkScale, height: inkRegion.height * inkScale)
        for canvas in inkCanvases.values {
            canvas.transform = .identity
            canvas.frame = frame
            canvas.contentSize = content
            // 拡大率は固定する（キャンバス自身のピンチ拡大は使わない）。
            canvas.minimumZoomScale = min(k, canvas.minimumZoomScale)
            canvas.maximumZoomScale = max(k, canvas.maximumZoomScale)
            canvas.setZoomScale(k, animated: false)
            canvas.minimumZoomScale = k
            canvas.maximumZoomScale = k
            canvas.pinchGestureRecognizer?.isEnabled = false
            // 拡大率を変えると、スクロールビューは真ん中を保とうとして中身の位置（contentOffset）を動かす。
            // キャンバスはページの枠ぴったりなので、いつも左上（0, 0）に戻す（線と背景がずれないように）。
            if canvas.contentOffset != .zero { canvas.contentOffset = .zero }
        }
    }

    func makePKTool() -> PKTool {
        switch tool {
        case .pen(let pen):
            // 太さはページの幅に合わせる（今のアプリの widthOn と同じ。写真のページでも見た目の太さがそろう）。
            return PKInkingTool(pen.type.inkType, color: InkBridge.uiColor(pen.inkColor),
                                width: CGFloat(pen.width(onPageWidth: imageSize.width)) * inkScale)
        case .eraser:
            // ストロークは線ごと消す。精密・標準は触れた所だけ消す（大きさはページの幅に合わせる）。
            guard eraserSettings.type != .stroke else { return PKEraserTool(.vector) }
            let width = eraserSettings.width * imageSize.width / StudyPage.blankWidth
            return PKEraserTool(eraserSettings.type.pencilKitType, width: CGFloat(width) * inkScale)
        case .lasso:
            return PKLassoTool()
        case .marker, .text, .overlay:
            // 暗記マーカー・テキスト・道具の面のときはキャンバスが触れない（isUserInteractionEnabled = false）。道具は使われない。
            return PKLassoTool()
        }
    }

    // MARK: 画像

    /// 画像座標の大きさを、いまの画面の大きさ（この枠の幅）に合わせた大きさへ。
    private var pointsPerImageUnit: CGFloat {
        bounds.width > 0 ? bounds.width / imageSize.width : 0
    }

    /// 画像座標の枠を、この枠の上の位置（pt）へ。
    func viewRect(for rect: CGRect) -> CGRect {
        let k = pointsPerImageUnit
        return CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k)
    }

    /// 画像を全部差し替える（読み込み・元に戻す・やり直しで使う。知らせない）。
    func setImageNotes(_ notes: [ImageNote]) {
        imageNotes = notes
        if let id = selectedImageID, !notes.contains(where: { $0.id == id }) {
            selectedImageID = nil
        }
        syncImageViews()
        layoutImages()
    }

    /// 画像を1枚貼る（貼った後の状態を、変更として知らせる）。貼った画像を選ぶ。
    func addImage(_ note: ImageNote) {
        let before = imageNotes
        imageNotes.append(note)
        selectedImageID = note.id
        syncImageViews()
        layoutImages()
        delegate?.pageCanvasDidSelectImage(self)
        delegate?.pageCanvas(self, didChangeImagesFrom: before)
    }

    /// 画像1枚を差し替える（切り抜き・回転）。変更として知らせる（元に戻せる）。
    func replaceImage(_ note: ImageNote) {
        guard let index = imageNotes.firstIndex(where: { $0.id == note.id }), imageNotes[index] != note else { return }
        let before = imageNotes
        imageNotes[index] = note
        syncImageViews()
        layoutImages()
        notifyImagesChanged(from: before)
    }

    /// 画像を選ぶ（nil で選びを外す）。ほかのページの選びは、呼ばれた側で外す。
    func selectImage(_ id: String?) {
        guard selectedImageID != id else { return }
        selectedImageID = id
        if id != nil, textLayer.selectedID != nil { textLayer.select(nil) }
        if id != nil, selectedStickerID != nil {
            selectedStickerID = nil
            layoutStickers()
        }
        layoutImages()
        if id != nil {
            delegate?.pageCanvasDidSelectImage(self)
        }
    }

    /// 画像の見えている枠（この枠の pt）。確かめ用。
    func displayedImageRect(id: String) -> CGRect? {
        imageViews[id]?.frame
    }

    /// 点（この枠の pt）にある一番手前の画像の id。
    func imageID(at point: CGPoint) -> String? {
        // 配置画像の層を隠している・ロックしている時は選べない（今のアプリと同じ）。
        guard layerSettings.isUsable(.images) else { return nil }
        return imageNotes.last(where: { ImageGeometry.contains(viewRect(for: $0.rect), rotation: $0.rotation, point: point) })?.id
    }

    /// 選んだ画像を前面へ・背面へ（配列の順が前後）。
    func bringSelectedImageToFront() { reorderSelectedImage(toFront: true) }
    func sendSelectedImageToBack() { reorderSelectedImage(toFront: false) }

    func deleteSelectedImage() {
        guard let id = selectedImageID else { return }
        let before = imageNotes
        imageNotes.removeAll { $0.id == id }
        selectedImageID = nil
        syncImageViews()
        layoutImages()
        delegate?.pageCanvas(self, didChangeImagesFrom: before)
    }

    private func reorderSelectedImage(toFront: Bool) {
        guard let id = selectedImageID, let index = imageNotes.firstIndex(where: { $0.id == id }) else { return }
        let before = imageNotes
        let note = imageNotes.remove(at: index)
        if toFront {
            imageNotes.append(note)
        } else {
            imageNotes.insert(note, at: 0)
        }
        syncImageViews()
        layoutImages()
        delegate?.pageCanvas(self, didChangeImagesFrom: before)
    }

    /// 画像の見える部分（UIImageView）を、画像の一覧と合わせる。無いものを作り、消えたものを外す。
    private func syncImageViews() {
        let ids = Set(imageNotes.map(\.id))
        for (id, view) in imageViews where !ids.contains(id) {
            view.removeFromSuperview()
            imageViews[id] = nil
            imageViewKeys[id] = nil
        }
        for note in imageNotes where imageViews[note.id] == nil {
            let view = UIImageView()
            view.backgroundColor = .systemGray6
            view.contentMode = .scaleToFill
            view.isAccessibilityElement = true
            view.accessibilityIdentifier = "pageImage"
            imageViews[note.id] = view
        }
        // 新しい画像と、切り抜き・元に戻すで画像のファイルが変わったものを読む。
        guard imageStore != nil else { return }
        for note in imageNotes where imageViewKeys[note.id] != note.imageKey {
            imageViewKeys[note.id] = note.imageKey
            loadImage(key: note.imageKey, into: note.id)
        }
    }

    /// 画像は裏で読む（ページの描画を止めない）。読み終わったら、まだ同じ画像なら入れる。
    /// 手元に無ければ（同期で画像がまだ届いていなければ）、家のサーバーから取ってきてから読む。
    private func loadImage(key: String, into id: String) {
        guard let url = imageStore?.url(for: key) else { return }
        Task { [weak self] in
            if !FileManager.default.fileExists(atPath: url.path), HomeSyncFiles.isSafeBlobKey(key),
               let sync = AppServices.shared?.sync {
                _ = await sync.ensureBlob(key)
            }
            let loaded = await Task.detached(priority: .userInitiated) {
                ImageStore.loadThumbnail(at: url).map { LoadedImage(image: UIImage(cgImage: $0)) }
            }.value
            guard let self, let loaded, let view = self.imageViews[id], self.imageViewKeys[id] == key else { return }
            view.image = loaded.image
            view.backgroundColor = .clear
        }
    }

    /// 画像の枠を、いまの大きさで並べ直す。選んだ画像には枠と角を出す。
    private func layoutImages() {
        guard bounds.width > 0 else { return }
        for note in imageNotes {
            guard let view = imageViews[note.id] else { continue }
            let r = viewRect(for: note.rect)
            view.bounds = CGRect(origin: .zero, size: r.size)
            view.center = CGPoint(x: r.midX, y: r.midY)
            view.transform = note.rotation == 0
                ? .identity
                : CGAffineTransform(rotationAngle: CGFloat(note.rotation * .pi / 180))
            view.accessibilityValue = note.id == selectedImageID ? "選択中" : nil
        }
        // 前後の順に、画像を層へ入れ直す（配列の後ろが前面）。
        for note in imageNotes {
            if let view = imageViews[note.id] {
                imageLayer.addSubview(view)
            }
        }
        layoutSelectionFrame()
    }

    private func layoutSelectionFrame() {
        selectionFrame.subviews.forEach { $0.removeFromSuperview() }
        guard let id = selectedImageID, let note = imageNotes.first(where: { $0.id == id }) else {
            selectionFrame.isHidden = true
            return
        }
        let r = viewRect(for: note.rect)
        selectionFrame.isHidden = false
        selectionFrame.frame = bounds
        // 回した画像は、枠も同じだけ回す（角のつまみも回した角に置く）。
        let outline = UIView()
        outline.bounds = CGRect(origin: .zero, size: r.size)
        outline.center = CGPoint(x: r.midX, y: r.midY)
        outline.transform = note.rotation == 0 ? .identity : CGAffineTransform(rotationAngle: CGFloat(note.rotation * .pi / 180))
        outline.isUserInteractionEnabled = false
        outline.layer.borderColor = UIColor.systemBlue.cgColor
        outline.layer.borderWidth = 1.5
        selectionFrame.addSubview(outline)
        for corner in ImageGeometry.Corner.allCases {
            let c = ImageGeometry.cornerPoint(corner, of: r, rotation: note.rotation)
            let handle = UIView(frame: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14))
            handle.isUserInteractionEnabled = false
            handle.backgroundColor = .white
            handle.layer.cornerRadius = 7
            handle.layer.borderColor = UIColor.systemBlue.cgColor
            handle.layer.borderWidth = 2
            handle.accessibilityIdentifier = "imageHandle"
            selectionFrame.addSubview(handle)
        }
    }

    /// 指の点から、動かせる操作を決める（選んだ画像の角なら大きさ、中なら移動）。
    private func dragMode(at point: CGPoint) -> ImageDrag.Mode? {
        guard let id = selectedImageID, let note = imageNotes.first(where: { $0.id == id }) else { return nil }
        let r = viewRect(for: note.rect)
        if let corner = ImageGeometry.corner(of: r, rotation: note.rotation, near: point, radius: Self.cornerGrabRadius) {
            return .resize(corner)
        }
        return ImageGeometry.contains(r, rotation: note.rotation, point: point) ? .move : nil
    }

    private func notifyImagesChanged(from before: [ImageNote]) {
        delegate?.pageCanvas(self, didChangeImagesFrom: before)
    }

    // MARK: 暗記マーカー（段2c）

    /// 帯の太さ（画像座標）。Dart の markerStickerWidth（ページの幅 × 0.022）と同じ。
    var markerWidth: Double { Double(imageSize.width) * Self.markerWidthRatio }

    /// 付箋を見せている／隠しているの写しを、editor から受け取る。
    func setRevealedStickerIDs(_ ids: Set<String>) {
        guard ids != revealedStickerIDs else { return }
        revealedStickerIDs = ids
        layoutStickers()
    }

    /// 付箋を全部差し替える（読み込み・元に戻す・やり直しで使う。知らせない）。
    func setStickers(_ list: [MarkerSticker]) {
        stickers = list
        if let id = selectedStickerID, !list.contains(where: { $0.id == id }) {
            selectedStickerID = nil
        }
        layoutStickers()
    }

    /// 付箋の枠（この枠の pt）。確かめ用。
    func stickerViewFrame(id: String) -> CGRect? {
        stickerAccessibilityViews[id]?.frame
    }

    /// 点（この枠の pt）にある一番手前の付箋の id。
    func stickerID(at point: CGPoint) -> String? {
        guard layerSettings.isUsable(.studyMarks) else { return nil }
        let k = pointsPerImageUnit
        guard k > 0 else { return nil }
        let p = CGPoint(x: point.x / k, y: point.y / k)
        let tolerance = Self.stickerTouchSlop / k
        return stickers.last(where: { $0.contains(p, tolerance: tolerance) })?.id
    }

    /// 付箋を選ぶ（nil で選びを外す）。画像の選びは外す。
    func selectSticker(_ id: String?) {
        guard selectedStickerID != id else { return }
        selectedStickerID = id
        if id != nil { selectImage(nil) }
        if id != nil, textLayer.selectedID != nil { textLayer.select(nil) }
        layoutStickers()
        if id != nil { delegate?.pageCanvasDidSelectSticker(self) }
    }

    /// なぞった点（画像座標）から、暗記マーカーの帯を1本作る。作った帯を選び、1回の変更として知らせる。
    /// 帯は隠れた状態で作る（Dart と同じ）。
    func addMarkerBand(points: [CGPoint], color: Int) {
        addMarkerSticker(MarkerSticker.band(points: points, width: markerWidth, color: color))
    }

    /// 付箋（帯・四角）を1枚足す。作った付箋を選び、1回の変更として知らせる。隠れた状態で作る。
    func addMarkerSticker(_ band: MarkerSticker) {
        let before = stickers
        stickers.append(band)
        selectedStickerID = band.id
        selectImage(nil)
        layoutStickers()
        delegate?.pageCanvasDidSelectSticker(self)
        delegate?.pageCanvas(self, didChangeStickersFrom: before)
    }

    /// 選んだ付箋の色を変える（1回の変更として知らせる）。
    func setSelectedStickerColor(_ color: Int) {
        guard let id = selectedStickerID, let index = stickers.firstIndex(where: { $0.id == id }),
              stickers[index].color != color else { return }
        let before = stickers
        stickers[index].color = color
        layoutStickers()
        delegate?.pageCanvas(self, didChangeStickersFrom: before)
    }

    /// 選んだ付箋を消す（1回の変更として知らせる）。
    func deleteSelectedSticker() {
        guard let id = selectedStickerID else { return }
        let before = stickers
        stickers.removeAll { $0.id == id }
        selectedStickerID = nil
        layoutStickers()
        delegate?.pageCanvas(self, didChangeStickersFrom: before)
    }

    /// 付箋の見た目（帯・四角形）を、いまの大きさで作り直す。見せている付箋は多重（multiply）で重ねる。
    private func layoutStickers() {
        updateWeakHeatmap()
        stickerShapes.forEach { $0.removeFromSuperlayer() }
        stickerShapes = []
        stickerAccessibilityViews.values.forEach { $0.removeFromSuperview() }
        stickerAccessibilityViews = [:]
        guard bounds.width > 0 else { return }
        let k = pointsPerImageUnit
        selectionGlowLayer.frame = stickerLayer.bounds
        markerDraftLayer.frame = stickerLayer.bounds

        for sticker in stickers {
            let revealed = revealedStickerIDs.contains(sticker.id)
            let path = stickerPath(sticker, scale: k)
            let base = InkBridge.uiColor(sticker.color)
            let shape = CAShapeLayer()
            shape.frame = stickerLayer.bounds
            shape.path = path
            shape.lineCap = .round
            shape.lineJoin = .round
            if sticker.isBand {
                shape.fillColor = nil
                shape.lineWidth = CGFloat(sticker.maskWidth ?? 0) * k
                shape.strokeColor = (revealed ? base.withAlphaComponent(0.38) : base).cgColor
            } else {
                shape.fillColor = (revealed ? base.withAlphaComponent(0.38) : base).cgColor
                shape.strokeColor = nil
            }
            if revealed { shape.compositingFilter = "multiplyBlendMode" }
            stickerLayer.layer.insertSublayer(shape, below: markerDraftLayer)
            stickerShapes.append(shape)

            // 確かめ用の要素（見た目ではなく、位置と「隠れている／見えている」を伝える）。
            let view = UIView(frame: path.boundingBoxOfPath)
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = true
            view.accessibilityIdentifier = "markerBand"
            view.accessibilityValue = revealed ? "見えている" : "隠れている"
            stickerLayer.addSubview(view)
            stickerAccessibilityViews[sticker.id] = view
        }

        // 選んだ付箋の光（その付箋の縁より少し外まで、半透明の青で囲む）。
        if let id = selectedStickerID, let sticker = stickers.first(where: { $0.id == id }) {
            let glowWidth = CGFloat(sticker.maskWidth ?? 0) * k + 6
            selectionGlowLayer.path = stickerPath(sticker, scale: k)
            selectionGlowLayer.lineWidth = glowWidth
            selectionGlowLayer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.45).cgColor
            selectionGlowLayer.isHidden = false
        } else {
            selectionGlowLayer.path = nil
            selectionGlowLayer.isHidden = true
        }
    }

    /// 付箋の形（この枠の pt）。帯は中心線、四角形は枠。
    private func stickerPath(_ sticker: MarkerSticker, scale k: CGFloat) -> CGPath {
        guard let mask = sticker.mask, !mask.isEmpty else {
            return CGPath(rect: viewRect(for: sticker.rect), transform: nil)
        }
        let path = CGMutablePath()
        let points = mask.map { CGPoint(x: ($0.x + sticker.rect.minX) * k, y: ($0.y + sticker.rect.minY) * k) }
        path.move(to: points[0])
        if points.count == 1 {
            path.addLine(to: points[0])
        } else {
            for p in points.dropFirst() { path.addLine(to: p) }
        }
        return path
    }

    /// 暗記マーカーでなぞった点から、帯の下書きを描く（画面の pt）。四角のときは、始めの点と今の点の四角。
    private func drawMarkerDraft(color: Int, scale k: CGFloat) {
        guard let points = markerDraft, !points.isEmpty else {
            markerDraftLayer.path = nil
            return
        }
        if markerDraftIsRectangle, let first = points.first, let last = points.last {
            let rect = CGRect(x: min(first.x, last.x) * k, y: min(first.y, last.y) * k,
                              width: abs(last.x - first.x) * k, height: abs(last.y - first.y) * k)
            markerDraftLayer.path = CGPath(rect: rect, transform: nil)
            markerDraftLayer.lineWidth = 1.5
            markerDraftLayer.fillColor = InkBridge.uiColor(color).withAlphaComponent(0.45).cgColor
            markerDraftLayer.strokeColor = InkBridge.uiColor(color).cgColor
            return
        }
        markerDraftLayer.fillColor = nil
        let path = CGMutablePath()
        let first = CGPoint(x: points[0].x * k, y: points[0].y * k)
        path.move(to: first)
        if points.count == 1 {
            path.addLine(to: first)
        } else {
            for p in points.dropFirst() { path.addLine(to: CGPoint(x: p.x * k, y: p.y * k)) }
        }
        markerDraftLayer.path = path
        markerDraftLayer.lineWidth = CGFloat(markerWidth) * k
        markerDraftLayer.strokeColor = InkBridge.uiColor(color).withAlphaComponent(0.45).cgColor
    }

    private func cancelMarkerDraft() {
        markerDraft = nil
        markerDraftLayer.path = nil
    }

    /// なぞりが終わった時。短すぎる（画面で6pt未満）なぞりは帯にしない（Dart と同じ）。
    private func finishMarkerDraft(color: Int) {
        let k = pointsPerImageUnit
        let points = markerDraft ?? []
        cancelMarkerDraft()
        guard k > 0, points.count >= 1 else { return }
        if markerDraftIsRectangle {
            // 四角: 辺が画面で10pt未満なら作らない（今のアプリの付箋と同じ）。
            if let first = points.first, let last = points.last,
               let sticker = MarkerSticker.rectangle(from: first, to: last, pageSize: imageSize, scale: k, color: color) {
                addMarkerSticker(sticker)
            }
            return
        }
        var length: CGFloat = 0
        for i in stride(from: 1, to: points.count, by: 1) {
            length += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        if length * k >= Self.minMarkerLength {
            addMarkerBand(points: points, color: color)
        }
    }

    // MARK: ジェスチャー

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        let point = gesture.location(in: self)
        // 付箋は画像より上に載るので、先に調べる。タップで、その付箋だけ見せる・隠す。
        if let id = stickerID(at: point) {
            delegate?.pageCanvas(self, didToggleRevealOf: id)
            return
        }
        // しまえる付箋は、見出しの行をタップすると、しまう ⇄ 広げる。
        if layerSettings.isUsable(.text), let id = textLayer.foldHeaderID(at: point) {
            textLayer.toggleFold(id)
            return
        }
        // テキストは画像より上。選んである箱をもう一度タップすると打ち直す。
        if layerSettings.isUsable(.text), let id = textLayer.noteID(at: point) {
            if textLayer.selectedID == id {
                textLayer.beginEditing(id)
            } else {
                textLayer.select(id)
            }
            return
        }
        if textLayer.isEditing { textLayer.endEditing() }
        if textLayer.selectedID != nil { textLayer.select(nil) }
        let image = imageID(at: point)
        if image == nil, selectedStickerID != nil { selectSticker(nil) }
        selectImage(image)
    }

    /// テキストの道具でのタップ。打っている最中なら打ち終える。箱の上なら打ち直す。何も無い所なら新しい箱を作る。
    @objc private func handleTextTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, isTextTool else { return }
        let point = gesture.location(in: self)
        if textLayer.isEditing {
            textLayer.endEditing()
            return
        }
        if let id = textLayer.noteID(at: point) {
            textLayer.beginEditing(id)
            return
        }
        let k = pointsPerImageUnit
        guard k > 0 else { return }
        // フリーボードで広げたページは、広げた所（ページの外）にも新しい箱を置ける。
        let pageRect = CGRect(origin: .zero, size: imageSize)
        let area = inkRegion.contains(pageRect) && inkRegion != pageRect ? inkRegion : nil
        textLayer.addAndEdit(at: CGPoint(x: point.x / k, y: point.y / k), pageSize: imageSize, style: textStyle, area: area)
    }

    // MARK: テキスト（editor から）

    /// 全部差し替える（読み込み・元に戻す・やり直しで使う。知らせない）。
    func setTextNotes(_ notes: [TextNote]) {
        textLayer.setNotes(notes)
    }

    /// その箱の文字を打ち始める（しまえる付箋を自分で貼った直後など）。
    func beginEditingTextNote(_ id: String) {
        textLayer.beginEditing(id)
    }

    func selectTextNote(_ id: String?) {
        textLayer.select(id)
    }

    func endTextEditing() {
        textLayer.endEditing()
    }

    /// 選んでいる箱（打っている箱）に見た目を当てる。
    func applyTextStyleToSelection(_ style: TextStyleSettings) {
        textLayer.applyStyle(style)
    }

    @objc private func handleMarkerPan(_ gesture: ImagePanGestureRecognizer) {
        guard case .marker(let color) = tool else { return }
        let k = pointsPerImageUnit
        guard k > 0 else { return }
        switch gesture.state {
        case .began:
            markerDraftIsRectangle = MarkerShapeMode.load() == .rectangle
            markerDraft = [CGPoint(x: gesture.startLocation.x / k, y: gesture.startLocation.y / k)]
            drawMarkerDraft(color: color, scale: k)
        case .changed:
            let p = gesture.location(in: self)
            let point = CGPoint(x: p.x / k, y: p.y / k)
            if markerDraftIsRectangle, let first = markerDraft?.first {
                // 四角は始めの点と今の点だけを持つ。
                markerDraft = [first, point]
            } else {
                markerDraft?.append(point)
            }
            drawMarkerDraft(color: color, scale: k)
        case .ended:
            finishMarkerDraft(color: color)
        case .cancelled, .failed:
            cancelMarkerDraft()
        default:
            break
        }
    }

    @objc private func handleTextPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let point = gesture.location(in: self)
        let k = pointsPerImageUnit
        guard k > 0 else { return }
        delegate?.pageCanvas(self, didLongPressTextAt: CGPoint(x: point.x / k, y: point.y / k), viewPoint: point)
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let point = gesture.location(in: self)
        if let id = stickerID(at: point) {
            menuTarget = .sticker
            selectSticker(id)
        } else if layerSettings.isUsable(.text), let id = textLayer.noteID(at: point) {
            menuTarget = .text
            textLayer.select(id)
        } else if let id = imageID(at: point) {
            menuTarget = .image
            selectImage(id)
        } else {
            return
        }
        editMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

    @objc private func handleImagePan(_ gesture: ImagePanGestureRecognizer) {
        switch gesture.state {
        case .began where layerSettings.isUsable(.text) && textLayer.beginDrag(at: gesture.startLocation):
            isDraggingText = true
        case .changed where isDraggingText:
            textLayer.updateDrag(translation: gesture.translation(in: self))
        case .ended where isDraggingText:
            isDraggingText = false
            textLayer.endDrag(cancelled: false)
        case .cancelled where isDraggingText, .failed where isDraggingText:
            isDraggingText = false
            textLayer.endDrag(cancelled: true)
        case .began:
            guard let mode = dragMode(at: gesture.startLocation),
                  let id = selectedImageID,
                  let note = imageNotes.first(where: { $0.id == id }) else { return }
            imageDrag = ImageDrag(noteID: id, mode: mode, before: imageNotes, startRect: note.rect)
        case .changed:
            guard let drag = imageDrag, let index = imageNotes.firstIndex(where: { $0.id == drag.noteID }) else { return }
            let t = gesture.translation(in: self)
            let k = pointsPerImageUnit
            guard k > 0 else { return }
            let dx = t.x / k
            let dy = t.y / k
            switch drag.mode {
            case .move:
                imageNotes[index].rect = drag.startRect.offsetBy(dx: dx, dy: dy)
            case .resize(let corner):
                // 回した画像は、指のずれを画像の向きに直し、反対側の角を動かさない。
                imageNotes[index].rect = ImageGeometry.resized(
                    drag.startRect, rotation: imageNotes[index].rotation, dragging: corner,
                    by: CGPoint(x: dx, y: dy),
                    minWidth: Self.minImageWidth
                )
            }
            layoutImages()
        case .ended:
            guard let drag = imageDrag else { return }
            imageDrag = nil
            if imageNotes != drag.before {
                notifyImagesChanged(from: drag.before)
            }
        case .cancelled, .failed:
            guard let drag = imageDrag else { return }
            imageDrag = nil
            imageNotes = drag.before
            syncImageViews()
            layoutImages()
        default:
            break
        }
    }

    /// 長押しした所に、メニューを出す物（暗記マーカー・テキスト・画像）があるか。
    private func hasMenuItem(at point: CGPoint) -> Bool {
        stickerID(at: point) != nil
            || (layerSettings.isUsable(.text) && textLayer.noteID(at: point) != nil)
            || imageID(at: point) != nil
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // 物の上でなければ、物の長押しは始めない（PencilKit の長押しに任せる）。
        if gestureRecognizer === itemPressGesture { return hasMenuItem(at: gestureRecognizer.location(in: self)) }
        if gestureRecognizer === textPressGesture {
            #if !targetEnvironment(macCatalyst)
            // 標準の選択が使える端末では、指のタッチは標準に任せる（前の読み取り画面・オレンジの1行は出さない。12/21）。
            if liveText != nil { return false }
            #endif
            // 物の上・文字を打つ道具・暗記マーカーの道具の時は、文字の選択はしない。
            return !hasMenuItem(at: gestureRecognizer.location(in: self)) && !isTextTool && !isMarkerTool
        }
        if gestureRecognizer === markerGesture { return isMarkerTool && layerSettings.isUsable(.studyMarks) }
        if gestureRecognizer === textTapGesture { return isTextTool && layerSettings.isUsable(.text) }
        if gestureRecognizer === plainTapGesture { return !isTextTool }
        guard gestureRecognizer === moveGesture else { return true }
        return dragMode(at: moveGesture.startLocation) != nil
            || (layerSettings.isUsable(.text) && textLayer.dragMode(at: moveGesture.startLocation) != nil)
    }

    // MARK: 苦手ヒートマップ（Cards/WeakHeatmap.swift）

    /// まちがえた付箋の所を赤くにじませる（WeakHeatmap.isOn のときだけ）。
    private func updateWeakHeatmap() {
        let on = WeakHeatmap.isOn
        heatmapView.isHidden = !on
        heatmapView.spots = on ? WeakHeatmap.spots(stickers: stickers, pageWidth: Double(imageSize.width)) : []
        heatmapView.scale = pointsPerImageUnit
    }

    @objc private func weakHeatmapDidChange() {
        updateWeakHeatmap()
    }

    // MARK: 長押しのメニュー（削除・前面・背面）

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu? {
        if menuTarget == .sticker {
            let current = stickers.first(where: { $0.id == selectedStickerID })?.color
            let colors = MarkerPalette.colors.map { preset in
                UIAction(title: preset.name, state: current == preset.argb ? .on : .off) { [weak self] _ in
                    self?.setSelectedStickerColor(preset.argb)
                }
            }
            return UIMenu(children: [
                UIMenu(title: "色", image: UIImage(systemName: "paintpalette"), children: colors),
                UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.deleteSelectedSticker()
                },
            ])
        }
        if menuTarget == .text {
            return textMenu()
        }
        return UIMenu(children: [
            UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.deleteSelectedImage()
            },
            UIAction(title: "前面へ", image: UIImage(systemName: "square.3.layers.3d.top.filled")) { [weak self] _ in
                self?.bringSelectedImageToFront()
            },
            UIAction(title: "背面へ", image: UIImage(systemName: "square.3.layers.3d.bottom.filled")) { [weak self] _ in
                self?.sendSelectedImageToBack()
            },
            UIMenu(options: .displayInline, children: [
                UIAction(title: "切り抜き・回転", image: UIImage(systemName: "crop.rotate")) { [weak self] _ in
                    self?.editSelectedImageCrop()
                },
                UIAction(title: "右に90°回す", image: UIImage(systemName: "rotate.right")) { [weak self] _ in
                    self?.rotateSelectedImage(quarterTurns: 1)
                },
                UIAction(title: "左に90°回す", image: UIImage(systemName: "rotate.left")) { [weak self] _ in
                    self?.rotateSelectedImage(quarterTurns: -1)
                },
            ]),
        ])
    }

    // MARK: PKCanvasViewDelegate

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        // 描いて止めた線は、少し後で図形に置き換える（置き換えの中で、もう一度線を読み直す）。書くレイヤーだけ。
        if canvasView === canvas { shapeSnapper.drawingDidChange() }
        // 消しゴムで消している間は、動かすたびに知らせが来る。消し終わりにまとめて読む。
        if isUsingTool, case .eraser = tool {
            deferStrokeSync()
            return
        }
        syncStrokesFromCanvas()
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        isUsingTool = true
        shapeSnapper.strokeBegan()
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        isUsingTool = false
        flushPendingStrokeSync()
        if case .eraser = tool, eraserSettings.autoDeselect {
            onEraserFinished?()
        }
    }

    // MARK: 線をまとめて入れ替える（図形への置き換え・ページの消去）

    /// キャンバスの線を入れ替え、1回の操作として元に戻す履歴に入れる（戻すと前の線に戻る）。
    func replaceDrawing(_ drawing: PKDrawing, actionName: String) {
        replaceDrawing(drawing, layerID: layerSettings.activeInkLayerID, actionName: actionName)
    }

    /// そのレイヤーのキャンバスの線を入れ替える（元に戻すと、同じレイヤーの前の線に戻る）。
    func replaceDrawing(_ drawing: PKDrawing, layerID: String, actionName: String) {
        guard let canvas = inkCanvases[layerID] else { return }
        let before = DrawingBox(drawing: canvas.drawing)
        let undo = canvas.undoManager
        undo?.disableUndoRegistration()
        canvas.drawing = drawing
        undo?.enableUndoRegistration()
        undo?.registerUndo(withTarget: self) { page in
            page.replaceDrawing(before.drawing, layerID: layerID, actionName: actionName)
        }
        undo?.setActionName(actionName)
        syncStrokesFromCanvas()
    }

    /// このページの手書きの線を全部消す（全部のレイヤー。元に戻せる）。キャンバスが無ければ何もしない。
    func clearInk() {
        let targets = layerSettings.inkLayers.map(\.id).filter { inkCanvases[$0]?.drawing.strokes.isEmpty == false }
        guard !targets.isEmpty else { return }
        for id in targets {
            replaceDrawing(PKDrawing(), layerID: id, actionName: "ページを消去")
        }
    }

    // MARK: ページの外（フリーボード）

    /// ペンのタッチは、標準の文字の選択（VisionKit）の面に渡さず、その下のキャンバスへ通す（ペンは必ず書く）。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        #if !targetEnvironment(macCatalyst)
        if liveText != nil, let touches = event?.allTouches, touches.contains(where: { $0.type == .pencil }) {
            guard self.point(inside: point, with: event), isUserInteractionEnabled, !isHidden else { return nil }
            for sub in subviews.reversed() where !Self.isLiveTextView(sub) {
                guard !sub.isHidden, sub.alpha > 0.01, sub.isUserInteractionEnabled else { continue }
                if let hit = sub.hitTest(sub.convert(point, from: self), with: event) { return hit }
            }
            return self
        }
        #endif
        return super.hitTest(point, with: event)
    }

    /// ページの外に広げた所も、触れる所にする（キャンバス・画像・テキストはページの枠の外まで載る）。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        guard boardRect != CGRect(origin: .zero, size: imageSize), !hidesOwnWriting else { return false }
        return viewRect(for: boardRect).contains(point)
    }
}

extension PageCanvasView: @preconcurrency UIEditMenuInteractionDelegate {}

/// 元に戻す履歴に PKDrawing を持たせるための箱。
private struct DrawingBox: @unchecked Sendable {
    let drawing: PKDrawing
}

extension PageCanvasView: UIGestureRecognizerDelegate {
    /// テキストを打っている欄の中の指・ペンシル（カーソルを動かす・文字を選ぶ）は、ページのジェスチャーに渡さない。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let editor = textLayer.editor, !editor.isHidden, let view = touch.view else { return true }
        return !view.isDescendant(of: editor)
    }

    /// 物（暗記マーカー・画像など）の長押しが先。PencilKit のキャンバスの長押し（「すべてを選択・空白を挿入」の
    /// メニュー）は、物の長押しが失敗した時だけ動く。前は、物の「削除」が一瞬出たあと、キャンバスのメニューに替わっていた。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === itemPressGesture,
              otherGestureRecognizer is UILongPressGestureRecognizer,
              let view = otherGestureRecognizer.view, view !== self else { return false }
        var v: UIView? = view
        while let current = v, current !== self {
            if current is PKCanvasView { return true }
            v = current.superview
        }
        return false
    }
}

// MARK: - テキストボックスの長押しメニュー

extension PageCanvasView {
    fileprivate func textMenu() -> UIMenu {
        guard let note = textLayer.selectedNote else { return UIMenu(children: []) }
        var style = TextStyleSettings(from: note)
        let apply: (TextStyleSettings) -> Void = { [weak self] s in self?.textLayer.applyStyle(s) }
        let sizes = TextStyleSettings.sizePresets.map { preset in
            UIAction(title: preset.name, state: note.fontSize == preset.size ? .on : .off) { _ in
                style.fontSize = preset.size
                apply(style)
            }
        }
        let colors = TextStyleSettings.colorPresets.map { preset in
            UIAction(title: preset.name, image: NoteEditorViewController.swatch(preset.argb), state: note.color == preset.argb ? .on : .off) { _ in
                style.color = preset.argb
                apply(style)
            }
        }
        let aligns = TextStyleSettings.alignNames.indices.map { index in
            UIAction(title: TextStyleSettings.alignNames[index], image: UIImage(systemName: TextStyleSettings.alignSymbols[index]),
                     state: note.align == index ? .on : .off) { _ in
                style.align = index
                apply(style)
            }
        }
        let boxes = TextStyleSettings.boxNames.indices.map { index in
            UIAction(title: TextStyleSettings.boxNames[index], state: note.boxStyle == index ? .on : .off) { _ in
                style.boxStyle = index
                apply(style)
            }
        }
        return UIMenu(children: [
            UIAction(title: "編集", image: UIImage(systemName: "character.cursor.ibeam")) { [weak self] _ in
                self?.textLayer.beginEditing(note.id)
            },
            UIMenu(title: "大きさ", image: UIImage(systemName: "textformat.size"), children: sizes),
            UIMenu(title: "色", image: UIImage(systemName: "paintpalette"), children: colors),
            UIAction(title: "太字", image: UIImage(systemName: "bold"), state: note.bold ? .on : .off) { _ in
                style.bold.toggle()
                apply(style)
            },
            UIMenu(title: "揃え", image: UIImage(systemName: "text.alignleft"), children: aligns),
            UIMenu(title: "箱", image: UIImage(systemName: "square.dashed"), children: boxes),
            UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.textLayer.deleteSelected()
            },
        ])
    }
}


// MARK: iOS 標準の文字の選択（Live Text）

#if !targetEnvironment(macCatalyst)
/// ページの元の画像（PDF・スキャン）の文字を、iOS 標準のやり方で選べるようにする（VisionKit の ImageAnalysisInteraction）。
/// 指の長押しで単語が選ばれ、両端のつまみで範囲を変えられ、標準のメニュー（コピー・調べる・翻訳・共有など）が出る。
/// 前はアプリ独自の読み取り画面を開いていた（12/21 に標準へ変えた）。ペンの長押しでは選ばない（書くのと重なるため）。
/// 書き方は EditorTools/LiveTextSelection.swift（「文字をなぞって選ぶ」）と同じ。
@MainActor
private enum LiveTextShared {
    static let analyzer = ImageAnalyzer()
}

/// 読む絵を Task に渡すための箱。
private struct PageLiveTextImage: @unchecked Sendable {
    let image: UIImage
}

extension PageCanvasView: @preconcurrency ImageAnalysisInteractionDelegate {
    /// 標準の選択をページに置く（文字を読み終えるまでは何もしない）。指のタッチだけで動かす。
    fileprivate func installLiveText() {
        guard ImageAnalyzer.isSupported, liveText == nil else { return }
        ownGestures = Set((gestureRecognizers ?? []).map(ObjectIdentifier.init))
        let interaction = ImageAnalysisInteraction()
        interaction.delegate = self
        interaction.preferredInteractionTypes = []
        addInteraction(interaction)
        liveText = interaction
        // ペンを近づけたら、標準の選択を止める（ペンで書くのを最優先）。離して少ししたら戻す。
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handlePencilHover(_:)))
        hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        addGestureRecognizer(hover)
        ownGestures.insert(ObjectIdentifier(hover))
        restrictLiveTextToFinger()
    }

    /// 背景の絵の文字を読む（ページが出た時。読み終わったら指で選べる）。
    fileprivate func analyzeLiveText(_ image: CGImage?) {
        guard let interaction = liveText else { return }
        liveTextToken += 1
        let token = liveTextToken
        liveTextImage = image
        interaction.resetTextSelection()
        interaction.preferredInteractionTypes = []
        interaction.analysis = nil
        guard let image else { return }
        let box = PageLiveTextImage(image: UIImage(cgImage: image))
        var configuration = ImageAnalyzer.Configuration([.text])
        configuration.locales = ["ja-JP", "en-US"]
        let request = configuration
        Task { @MainActor [weak self] in
            // 文字の読み取り（Vision）は重い。スクロールの最中や、画面の外（先に背景を敷いておく上下のページ）では読まず、
            // スクロールが止まって画面に見えている時だけ読む（12/22「PDF が重い」: 敷くたびに全部のページを読んでいた）。
            try? await Task.sleep(nanoseconds: 600_000_000)
            while true {
                guard let self, self.liveTextToken == token, self.window != nil else { return }
                if self.isOnScreenAndStill { break }
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            guard let self, self.liveTextToken == token else { return }
            let analysis = try? await LiveTextShared.analyzer.analyze(box.image, configuration: request)
            guard self.liveTextToken == token, let analysis, let interaction = self.liveText else { return }
            interaction.analysis = analysis
            interaction.preferredInteractionTypes = self.pencilHovering ? [] : .textSelection
            self.restrictLiveTextToFinger()
        }
    }

    /// 画面に見えていて、外側のスクロール（めくり・拡大）が止まっているか。
    fileprivate var isOnScreenAndStill: Bool {
        guard let window else { return false }
        let frame = convert(bounds, to: window)
        guard frame.intersects(window.bounds) else { return false }
        var view = superview
        while let current = view {
            if let scroll = current as? UIScrollView,
               scroll.isDragging || scroll.isDecelerating || scroll.isZooming || scroll.isTracking {
                return false
            }
            view = current.superview
        }
        return true
    }

    /// 標準の選択が付けた手の認識を、指のタッチだけにする（ペンのタッチで選択が始まらないように）。
    fileprivate func restrictLiveTextToFinger() {
        let finger = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        for gesture in gestureRecognizers ?? [] where !ownGestures.contains(ObjectIdentifier(gesture)) {
            gesture.allowedTouchTypes = finger
        }
        func walk(_ view: UIView) {
            for sub in view.subviews {
                if Self.isLiveTextView(sub) {
                    for gesture in sub.gestureRecognizers ?? [] { gesture.allowedTouchTypes = finger }
                    for inner in sub.subviews { walk(inner) }
                    for gesture in sub.subviews.flatMap({ $0.gestureRecognizers ?? [] }) { gesture.allowedTouchTypes = finger }
                }
            }
        }
        walk(self)
    }

    /// 標準の選択（VisionKit）が置いた面か（クラスの名前で見る）。
    static func isLiveTextView(_ view: UIView) -> Bool {
        let name = String(describing: type(of: view))
        return name.hasPrefix("VK") || name.contains("ImageAnalysis") || name.contains("LiveText")
    }

    @objc fileprivate func handlePencilHover(_ gesture: UIHoverGestureRecognizer) {
        guard let interaction = liveText else { return }
        switch gesture.state {
        case .began, .changed:
            guard !pencilHovering else { return }
            pencilHovering = true
            interaction.resetTextSelection()
            interaction.preferredInteractionTypes = []
        default:
            pencilHovering = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, !self.pencilHovering, let interaction = self.liveText, interaction.analysis != nil else { return }
                interaction.preferredInteractionTypes = .textSelection
                self.restrictLiveTextToFinger()
            }
        }
    }

    /// 背景の絵は、ページの枠いっぱいに引き伸ばして描いている（scaleToFill）。
    func contentsRect(for interaction: ImageAnalysisInteraction) -> CGRect {
        CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    func interaction(_ interaction: ImageAnalysisInteraction, shouldBeginAt point: CGPoint,
                     for interactionType: ImageAnalysisInteraction.InteractionTypes) -> Bool {
        // ペンを近づけている時・背景を隠している時・物（付箋・文字・画像）の上・文字を打つ道具・暗記マーカーの道具の時は選ばない。
        guard !pencilHovering, !backgroundView.isHidden else { return false }
        return !hasMenuItem(at: point) && !isTextTool && !isMarkerTool
    }

    /// 標準のメニューの「調べる」「翻訳」などのシートを出す画面。
    /// 「調べる」のシートが出たら、選んでいた語を「わからなかった単語」として単語帳に入れる（12/21）。
    /// 標準のメニュー自体には項目を足せない（VisionKit の選択には iPad でメニューを変える口が無い）ので、
    /// 出てくるシートの種類を見て記録する。シートの見た目と動きは標準のまま。
    func presentingViewController(for interaction: ImageAnalysisInteraction) -> UIViewController? {
        guard let host = delegate as? UIViewController else { return nil }
        let presenter = LiveTextPresenter.attached(to: host)
        presenter.onPresent = { [weak interaction] controller in
            guard LiveTextPresenter.isLookUp(controller), let interaction else { return }
            let word = interaction.selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { return }
            LookupWordCards.add(word, context: word)
        }
        return presenter
    }

}
/// 標準の選択のシートを出すための、見えない子の画面（出すシートの種類を見るため）。
@MainActor
final class LiveTextPresenter: UIViewController {
    var onPresent: (@MainActor (UIViewController) -> Void)?

    static func attached(to host: UIViewController) -> LiveTextPresenter {
        if let existing = host.children.first(where: { $0 is LiveTextPresenter }) as? LiveTextPresenter {
            return existing
        }
        let presenter = LiveTextPresenter()
        host.addChild(presenter)
        presenter.view.frame = .zero
        presenter.view.isUserInteractionEnabled = false
        host.view.addSubview(presenter.view)
        presenter.didMove(toParent: host)
        return presenter
    }

    override func present(_ viewControllerToPresent: UIViewController, animated flag: Bool, completion: (() -> Void)? = nil) {
        onPresent?(viewControllerToPresent)
        super.present(viewControllerToPresent, animated: flag, completion: completion)
    }

    /// 「調べる」（辞書）のシートか。クラスの名前で見る（翻訳・共有は入れない）。
    static func isLookUp(_ controller: UIViewController) -> Bool {
        var all = [controller]
        if let navigation = controller as? UINavigationController { all += navigation.viewControllers }
        return all.contains { vc in
            let name = String(describing: type(of: vc)).lowercased()
            return vc is UIReferenceLibraryViewController
                || ["lookup", "reference", "parsec", "dictionary"].contains { name.contains($0) }
        }
    }
}
#endif
