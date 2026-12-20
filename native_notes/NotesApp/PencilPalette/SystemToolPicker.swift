import PencilKit
import UIKit

// Apple Pencil Pro を握ったときに、フリーボード・メモと同じ「Apple標準の道具パレット」を出す。
//
// フリーボードの握ったときの弧（消しゴム・ペン・サインペン・鉛筆・マーカー・クレヨン・万年筆・水彩・定規、
// 端に元に戻す・やり直す、色の輪）は PencilKit の PKToolPicker そのもの。だから自前で描かず、PKToolPicker を
// 「画面には出さないが、握ると出る」状態（iPadOS 26 の PKToolPickerVisibility.hidden）でエディタにつなぐ。
//
// - 道具の正はエディタ（ペンケース・消しゴム・投げ縄・定規）。PKToolPicker はキャンバスに直接つながず、
//   選ばれた道具をエディタに伝えるだけ（キャンバスの道具はエディタの refreshTool が決める）。
// - 弧に出すペンは、ペンケースのペン（同じ順・色・太さ）。ペンケースに無い種類（水彩・クレヨンなど）は
//   フリーボードと同じく弧の後ろに足し、選ぶとその種類のペンで描く（ペンケースには足さない）。
// - 自前の UIPencilInteraction が「握る」を受けると、システムの弧が出なくなる（Apple の説明どおり）。
//   この形のときは、エディタの UIPencilInteraction を「ダブルタップだけ受ける」代わりの delegate に替える。
// - iPadOS 26 より前は、この形を使えない（自前のパレット PencilPaletteController を使う）。

/// Apple標準の道具パレットが使うエディタの口。
@MainActor
protocol SystemToolPickerHost: AnyObject {
    /// 道具パレットをつなぐ先（エディタ。ここか、その中の何かが first responder の間だけ握ると出る）。
    var systemPickerResponder: UIResponder { get }
    /// ペンケースのペン。
    var systemPickerPens: [PenSettings] { get }
    /// 弧の後ろの道具（ペンケースに無い種類）で描いている時の、そのペン。
    var systemPickerTransientPen: PenSettings? { get }
    var systemPickerEraser: EraserSettings { get }
    /// 太さをページの画像の幅で直すための、いま見えているページの幅（画像座標）。
    var systemPickerPageWidth: Double { get }
    /// 今の道具。
    var pencilCurrentTool: PencilToolID { get }
    var systemPickerRulerOn: Bool { get }
    func systemPickerSelectPen(id: String)
    func systemPickerUse(transientPen: PenSettings)
    /// 弧で色・太さを変えた時。opacity は色に透明度がある時だけ。
    func systemPickerUpdatePen(id: String, color: Int, opacity: Double?, size: Double)
    func systemPickerSelectEraser(type: EraserType?)
    func systemPickerSelectLasso()
    func systemPickerSetRuler(_ on: Bool)
    /// 弧の隅のボタン（投げ縄＋きらきら）＝「囲んで質問」。
    func systemPickerCircleAsk()
    /// 暗記マーカーの今の色（弧の付箋の絵の色）。
    var systemPickerMarkerColor: Int { get }
    /// 弧の「付箋」（暗記マーカー）を選んだ。
    func systemPickerSelectMarker()
    /// 弧の「しまえる付箋」を押した。
    func systemPickerInsertFoldingSticky()
}

@MainActor
final class SystemToolPickerBridge: NSObject, PKToolPickerObserver {
    /// フリーボードの弧に並ぶ種類の順（ペンケースに無いものだけ、ペンの後ろに足す）。
    static let freeformInkOrder: [PenType] = [.pen, .ball, .pencil, .highlighter, .crayon, .art, .watercolor]

    /// この iPad で使えるか（握ると出る形は iPadOS 26 から。Mac Catalyst では使わない）。
    nonisolated static var isSupported: Bool {
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    weak var host: SystemToolPickerHost?
    private(set) var picker: PKToolPicker?
    private var kinds: [String: Kind] = [:]
    private var eraserID: String?
    private var lassoID: String?
    private var markerID: String?
    /// 前に組んだペンの形（id と種類の並び。変わったら組み直す）。
    private var builtSignature: [String] = []
    /// 弧から来た変更をエディタに伝えている最中（その結果の pensDidChange で組み直さない）。
    private var isApplyingFromPicker = false
    /// エディタの道具を弧の選択に写している最中（その結果の通知を無視する）。
    private var isSyncing = false

    private enum Kind: Equatable {
        case pen(String)
        case extra(PenType)
        case eraser
        case lasso
        case ruler
        /// 暗記マーカー（付箋）。PencilKit に無い道具なので、自分で作った道具（PKToolPickerCustomItem）で出す。
        case marker
        /// しまえる付箋を貼る（選ぶと貼って、前の道具に戻す。ボタンの代わり）。
        case foldingSticky
    }

    var isActive: Bool { picker != nil }

    init(host: SystemToolPickerHost? = nil) {
        self.host = host
        super.init()
    }

    // MARK: つなぐ・外す

    /// 道具パレットを組んで、エディタにつなぐ（画面には出さず、握ると出る）。
    func activate() {
        guard Self.isSupported, let host else { return }
        rebuild()
        if !host.systemPickerResponder.isFirstResponder {
            host.systemPickerResponder.becomeFirstResponder()
        }
    }

    func deactivate() {
        guard let picker else { return }
        picker.removeObserver(self)
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *), let host {
            let state = host.systemPickerResponder.pencilKitResponderState
            if state.activeToolPicker === picker {
                state.activeToolPicker = nil
                state.toolPickerVisibility = .inactive
            }
        }
        #endif
        self.picker = nil
        kinds = [:]
        builtSignature = []
    }

    /// ペンケースが変わった時。並び・種類が変わったか、エディタの側で色・太さを変えた時は組み直す。
    func pensDidChange() {
        guard isActive, !isApplyingFromPicker else { return }
        rebuild()
    }

    /// 道具が変わった時（エディタの refreshTool から）。弧の選択と定規を合わせ、つながりを保つ。
    func toolDidChange() {
        guard let picker, let host else { return }
        if signature(for: host.systemPickerPens) != builtSignature {
            rebuild()
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        if let id = identifier(for: host.pencilCurrentTool, transient: host.systemPickerTransientPen),
           picker.selectedToolItemIdentifier != id {
            picker.selectedToolItemIdentifier = id
        }
        if picker.isRulerActive != host.systemPickerRulerOn {
            picker.isRulerActive = host.systemPickerRulerOn
        }
    }

    /// テキストを打ち終えた後など、エディタに first responder を戻す（握ると出るようにする）。
    func reclaimFirstResponder() {
        guard isActive, let host, !host.systemPickerResponder.isFirstResponder else { return }
        host.systemPickerResponder.becomeFirstResponder()
    }

    // MARK: 組む

    private func signature(for pens: [PenSettings]) -> [String] {
        pens.map { "\($0.id):\($0.type.rawValue)" }
    }

    private func rebuild() {
        guard let host else { return }
        let old = picker
        old?.removeObserver(self)

        let pens = host.systemPickerPens
        let pageWidth = host.systemPickerPageWidth
        var items: [PKToolPickerItem] = []
        var kinds: [String: Kind] = [:]

        let eraser = PKToolPickerEraserItem(type: host.systemPickerEraser.type.pencilKitType)
        items.append(eraser)
        kinds[eraser.identifier] = .eraser

        for pen in pens {
            let item = PKToolPickerInkingItem(type: pen.type.inkType, color: InkBridge.uiColor(pen.inkColor),
                                              width: CGFloat(pen.width(onPageWidth: pageWidth)),
                                              identifier: "pen.\(pen.id)")
            items.append(item)
            kinds[item.identifier] = .pen(pen.id)
        }

        let covered = Set(pens.map { $0.type.inkType })
        for type in Self.freeformInkOrder where !covered.contains(type.inkType) {
            let pen = host.systemPickerTransientPen?.type == type
                ? host.systemPickerTransientPen!
                : PenSettings.defaults(type, id: Self.transientID(type))
            let item = PKToolPickerInkingItem(type: type.inkType, color: InkBridge.uiColor(pen.inkColor),
                                              width: CGFloat(pen.width(onPageWidth: pageWidth)),
                                              identifier: "extra.\(type.rawValue)")
            items.append(item)
            kinds[item.identifier] = .extra(type)
        }

        let lasso = PKToolPickerLassoItem()
        items.append(lasso)
        kinds[lasso.identifier] = .lasso
        // 握った時の弧にも、付箋（暗記マーカー）と、しまえる付箋を並べる。
        let marker = Self.customItem(identifier: "app.marker", name: "付箋", symbol: "rectangle.fill.on.rectangle.fill",
                                     tint: InkBridge.uiColor(host.systemPickerMarkerColor))
        items.append(marker)
        kinds[marker.identifier] = .marker
        let sticky = Self.customItem(identifier: "app.foldingSticky", name: "しまえる付箋", symbol: "note.text.badge.plus",
                                     tint: UIColor(red: 1, green: 0.88, blue: 0.51, alpha: 1))
        items.append(sticky)
        kinds[sticky.identifier] = .foldingSticky
        let ruler = PKToolPickerRulerItem()
        items.append(ruler)
        kinds[ruler.identifier] = .ruler

        let picker = PKToolPicker(toolItems: items)
        picker.accessoryItem = makeCircleAskItem()
        picker.colorUserInterfaceStyle = .light
        self.kinds = kinds
        eraserID = eraser.identifier
        lassoID = lasso.identifier
        markerID = marker.identifier
        builtSignature = signature(for: pens)
        self.picker = picker

        isSyncing = true
        if let id = identifier(for: host.pencilCurrentTool, transient: host.systemPickerTransientPen) {
            picker.selectedToolItemIdentifier = id
        }
        picker.isRulerActive = host.systemPickerRulerOn
        isSyncing = false
        picker.addObserver(self)

        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            let state = host.systemPickerResponder.pencilKitResponderState
            state.activeToolPicker = picker
            state.toolPickerVisibility = .hidden
        }
        #endif
    }

    private func makeCircleAskItem() -> UIBarButtonItem {
        let image = UIImage(systemName: "lasso.badge.sparkles") ?? UIImage(systemName: "lasso.and.sparkles")
            ?? UIImage(systemName: "lasso")
        let item = UIBarButtonItem(title: nil, image: image, primaryAction: UIAction(title: CircleAsk.title) { [weak self] _ in
            self?.host?.systemPickerCircleAsk()
        })
        item.accessibilityLabel = CircleAsk.title
        return item
    }

    static func transientID(_ type: PenType) -> String { "picker.\(type.rawValue)" }

    private func identifier(for tool: PencilToolID, transient: PenSettings?) -> String? {
        switch tool {
        case .pen(let id):
            if let transient, transient.id == id { return "extra.\(transient.type.rawValue)" }
            return "pen.\(id)"
        case .eraser: return eraserID
        case .lasso: return lassoID
        case .marker: return markerID
        case .text: return nil
        }
    }

    // MARK: PKToolPickerObserver

    func toolPickerSelectedToolItemDidChange(_ toolPicker: PKToolPicker) {
        guard toolPicker === picker, !isSyncing, let host else { return }
        let item = toolPicker.selectedToolItem
        guard let kind = kinds[item.identifier] else { return }
        isApplyingFromPicker = true
        defer { isApplyingFromPicker = false }
        switch kind {
        case .pen(let id):
            if let inking = item as? PKToolPickerInkingItem,
               let pen = host.systemPickerPens.first(where: { $0.id == id }) {
                applyAttributes(of: inking.inkingTool, to: pen) { color, opacity, size in
                    host.systemPickerUpdatePen(id: id, color: color, opacity: opacity, size: size)
                }
            }
            host.systemPickerSelectPen(id: id)
        case .extra(let type):
            var pen = host.systemPickerTransientPen?.type == type
                ? host.systemPickerTransientPen!
                : PenSettings.defaults(type, id: Self.transientID(type))
            if let inking = item as? PKToolPickerInkingItem {
                applyAttributes(of: inking.inkingTool, to: pen) { color, opacity, size in
                    pen.color = color
                    if let opacity { pen.opacity = opacity }
                    pen.size = size
                }
            }
            host.systemPickerUse(transientPen: pen)
        case .eraser:
            let type = (item as? PKToolPickerEraserItem).map { Self.eraserType($0.eraserTool.eraserType) }
            host.systemPickerSelectEraser(type: type)
        case .lasso:
            host.systemPickerSelectLasso()
        case .ruler:
            break
        case .marker:
            host.systemPickerSelectMarker()
        case .foldingSticky:
            // 道具ではなくボタンとして使う: 貼ってから、弧の選びを今の道具へ戻す。
            host.systemPickerInsertFoldingSticky()
            DispatchQueue.main.async { [weak self] in self?.toolDidChange() }
        }
    }

    /// 弧に並べる自分の道具（絵だけの四角い道具）。
    private static func customItem(identifier: String, name: String, symbol: String, tint: UIColor) -> PKToolPickerCustomItem {
        var config = PKToolPickerCustomItem.Configuration(identifier: identifier, name: name)
        config.allowsColorSelection = false
        config.imageProvider = { _ in
            let base = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .regular))
                ?? UIImage(systemName: "square.fill")!
            return base.withTintColor(tint, renderingMode: .alwaysOriginal)
        }
        return PKToolPickerCustomItem(configuration: config)
    }

    func toolPickerIsRulerActiveDidChange(_ toolPicker: PKToolPicker) {
        guard toolPicker === picker, !isSyncing, let host else { return }
        if host.systemPickerRulerOn != toolPicker.isRulerActive {
            host.systemPickerSetRuler(toolPicker.isRulerActive)
        }
    }

    // MARK: 写す

    /// 弧の道具の色・太さを、ペンの形（ARGB・濃さ・太さの単位）に直す。変わっていなければ呼ばない。
    private func applyAttributes(of tool: PKInkingTool, to pen: PenSettings,
                                 _ apply: (_ color: Int, _ opacity: Double?, _ size: Double) -> Void) {
        let pageWidth = host?.systemPickerPageWidth ?? StudyPage.blankWidth
        let argb = InkBridge.argb(from: tool.color)
        let alpha = Double((UInt32(truncatingIfNeeded: argb) >> 24) & 0xFF) / 255
        let color = (0xFF << 24) | (argb & 0x00FF_FFFF)
        let opacity: Double? = pen.type.hasOpacity && alpha < 0.99 ? max(alpha, PenSettings.minOpacity) : nil
        let size = min(max(Double(tool.width) * 500 / max(pageWidth, 1), PenSettings.minSize), PenSettings.maxSize)
        let sameColor = (pen.color & 0x00FF_FFFF) == (color & 0x00FF_FFFF)
        let sameOpacity = opacity == nil || abs((opacity ?? 1) - pen.opacity) < 0.02
        let sameSize = abs(size - pen.size) < 0.05
        guard !(sameColor && sameOpacity && sameSize) else { return }
        apply(color, opacity, size)
    }

    nonisolated static func eraserType(_ type: PKEraserTool.EraserType) -> EraserType {
        switch type {
        case .vector: .stroke
        case .fixedWidthBitmap: .precise
        default: .standard
        }
    }
}

/// エディタの UIPencilInteraction に、Apple標準の道具パレットを使う間だけ付ける代わりの delegate。
/// 「握る」のメソッドを持たないので、握るとシステムの弧が出る。ダブルタップだけ受けて渡す。
@MainActor
final class PencilTapOnlyDelegate: NSObject, UIPencilInteractionDelegate {
    var onTap: (UIPencilInteraction, UIPencilInteraction.Tap) -> Void

    init(onTap: @escaping (UIPencilInteraction, UIPencilInteraction.Tap) -> Void) {
        self.onTap = onTap
        super.init()
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        onTap(interaction, tap)
    }
}
