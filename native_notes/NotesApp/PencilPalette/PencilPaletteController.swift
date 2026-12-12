import UIKit
import UIKit.UIGestureRecognizerSubclass

/// パレットが使うエディタの口。エディタ（NoteEditorViewController）が守る。
@MainActor
protocol PencilPaletteHost: AnyObject {
    /// 今の道具。
    var pencilCurrentTool: PencilToolID { get }
    /// ペンケースのペン（ペンケースの順。パレットに出す本数は controller が選ぶ）。
    var pencilPens: [PencilPenItem] { get }
    /// 暗記マーカーの今の色（ARGB）。
    var pencilMarkerColor: Int { get }
    /// 道具を選ぶ（ペンなら、そのペンに切り替える）。
    func pencilSelectTool(_ tool: PencilToolID)
    var pencilCanUndo: Bool { get }
    var pencilCanRedo: Bool { get }
    func pencilUndo()
    func pencilRedo()
    /// 「囲んで質問」を出すか（AI が使えない時は false）。
    var pencilCanCircleAsk: Bool { get }
    /// 「囲んで質問」を始める。
    func pencilStartCircleAsk()
    /// 今のペンの太さ・濃さ（ペンでない時は、最後に使ったペン。ペンが無ければ nil）。
    var pencilInkAttributes: PencilInkAttributes? { get }
    func pencilSetPenSize(_ size: Double)
    func pencilSetPenOpacity(_ opacity: Double)
    /// パレットを出す直前（打っているテキストを確定するなど）。
    func pencilPaletteWillShow()
}

extension PencilPaletteHost {
    var pencilCanCircleAsk: Bool { true }
    func pencilPaletteWillShow() {}
}

/// Apple Pencil を握った・ダブルタップしたときの動きと、ペン先の近くに出すパレットを受け持つ。
/// エディタは UIPencilInteractionDelegate の2つのメソッドから handleSqueeze / handleTap を呼ぶだけ。
@MainActor
final class PencilPaletteController: NSObject, UIGestureRecognizerDelegate {
    weak var host: PencilPaletteHost?
    /// パレットに出すペンの本数（多い時は最近使ったものを選ぶ）。
    var maxPens = 5
    /// アプリの設定（テストで差し替える）。
    var settingsProvider: @MainActor () -> PencilPaletteSettings = { PencilPaletteSettings.load() }
    /// システムの設定（テストで差し替える）。
    var systemSqueezeAction: @MainActor () -> PencilSystemAction = { PencilSystemAction(UIPencilInteraction.preferredSqueezeAction) }
    var systemTapAction: @MainActor () -> PencilSystemAction = { PencilSystemAction(UIPencilInteraction.preferredTapAction) }

    private(set) var history = PencilToolHistory()
    private weak var containerView: UIView?
    private(set) var palette: PencilPaletteView?
    /// 最後にペンシルが触れた所（containerView の座標）。ホバーしていない時の置き場所に使う。
    private(set) var lastPencilTouch: CGPoint?
    private var touchObserver: PencilPaletteTouchObserver?
    private var feedback: UICanvasFeedbackGenerator?

    var isPaletteShown: Bool { palette != nil }

    init(host: PencilPaletteHost? = nil) {
        self.host = host
        super.init()
    }

    // MARK: つなぐ

    /// パレットを載せる画面（エディタの view。UIPencilInteraction を付けた view と同じ）につなぐ。
    /// 画面へのタッチを見張り（描き始め・外のタップで閉じる、最後のペンシルの位置を覚える）。何度呼んでもよい。
    func attach(to view: UIView) {
        if containerView === view, touchObserver != nil { return }
        if let old = touchObserver { old.view?.removeGestureRecognizer(old) }
        containerView = view
        let observer = PencilPaletteTouchObserver(target: nil, action: nil)
        observer.onTouchDown = { [weak self] touch in self?.touchDown(touch) }
        observer.cancelsTouchesInView = false
        observer.delaysTouchesBegan = false
        observer.delaysTouchesEnded = false
        observer.requiresExclusiveTouchType = false
        observer.delegate = self
        view.addGestureRecognizer(observer)
        touchObserver = observer
        feedback = UICanvasFeedbackGenerator(view: view)
    }

    /// 道具が変わった時に呼ぶ（エディタの refreshTool から）。「ひとつ前の道具」と「最近のペン」のため。
    func toolDidChange() {
        guard let host else { return }
        history.record(host.pencilCurrentTool)
    }

    // MARK: Apple Pencil から

    func handleSqueeze(_ squeeze: UIPencilInteraction.Squeeze, in view: UIView) {
        attach(to: view)
        toolDidChange()
        let route = PencilSqueezeRouter.routeSqueeze(
            phase: Self.phase(squeeze.phase),
            system: systemSqueezeAction(),
            setting: settingsProvider().squeeze,
            state: gestureState
        )
        perform(route, hoverLocation: squeeze.hoverPose?.location, barrel: squeeze.hoverPose?.azimuthUnitVector, in: view)
    }

    func handleTap(_ tap: UIPencilInteraction.Tap, in view: UIView) {
        attach(to: view)
        toolDidChange()
        let route = PencilSqueezeRouter.routeTap(
            system: systemTapAction(),
            setting: settingsProvider().tap,
            state: gestureState
        )
        perform(route, hoverLocation: tap.hoverPose?.location, barrel: tap.hoverPose?.azimuthUnitVector, in: view)
    }

    private var gestureState: PencilGestureState {
        PencilGestureState(isPaletteShown: isPaletteShown, isEraserActive: host?.pencilCurrentTool.isEraser ?? false)
    }

    private static func phase(_ phase: UIPencilInteraction.Phase) -> PencilGesturePhase {
        switch phase {
        case .began: .began
        case .changed: .changed
        case .ended: .ended
        case .cancelled: .cancelled
        @unknown default: .cancelled
        }
    }

    /// 決めたことをする（テストからも呼ぶ）。hoverLocation・barrel は view の座標。
    func perform(_ route: PencilRoute, hoverLocation: CGPoint?, barrel: CGVector?, in view: UIView) {
        switch route {
        case .ignore:
            break
        case .dismissPalette:
            dismiss()
        case .showPalette(let mode):
            show(mode: mode, hoverLocation: hoverLocation, barrel: barrel, in: view)
        case .selectEraser:
            select(.eraser, feedbackAt: hoverLocation)
        case .previousTool:
            guard let host else { return }
            select(previousTool(from: host.pencilCurrentTool, host: host), feedbackAt: hoverLocation)
        }
    }

    /// ひとつ前の道具。履歴が無ければ、消しゴムからは最初のペン、ほかからは消しゴム（今までの動きと同じ）。
    private func previousTool(from current: PencilToolID, host: PencilPaletteHost) -> PencilToolID {
        if let previous = history.previous(from: current), isAvailable(previous, host: host) { return previous }
        if current.isEraser, let first = host.pencilPens.first { return .pen(first.id) }
        return .eraser
    }

    private func isAvailable(_ tool: PencilToolID, host: PencilPaletteHost) -> Bool {
        guard let id = tool.penID else { return true }
        return host.pencilPens.contains { $0.id == id }
    }

    private func select(_ tool: PencilToolID, feedbackAt location: CGPoint?) {
        guard let host else { return }
        history.record(host.pencilCurrentTool)
        host.pencilSelectTool(tool)
        history.record(host.pencilCurrentTool)
        playFeedback(at: location)
    }

    // MARK: パレット

    private func show(mode requested: PencilPaletteMode, hoverLocation: CGPoint?, barrel: CGVector?, in view: UIView) {
        guard let host else { return }
        attach(to: view)
        dismiss(animated: false)
        host.pencilPaletteWillShow()

        let attributes = host.pencilInkAttributes
        let mode: PencilPaletteMode = (requested == .inkAttributes && attributes == nil) ? .colors : requested
        let allPens = host.pencilPens
        let chosenIDs = PencilToolHistory.palettePens(
            allIDs: allPens.map(\.id),
            recent: history.recentPenIDs,
            current: host.pencilCurrentTool.penID,
            limit: maxPens
        )
        let pens = chosenIDs.compactMap { id in allPens.first { $0.id == id } }
        let content = PencilPaletteView.Content(
            mode: mode,
            pens: pens,
            currentTool: host.pencilCurrentTool,
            markerColor: host.pencilMarkerColor,
            canUndo: host.pencilCanUndo,
            canRedo: host.pencilCanRedo,
            canCircleAsk: host.pencilCanCircleAsk,
            inkAttributes: mode == .inkAttributes ? attributes : nil
        )

        let area = view.bounds.inset(by: view.safeAreaInsets)
        let anchor = hoverLocation ?? PencilPalettePlacement.fallbackAnchor(lastPencilTouch: lastPencilTouch, bounds: area)
        let palette = PencilPaletteView(content: content, maxWidth: area.width)
        palette.onSelect = { [weak self] item in self?.paletteDidSelect(item) }
        palette.onSizeChange = { [weak self] size in self?.host?.pencilSetPenSize(size) }
        palette.onOpacityChange = { [weak self] opacity in self?.host?.pencilSetPenOpacity(opacity) }
        palette.onEscape = { [weak self] in self?.dismiss() }

        let size = palette.fittingSize()
        let frame = PencilPalettePlacement.frame(size: size, anchor: anchor, barrel: barrel, bounds: area)
        palette.frame = frame
        view.addSubview(palette)
        self.palette = palette

        if UIAccessibility.isReduceMotionEnabled {
            palette.alpha = 0
            UIView.animate(withDuration: 0.15) { palette.alpha = 1 }
        } else {
            // ペン先から飛び出すように、ペン先の側から大きくなる。
            let dx = (anchor.x - frame.midX) * 0.6
            let dy = (anchor.y - frame.midY) * 0.6
            palette.alpha = 0
            palette.transform = CGAffineTransform(translationX: dx, y: dy).scaledBy(x: 0.4, y: 0.4)
            UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0.6,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                palette.alpha = 1
                palette.transform = .identity
            }
        }
        playFeedback(at: anchor)
        UIAccessibility.post(notification: .screenChanged, argument: palette)
    }

    /// パレットを閉じる（外をタップ・描き始め・もう一度握る・項目を選んだ時。エディタからは画面を閉じる時・回転の時）。
    func dismiss(animated: Bool = true) {
        guard let palette else { return }
        self.palette = nil
        palette.isUserInteractionEnabled = false
        UIAccessibility.post(notification: .screenChanged, argument: nil)
        if !animated {
            palette.removeFromSuperview()
        } else if UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.12, animations: {
                palette.alpha = 0
            }, completion: { _ in
                palette.removeFromSuperview()
            })
        } else {
            UIView.animate(withDuration: 0.16, delay: 0, options: [.beginFromCurrentState, .curveEaseIn], animations: {
                palette.alpha = 0
                palette.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
            }, completion: { _ in
                palette.removeFromSuperview()
            })
        }
    }

    private func paletteDidSelect(_ item: PencilPaletteView.Item) {
        guard let host else { return }
        let location = palette.flatMap { palette in
            palette.button(for: item).map { button in button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: containerView) }
        }
        switch item {
        case .undo, .redo:
            // 続けて何回も押せるように、元に戻す・やり直すでは閉じない。
            if item == .undo { host.pencilUndo() } else { host.pencilRedo() }
            palette?.button(for: .undo)?.isEnabled = host.pencilCanUndo
            palette?.button(for: .redo)?.isEnabled = host.pencilCanRedo
            playFeedback(at: location)
        case .pen(let id):
            select(.pen(id), feedbackAt: location)
            dismiss()
        case .eraser:
            select(.eraser, feedbackAt: location)
            dismiss()
        case .lasso:
            select(.lasso, feedbackAt: location)
            dismiss()
        case .marker:
            select(.marker, feedbackAt: location)
            dismiss()
        case .text:
            select(.text, feedbackAt: location)
            dismiss()
        case .circleAsk:
            playFeedback(at: location)
            dismiss()
            host.pencilStartCircleAsk()
        }
    }

    // MARK: 手ごたえ（Apple Pencil Pro では、ペンの中で小さく震える）

    private func playFeedback(at location: CGPoint?) {
        guard let feedback, let view = containerView else { return }
        let point = location ?? lastPencilTouch ?? CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        feedback.alignmentOccurred(at: point)
    }

    // MARK: タッチの見張り

    private func touchDown(_ touch: UITouch) {
        guard let view = containerView else { return }
        let point = touch.location(in: view)
        if touch.type == .pencil { lastPencilTouch = point }
        if let palette, !palette.frame.contains(point) {
            dismiss()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

/// 画面に何かが触れた瞬間だけを知らせて、すぐ「失敗」になるジェスチャ。ほかの操作（描く・スクロール）を邪魔しない。
@MainActor
final class PencilPaletteTouchObserver: UIGestureRecognizer {
    var onTouchDown: ((UITouch) -> Void)?

    /// ほかのジェスチャを止めない・止められない。
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        for touch in touches {
            onTouchDown?(touch)
        }
        state = .failed
    }
}
