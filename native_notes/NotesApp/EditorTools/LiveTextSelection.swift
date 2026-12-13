import UIKit
#if !targetEnvironment(macCatalyst)
@preconcurrency import VisionKit
#endif

// 文字をなぞって選ぶ（Live Text）。プリントの写真・PDF の背景の文字を、システムの文字選択（コピー・調べる・翻訳）で選べる。
//
// - 「⋯ › 書き込み › 文字をなぞって選ぶ」で入れ・切り。入れている間は、見えているページの上に透明の面を重ね、
//   VisionKit の ImageAnalysisInteraction を載せる（線は描けない。上に「文字を選ぶ」と終了）。
// - 背景の絵（PageCanvasView.backgroundImage）を ImageAnalyzer で読む。背景の絵が細かく描き直されたら読み直す。
//   背景の無い白紙・テンプレートのページには載せない。
// - Mac（Mac Catalyst）と、Live Text の使えない端末では出さない。

@MainActor
final class LiveTextController {
    private weak var editor: NoteEditorViewController?
    private(set) var isOn = false
    private let banner = PageModeFloatingBar()
    /// 入れ・切りが変わった時（ツールの状態を描き直す）。
    var onChange: (@MainActor () -> Void)?
    #if !targetEnvironment(macCatalyst)
    private lazy var analyzer = ImageAnalyzer()
    #endif

    init(editor: NoteEditorViewController) {
        self.editor = editor
    }

    /// この端末で使えるか。
    static var isSupported: Bool {
        #if targetEnvironment(macCatalyst)
        return false
        #else
        return ImageAnalyzer.isSupported
        #endif
    }

    func setOn(_ on: Bool) {
        let next = on && Self.isSupported
        guard next != isOn else { return }
        isOn = next
        sync()
        updateBanner()
        onChange?()
    }

    /// 見えているページが変わった時（updateVisiblePages の後）。
    func pagesDidUpdate() {
        guard isOn else { return }
        sync()
    }

    private func updateBanner() {
        guard let editor else { return }
        guard isOn else {
            banner.hide()
            return
        }
        banner.configure(
            text: "文字を選ぶ: プリント・PDF の文字をなぞって選べます",
            symbol: "text.viewfinder",
            buttons: [PageModeFloatingBar.Button(title: "終了", symbol: nil, label: "文字を選ぶのを終える") { [weak self] in
                self?.setOn(false)
            }]
        )
        banner.show(in: editor.view, edge: .top)
    }

    /// 見えているページに選ぶ面を載せる（切った時・背景の無いページ・外れたページからは外す）。
    private func sync() {
        #if !targetEnvironment(macCatalyst)
        guard let editor else { return }
        for page in editor.pageViews {
            let existing = page.subviews.compactMap { $0 as? LiveTextOverlayView }.first
            guard isOn, page.isAttached, let image = page.backgroundImage else {
                existing?.removeFromSuperview()
                continue
            }
            let overlay = existing ?? LiveTextOverlayView(frame: page.bounds)
            if existing == nil { page.addSubview(overlay) }
            overlay.frame = page.bounds
            if page.subviews.last !== overlay { page.bringSubviewToFront(overlay) }
            if overlay.analyzedImage !== image { analyze(image, into: overlay) }
        }
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    private func analyze(_ image: CGImage, into overlay: LiveTextOverlayView) {
        overlay.analyzedImage = image
        overlay.token += 1
        let token = overlay.token
        let box = LiveTextImageBox(image: UIImage(cgImage: image))
        var configuration = ImageAnalyzer.Configuration([.text])
        configuration.locales = ["ja-JP", "en-US"]
        let request = configuration
        Task { @MainActor [weak self, weak overlay] in
            guard let self else { return }
            let analysis = try? await self.analyzer.analyze(box.image, configuration: request)
            guard let overlay, overlay.token == token, let analysis else { return }
            overlay.interaction.analysis = analysis
            overlay.interaction.preferredInteractionTypes = [.textSelection, .dataDetectors]
        }
    }
    #endif
}

#if !targetEnvironment(macCatalyst)
/// ページの上に重ねる透明の面（ページ全体が背景の絵と同じ並び）。
@MainActor
final class LiveTextOverlayView: UIView, @preconcurrency ImageAnalysisInteractionDelegate {
    let interaction = ImageAnalysisInteraction()
    /// 読んだ背景の絵（描き直されたら読み直す）。
    var analyzedImage: CGImage?
    /// 読むたびに増やす（古い読み取りの結果を当てない）。
    var token = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        isAccessibilityElement = false
        interaction.delegate = self
        interaction.preferredInteractionTypes = []
        addInteraction(interaction)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// 背景の絵は、ページの枠いっぱいに引き伸ばして描いている（scaleToFill）。
    func contentsRect(for interaction: ImageAnalysisInteraction) -> CGRect {
        CGRect(x: 0, y: 0, width: 1, height: 1)
    }
}
#endif

/// 読む絵を Task に渡すための箱。
private struct LiveTextImageBox: @unchecked Sendable {
    let image: UIImage
}
