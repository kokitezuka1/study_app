import UIKit

/// 苦手ヒートマップ（今のアプリの「苦手ヒートマップ」と同じ）。
/// 暗記マーカーの付箋のうち、まちがえたことがあるもの（復習の記録 ng > 0）の所を赤くにじませる。
/// まちがえた割合が高いほど濃い。表示だけで、ノートには何も書かない。
/// オン・オフはアプリ全体で1つ。ノートを閉じると消す（editorWillDisappear。今のアプリもノートを開き直すと消える）。
enum WeakHeatmap {
    /// オン・オフが変わった時（開いているページが描き直す）。
    static let didChange = Notification.Name("notes.weakHeatmap.didChange")

    @MainActor private(set) static var isOn = false

    @MainActor
    static func setOn(_ on: Bool) {
        guard isOn != on else { return }
        isOn = on
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// 編集画面が閉じる時に消す（ノートを閉じる・別のノートに替える）。上に別の画面を出しただけでは消さない。
    @MainActor
    static func editorWillDisappear(_ editor: UIViewController) {
        let closing = editor.isMovingFromParent || editor.isBeingDismissed
            || editor.navigationController?.isBeingDismissed == true
        if closing { setOn(false) }
    }

    /// にじませる所1つ（画像座標）。
    struct Spot: Equatable, Sendable {
        var rect: CGRect
        /// 濃さ（0.18〜0.60）。
        var strength: Double
    }

    /// まちがえた付箋ごとの、にじませる所（Dart の _heatmapOverlay と同じ計算）。
    /// 枠はページの幅の 2.5% だけ広げる。濃さは 0.18 ＋ まちがえた割合 × 0.42（0.18〜0.60）。
    static func spots(stickers: [MarkerSticker], pageWidth: Double) -> [Spot] {
        let inflate = CGFloat(pageWidth * 0.025)
        return stickers.compactMap { sticker in
            let record = StickerRecord(sticker: sticker)
            guard record.wrong > 0 else { return nil }
            let attempts = record.correct + record.wrong
            let rate = attempts == 0 ? 0 : Double(record.wrong) / Double(attempts)
            let strength = min(max(0.18 + rate * 0.42, 0.18), 0.60)
            return Spot(rect: sticker.rect.insetBy(dx: -inflate, dy: -inflate), strength: strength)
        }
    }

    /// まちがえたことのある付箋の数（メニューに出す・押せるかを決める）。
    static func weakStickerCount(in document: StudyDocument) -> Int {
        document.pages.reduce(0) { total, page in
            total + page.stickers.filter { StickerRecord(sticker: $0).wrong > 0 }.count
        }
    }

    /// エディタの「⋯」に入れる切り替え。苦手の付箋が無いノートでは押せない。
    @MainActor
    static func menuAction(document: StudyDocument) -> UIAction {
        let count = weakStickerCount(in: document)
        return UIAction(
            title: "苦手ヒートマップ",
            subtitle: count > 0 ? "まちがえた付箋 \(count)枚の所を赤く" : "まちがえた付箋がまだありません",
            image: UIImage(systemName: "flame"),
            attributes: count > 0 || isOn ? [] : .disabled,
            state: isOn ? .on : .off
        ) { _ in
            WeakHeatmap.setOn(!WeakHeatmap.isOn)
        }
    }
}

/// 苦手ヒートマップの絵（ページの上の、付箋の下の層。触れない）。
@MainActor
final class WeakHeatmapView: UIView {
    /// にじませる所（画像座標）。
    var spots: [WeakHeatmap.Spot] = [] {
        didSet { if spots != oldValue { setNeedsDisplay() } }
    }

    /// 画像座標 → この枠の pt。
    var scale: CGFloat = 1 {
        didSet { if scale != oldValue { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        isHidden = true
        accessibilityIdentifier = "weakHeatmap"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), !spots.isEmpty else { return }
        let k = scale
        for spot in spots {
            let r = CGRect(x: spot.rect.minX * k, y: spot.rect.minY * k, width: spot.rect.width * k, height: spot.rect.height * k)
            let strength = CGFloat(spot.strength)
            let path = UIBezierPath(roundedRect: r, cornerRadius: min(18, r.height / 2))
            // 外へにじむ光（Dart の BoxShadow: blur 24・広がり 6）と、中の薄い塗り。
            context.saveGState()
            context.setShadow(offset: .zero, blur: 24, color: UIColor.systemRed.withAlphaComponent(strength).cgColor)
            UIColor.systemRed.withAlphaComponent(strength * 0.35).setFill()
            UIBezierPath(roundedRect: r.insetBy(dx: -6, dy: -6), cornerRadius: min(24, r.height / 2 + 6)).fill()
            context.restoreGState()
            UIColor.systemRed.withAlphaComponent(strength * 0.2).setFill()
            path.fill()
        }
    }
}
