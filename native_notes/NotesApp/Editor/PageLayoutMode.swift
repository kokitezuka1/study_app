import UIKit

// ページのめくり方（今のアプリの PageTurnMode と、とじ方の rightToLeft）と、そのページの並べ方の計算。
// - 縦スクロール（vertical）: ページを縦につなげて並べる（今までどおり）。
// - 横めくり（horizontal）: 1ページずつ画面に合わせ、指で左右にめくる。
// - 見開き（twoPage）: 横向きの画面で2ページを左右に並べる（縦向きの時は横めくりと同じ1ページずつ）。
// - 右とじ（ノートの `rtl`）: 横めくり・見開きで、次のページが左に来る。見開きでは若いページが右。
// 並べ方の計算はここで（画面から切り離してテストする）。画面への当て方は PageModeController.swift と編集画面。

/// ページのめくり方。値は今のアプリの保存の名前（`pageTurn`）と同じ。
enum PageTurnMode: String, CaseIterable, Equatable, Sendable {
    case horizontal, vertical, twoPage

    var title: String {
        switch self {
        case .vertical: "縦スクロール"
        case .horizontal: "横めくり"
        case .twoPage: "見開き"
        }
    }

    var symbolName: String {
        switch self {
        case .vertical: "arrow.up.and.down"
        case .horizontal: "arrow.left.and.right"
        case .twoPage: "book.pages"
        }
    }

    /// メニューの並び。
    static let menuOrder: [PageTurnMode] = [.vertical, .horizontal, .twoPage]

    /// 1ページ（見開き）ずつ横に並べるか。
    var isPaged: Bool { self != .vertical }

    /// 画面の形に合わせた、実際に使う並べ方。見開きは横長の画面の時だけ（縦長なら1ページずつ）。
    /// プレゼンテーションの間は、縦スクロールでも1ページずつにする。
    func effective(viewport: CGSize, presenting: Bool) -> PageTurnMode {
        switch self {
        case .vertical: return presenting ? PageTurnMode.horizontal : PageTurnMode.vertical
        case .horizontal: return .horizontal
        case .twoPage: return viewport.width > viewport.height ? PageTurnMode.twoPage : PageTurnMode.horizontal
        }
    }
}

/// めくり方の保存（ノートごとは `extra["pageTurn"]`・`extra["rtl"]`、既定はこの端末で。今のアプリと同じ）。
enum PageTurnSettings {
    /// ノートのめくり方のキー（今のアプリの toJson と同じ）。
    static let noteKey = "pageTurn"
    /// 右とじのキー（true のときだけ書く）。
    static let rightToLeftKey = "rtl"
    /// 既定のめくり方（この端末だけ。今のアプリの pageTurnDefault）。
    static let defaultKey = "notes.editor.pageTurnDefault"
    static let didChange = Notification.Name("PageTurnSettings.didChange")
    /// めくり方を決めていないノートの既定。今のアプリは横めくりだったが、このアプリは縦スクロールで始めたので縦のまま。
    static let fallback = PageTurnMode.vertical

    /// ノートで決めためくり方（決めていない・読めない値なら nil。今のアプリの fromName と同じ）。
    static func noteMode(_ extra: [String: FlutterJSON]) -> PageTurnMode? {
        guard case .string(let name)? = extra[noteKey] else { return nil }
        return PageTurnMode(rawValue: name)
    }

    /// ノートのめくり方を書く（nil で外して既定に従う）。
    static func setNoteMode(_ mode: PageTurnMode?, in extra: inout [String: FlutterJSON]) {
        if let mode {
            extra[noteKey] = .string(mode.rawValue)
        } else {
            extra.removeValue(forKey: noteKey)
        }
    }

    /// 右とじか（今のアプリと同じく true のときだけ）。
    static func isRightToLeft(_ extra: [String: FlutterJSON]) -> Bool {
        extra[rightToLeftKey] == .bool(true)
    }

    static func setRightToLeft(_ on: Bool, in extra: inout [String: FlutterJSON]) {
        if on {
            extra[rightToLeftKey] = .bool(true)
        } else {
            extra.removeValue(forKey: rightToLeftKey)
        }
    }

    static func defaultMode(_ defaults: UserDefaults = .standard) -> PageTurnMode {
        defaults.string(forKey: defaultKey).flatMap(PageTurnMode.init(rawValue:)) ?? fallback
    }

    static func setDefaultMode(_ mode: PageTurnMode, _ defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: defaultKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// このノートで使うめくり方（ノートで決めていなければ既定）。
    static func mode(for extra: [String: FlutterJSON], defaults: UserDefaults = .standard) -> PageTurnMode {
        noteMode(extra) ?? defaultMode(defaults)
    }
}

/// ページの並べ方の結果（ページの入れ物の中の座標）。
struct PageLayoutResult: Equatable {
    /// ページの枠（ページの順）。
    var pageFrames: [CGRect]
    /// 「ページを追加」のボタンの枠（ボタンを出さない時は .zero）。
    var buttonFrame: CGRect
    /// 入れ物の大きさ（スクロールビューの contentSize）。
    var contentSize: CGSize
    /// 横に並べた時の1枠（1ページか見開き）の幅。縦スクロールでは 0。
    var slotWidth: CGFloat = 0
    /// 横に並べた枠の数（ボタンの枠も数える）。縦スクロールでは 0。
    var slotCount: Int = 0
    /// ページ → 枠の番号（左から0）。縦スクロールでは空。
    var pageSlots: [Int] = []
    /// 拡大率（1 のとき枠ごとにぴったり止める）。
    var zoom: CGFloat = 1

    var isPaged: Bool { slotCount > 0 }

    /// 枠ぴったりに止めるか（拡大していない時だけ。拡大中は自由に動かす）。
    var snapsToSlots: Bool { isPaged && zoom <= 1.001 }

    /// ページの枠の番号（範囲の外なら端のページ）。
    func slot(forPage index: Int) -> Int {
        guard !pageSlots.isEmpty else { return 0 }
        return pageSlots[min(max(index, 0), pageSlots.count - 1)]
    }

    func clampedSlot(_ slot: Int) -> Int {
        min(max(slot, 0), max(slotCount - 1, 0))
    }

    /// 今の位置に一番近い枠。
    func nearestSlot(offsetX: CGFloat) -> Int {
        guard slotWidth > 0 else { return 0 }
        return clampedSlot(Int((offsetX / slotWidth).rounded()))
    }

    /// 指を離した時に止める枠。はじいた向き（速さ）があればその向きの次の枠、無ければ近い枠。
    func snappedSlot(offsetX: CGFloat, velocityX: CGFloat) -> Int {
        guard slotWidth > 0 else { return 0 }
        let position = offsetX / slotWidth
        let slot: CGFloat
        if velocityX > 0.2 {
            slot = position.rounded(.down) + 1
        } else if velocityX < -0.2 {
            slot = position.rounded(.up) - 1
        } else {
            slot = position.rounded()
        }
        return clampedSlot(Int(slot))
    }

    /// その枠を見せるスクロールの位置。拡大していなければ上は0、拡大中は今の高さのまま。
    func offset(forSlot slot: Int, current: CGPoint, viewportWidth: CGFloat) -> CGPoint {
        let maxX = max(contentSize.width - viewportWidth, 0)
        let x = min(max(CGFloat(clampedSlot(slot)) * slotWidth, 0), maxX)
        return CGPoint(x: x, y: zoom <= 1.001 ? 0 : current.y)
    }
}

/// ページの並べ方の計算（画面から切り離してテストする）。
enum PageLayoutMath {
    /// 縦スクロール: 幅は画面に合わせ（拡大率ぶん大きく）、高さは画像の縦横比のまま。余白・すき間も拡大率ぶん大きくする。
    /// 「ページを追加」は最後のページの下の真ん中（ボタンの大きさは拡大率で変えない）。
    static func vertical(
        viewportWidth: CGFloat, zoom s: CGFloat, pageSizes: [CGSize], buttonSize: CGSize,
        sideInset: CGFloat, pageGap: CGFloat
    ) -> PageLayoutResult {
        let contentWidth = max(viewportWidth * s, 1)
        let inset = sideInset * s
        let gap = pageGap * s
        let width = max(contentWidth - 2 * inset, 1)
        var y = inset
        var frames: [CGRect] = []
        for size in pageSizes {
            let height = width * size.height / max(size.width, 1)
            frames.append(CGRect(x: inset, y: y, width: width, height: height))
            y += height + gap
        }
        let buttonTop = y + 12 * s
        let button = CGRect(x: (contentWidth - buttonSize.width) / 2, y: buttonTop, width: buttonSize.width, height: buttonSize.height)
        y = buttonTop + buttonSize.height + inset
        return PageLayoutResult(pageFrames: frames, buttonFrame: button, contentSize: CGSize(width: contentWidth, height: y), zoom: s)
    }

    /// 横めくり・見開き: 画面1つぶん（× 拡大率）の枠を横に並べ、ページは枠の中で画面に合う大きさで真ん中に置く。
    /// 上下はバーの下（safeTop・safeBottom）を避ける。見開きは2ページを綴じ目をはさんで並べる（綴じ目に寄せる）。
    /// 右とじは枠の並びを逆にする（若いページが右）。見開きの中でも若いページを右に置く。
    /// `addSlot` のとき、最後のページの次（右とじでは左端）に「ページを追加」の枠を足す。
    static func paged(
        mode: PageTurnMode, rightToLeft: Bool, viewport: CGSize, safeTop: CGFloat, safeBottom: CGFloat,
        zoom s: CGFloat, pageSizes: [CGSize], buttonSize: CGSize, addSlot: Bool,
        sideInset: CGFloat, pageGap: CGFloat
    ) -> PageLayoutResult {
        let spread = mode == .twoPage
        let n = pageSizes.count
        let pageSlotCount = spread ? (n + 1) / 2 : n
        let slotCount = max(pageSlotCount + (addSlot ? 1 : 0), 1)
        let slotWidth = max(viewport.width * s, 1)
        let slotHeight = max(viewport.height * s, 1)
        // 枠の中でページを置ける所（拡大前の画面の座標）。
        let area = CGRect(
            x: sideInset, y: safeTop + sideInset,
            width: max(viewport.width - 2 * sideInset, 1),
            height: max(viewport.height - safeTop - safeBottom - 2 * sideInset, 1)
        )
        let spine = pageGap * 2
        // 左から数えた枠の番号（右とじは逆）。
        func visualSlot(_ logical: Int) -> Int {
            rightToLeft ? slotCount - 1 - logical : logical
        }
        func fit(_ size: CGSize, width: CGFloat, height: CGFloat) -> CGSize {
            let w = max(size.width, 1), h = max(size.height, 1)
            let k = min(width / w, height / h)
            return CGSize(width: w * k, height: h * k)
        }
        func scaled(_ r: CGRect, slot: Int) -> CGRect {
            CGRect(x: CGFloat(slot) * slotWidth + r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s)
        }

        var frames: [CGRect] = []
        var slots: [Int] = []
        for (index, size) in pageSizes.enumerated() {
            let logical = spread ? index / 2 : index
            let slot = visualSlot(logical)
            let rect: CGRect
            if spread {
                let half = max((area.width - spine) / 2, 1)
                let fitted = fit(size, width: half, height: area.height)
                // 若いページ（偶数）は左とじで左・右とじで右。
                let onLeft = (index % 2 == 0) != rightToLeft
                let x = onLeft ? area.minX + half - fitted.width : area.minX + half + spine
                rect = CGRect(x: x, y: area.minY + (area.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
            } else {
                let fitted = fit(size, width: area.width, height: area.height)
                rect = CGRect(
                    x: area.minX + (area.width - fitted.width) / 2, y: area.minY + (area.height - fitted.height) / 2,
                    width: fitted.width, height: fitted.height
                )
            }
            frames.append(scaled(rect, slot: slot))
            slots.append(slot)
        }
        var button = CGRect.zero
        if addSlot {
            let slot = visualSlot(pageSlotCount)
            button = CGRect(
                x: CGFloat(slot) * slotWidth + (slotWidth - buttonSize.width) / 2,
                y: (slotHeight - buttonSize.height) / 2,
                width: buttonSize.width, height: buttonSize.height
            )
        }
        return PageLayoutResult(
            pageFrames: frames, buttonFrame: button,
            contentSize: CGSize(width: slotWidth * CGFloat(slotCount), height: slotHeight),
            slotWidth: slotWidth, slotCount: slotCount, pageSlots: slots, zoom: s
        )
    }
}
