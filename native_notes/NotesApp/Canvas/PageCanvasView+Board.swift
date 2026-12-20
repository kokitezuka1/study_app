import PencilKit
import UIKit

// ページの絵（PageCanvasView）の、フリーボード（ページの外に広げる）とレイヤーの部分。
// - フリーボード: ページの枠（frame）はページそのもののまま。広げた所は枠の外に載せる（clipsToBounds しない）。
//   キャンバスはキャンバスの受け持つ範囲（inkRegion）の大きさで、枠の外まで置く。触れる所は point(inside:) で広げる。
//   並べ方は「ボードの大きさ（boardSize）」で並べ、その中のページの枠を求める（PageBoardLayout.paperFrame）。
// - レイヤー: 手書きのレイヤーごとに PKCanvasView を1枚ずつ重ね、書くレイヤーのキャンバスだけを触れるようにする。
//   どのキャンバスも同じ元に戻す履歴（ノートで1つ）を使うので、ほかのレイヤーで描いた線も、元に戻すで戻せる。
// 設定はページの `extra` から読む（Model/PageBoard.swift・Model/PageLayers.swift）。

extension PageCanvasView {
    // MARK: 設定を当てる

    /// ページのフリーボードとレイヤーの設定を当てる（作った直後、キャンバスを載せる前に呼ぶ）。
    func configureBoardAndLayers(from page: StudyPage) {
        if isAttached {
            _ = adopt(page)
            return
        }
        boardRect = page.boardRect
        isInfiniteBoard = page.freeboard.infinite
        inkRegion = boardRect
        layerSettings = page.layerSettings
        applyBoardAppearance()
        applyLayerVisibility()
        setNeedsLayout()
    }

    /// 中身（線・画像など）が同じページの、フリーボードとレイヤーの設定だけを、作り直さずに当てる。
    /// 当てられない（作り直しが要る）時は false。キャンバスを載せている間は、キャンバスの受け持つ範囲を変えられず、
    /// レイヤーを消すこともできない（元に戻す履歴の線が、そのキャンバスを指しているため）。
    func adopt(_ page: StudyPage) -> Bool {
        let board = page.boardRect
        let settings = page.layerSettings
        guard isAttached else {
            configureBoardAndLayers(from: page)
            return true
        }
        guard inkRegion.contains(board) else { return false }
        // 無限に広げるを入れた時は、広がる分の余白を取ったキャンバスに作り直す。
        guard !page.freeboard.infinite || isInfiniteBoard else { return false }
        let newIDs = settings.inkLayers.map(\.id)
        guard Set(inkCanvases.keys).isSubset(of: Set(newIDs)) else { return false }
        let undoManager = inkCanvases.values.first?.sharedUndoManager
        let oldActive = canvas
        boardRect = board
        isInfiniteBoard = page.freeboard.infinite
        layerSettings = settings
        // 足したレイヤーのキャンバスを作る（線は無い）。
        if let undoManager {
            for id in newIDs where inkCanvases[id] == nil {
                let canvas = makeInkCanvas(undoManager: undoManager)
                canvas.delegate = self
                inkCanvases[id] = canvas
            }
        }
        // レイヤーの順（下から上）に、テキストのすぐ下へ入れ直す（画面から下ろしている間は、載せ直す時に入れる）。
        for id in newIDs where !isParked {
            if let view = inkCanvases[id] { insertSubview(view, belowSubview: textLayer) }
        }
        // 書くレイヤーが替わったら、道具と定規を新しいキャンバスへ移す。
        if let active = canvas, active !== oldActive {
            oldActive?.isRulerActive = false
            active.tool = makePKTool()
            active.isRulerActive = isRulerOn
        }
        applyBoardAppearance()
        updateCanvasInteraction()
        applyLayerVisibility()
        setNeedsLayout()
        layoutIfNeeded()
        return true
    }

    /// レイヤー1枚ぶんのキャンバスを作る（線はまだ読まない）。設定は今のページの設定に合わせる。
    /// delegate は付けない（読み込みで知らせが来ないよう、線を読んでから呼ぶ側が付ける）。
    func makeInkCanvas(undoManager: UndoManager) -> InkCanvasView {
        let canvas = InkCanvasView(frame: .zero)
        canvas.sharedUndoManager = undoManager
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        // キャンバス自身のスクロールは止める（ノートの外側のスクロールビューが受け持つ）。
        // 拡大は外側で行い、ここでは拡大率を1つに固定して、PencilKit に今の拡大率でくっきり描かせる（layoutCanvas）。
        canvas.isScrollEnabled = false
        canvas.bouncesZoom = false
        canvas.bounces = false
        // キャンバスもスクロールビューなので、画面の上の端（ナビゲーションバーの下）に近づくと、
        // iOS が安全な範囲の分だけ中身をずらす（adjustedContentInset）。ページを動かすたびにずれ方が変わり、
        // 線だけが背景からずれて「ぐらつく」ように見えていた。ずらさないようにする。
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.contentInset = .zero
        canvas.automaticallyAdjustsScrollIndicatorInsets = false
        // 指はスクロールと拡大だけに使う。Apple Pencil だけで描く。
        canvas.drawingPolicy = acceptsFingerInk ? .anyInput : .pencilOnly
        canvas.overrideUserInterfaceStyle = .light
        canvas.isAccessibilityElement = false
        canvas.isUserInteractionEnabled = false
        return canvas
    }

    // MARK: 触れる・見せる

    /// 書くレイヤーのキャンバスだけを触れるようにする（暗記マーカー・テキスト・道具の面のとき、
    /// 手書きの層やそのレイヤーをロック・非表示にしている時は、書くレイヤーも触れない）。
    func updateCanvasInteraction() {
        let toolDraws = !isMarkerTool && !isTextTool && tool != .overlay
        let active = layerSettings.activeInkLayerID
        let drawable = layerSettings.canDrawOnActiveLayer
        for (id, view) in inkCanvases {
            view.isUserInteractionEnabled = toolDraws && drawable && id == active
        }
    }

    /// レイヤーの表示と「解き直し（自分の書き込みを隠す）」から、層ごとに隠す・見せるを決める。
    func applyLayerVisibility() {
        let hides = hidesOwnWriting
        for (id, view) in inkCanvases {
            view.isHidden = hides || !layerSettings.showsInk(layerID: id)
        }
        imageLayer.isHidden = hides || !layerSettings.isVisible(.images)
        textLayer.isHidden = hides || !layerSettings.isVisible(.text)
        stickerLayer.isHidden = hides || !layerSettings.isVisible(.studyMarks)
        // 背景は「解き直し」でも見せる。元ページの層を隠した時だけ隠す（敷いていなければ隠したまま）。
        if backgroundView.image != nil {
            backgroundView.isHidden = !layerSettings.isVisible(.background)
        }
    }

    /// ページの外に広げた所の見た目（紙と、ページの縁の線）。
    private func applyBoardAppearance() {
        let expanded = boardRect != CGRect(origin: .zero, size: imageSize)
        boardBackdrop.isHidden = !expanded
        // 無限フリーボード（フリーボードのノート）は、ページの縁を見せない（1枚の大きな紙に見せる）。
        paperOutline.isHidden = !expanded || isInfiniteBoard
    }

    // MARK: 線の番号（ページの線の並び ↔ レイヤーごとのキャンバス）

    /// ページの線の番号（`strokes` の並び）を、レイヤーごとのキャンバスの中の番号に分ける（囲んで選んだ線の色の変更・削除）。
    /// 部分消しで分かれた線は、キャンバスでは1本（その線を選ぶと、分かれた線はまとめて変わる）。
    /// キャンバスの線とそのレイヤーの線の対応が分からないレイヤー（読み直す前など）は入れない。
    func canvasStrokeIndices(_ indices: [Int]) -> [String: [Int]] {
        var positions: [(layerID: String, index: Int)] = []
        var counts: [String: Int] = [:]
        for stroke in strokes {
            let id = layerSettings.layerID(of: stroke)
            let n = counts[id, default: 0]
            positions.append((layerID: id, index: n))
            counts[id] = n + 1
        }
        var maps: [String: [Int]] = [:]
        for (id, count) in counts {
            guard let canvas = inkCanvases[id] else { continue }
            maps[id] = Self.canvasIndexMap(pageCount: count, canvasCount: canvas.drawing.strokes.count,
                                           pieces: inkPieceCounts(layerID: id))
        }
        var out: [String: [Int]] = [:]
        var seen: Set<String> = []
        for i in indices where positions.indices.contains(i) {
            let position = positions[i]
            guard let map = maps[position.layerID], map.indices.contains(position.index) else { continue }
            let canvasIndex = map[position.index]
            guard seen.insert("\(position.layerID)#\(canvasIndex)").inserted else { continue }
            out[position.layerID, default: []].append(canvasIndex)
        }
        return out
    }

    /// レイヤーの線の番号（そのレイヤーの中の並び）→ キャンバスの線の番号。分からなければ nil。
    /// `pieces` はキャンバスの線ごとの線の本数（InkBridge の覚え）。無ければ、数が同じ時だけ1本ずつ対応させる。
    nonisolated static func canvasIndexMap(pageCount: Int, canvasCount: Int, pieces: [Int]?) -> [Int]? {
        if let pieces, pieces.count == canvasCount, pieces.reduce(0, +) == pageCount {
            return pieces.enumerated().flatMap { Array(repeating: $0.offset, count: $0.element) }
        }
        guard canvasCount == pageCount else { return nil }
        return Array(0..<pageCount)
    }

    /// そのレイヤーのキャンバスの `canvasIndices` 番目の線の、ページの線の番号（`strokes` の並び）。
    func pageStrokeIndices(layerID: String, canvasIndices: Range<Int>) -> [Int] {
        var local = Set<Int>()
        if let pieces = inkPieceCounts(layerID: layerID) {
            var start = 0
            for (index, count) in pieces.enumerated() {
                if canvasIndices.contains(index) { local.formUnion(start..<(start + count)) }
                start += count
            }
        } else {
            local = Set(canvasIndices)
        }
        var n = 0
        var out: [Int] = []
        for (i, stroke) in strokes.enumerated() where layerSettings.layerID(of: stroke) == layerID {
            if local.contains(n) { out.append(i) }
            n += 1
        }
        return out
    }

    // MARK: 並べ方

    /// 並べる時の大きさ（画像座標。広げていなければページの大きさ）。
    var boardSize: CGSize { boardRect.size }

    /// ボードの枠（並べ方の計算の結果）から、ページの枠を求める。
    func paperFrame(inBoardFrame frame: CGRect) -> CGRect {
        PageBoardLayout.paperFrame(boardFrame: frame, board: boardRect, imageSize: imageSize)
    }

    /// ボード全体の枠（ページの入れ物の座標）。見えているかの判断に使う。
    var boardFrame: CGRect {
        guard bounds.width > 0 else { return frame }
        return viewRect(for: boardRect).offsetBy(dx: frame.minX, dy: frame.minY)
    }
}
