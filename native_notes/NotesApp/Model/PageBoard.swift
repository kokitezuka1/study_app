import CoreGraphics
import Foundation

// フリーボード（ページの外に広げる）。今のアプリ（models.dart の StudyPage と data/freeboard_layout.dart）と
// 同じキー・同じ計算。値はページの `extra` にそのまま持つ（同期・読み込み・書き出しで形が変わらない）。
// - `boardExpansion`: 四方へ、ページ幅のこの割合だけ広げる（0 = 広げない）。今のアプリは毎回書く（小数2桁）。
//   今のアプリはキーの無い古いデータを 18% で読むが、このアプリが作ったページにはキーが無いので、ここでは 0 として読む。
// - `inf`: 無限フリーボード（書いたものが端に近づくと、その向きへ広がる）。true のときだけ書く。
// - `board`: 無限フリーボードで広がった分 [左, 上, 右, 下]（画像座標）。どれかが 0 より大きいときだけ書く。
// 座標はページの左上を (0, 0) のまま使う。ページの外は、負の座標か、幅・高さより大きい座標になる。

/// 1ページのフリーボードの設定。
struct PageFreeboard: Equatable, Sendable {
    static let expansionKey = "boardExpansion"
    static let infiniteKey = "inf"
    static let boardKey = "board"

    /// 設定のシートで選べる広げ方（今のアプリのチップ 10/20/30/50 と、最大の 100%）。
    static let expansionChoices: [Double] = [0.1, 0.2, 0.3, 0.5, 1.0]

    /// 四方へ広げる割合（ページ幅に対して。0〜1）。
    var expansion: Double = 0
    /// 無限フリーボード。
    var infinite = false
    /// 無限フリーボードで広がった分（画像座標）。
    var left: Double = 0
    var top: Double = 0
    var right: Double = 0
    var bottom: Double = 0

    init(expansion: Double = 0, infinite: Bool = false, left: Double = 0, top: Double = 0, right: Double = 0, bottom: Double = 0) {
        self.expansion = expansion
        self.infinite = infinite
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    /// ページの `extra` から読む（読めない値は 0。今のアプリの _boardSide と同じ）。
    init(extra: [String: FlutterJSON]) {
        if case .number(let value)? = extra[Self.expansionKey] { expansion = value }
        infinite = extra[Self.infiniteKey] == .bool(true)
        if case .array(let sides)? = extra[Self.boardKey] {
            func side(_ index: Int) -> Double {
                guard sides.indices.contains(index), case .number(let value) = sides[index] else { return 0 }
                return value
            }
            left = side(0)
            top = side(1)
            right = side(2)
            bottom = side(3)
        }
    }

    init(page: StudyPage) {
        self.init(extra: page.extra)
    }

    /// ページの `extra` に書く（今のアプリの toJson と同じ書き方）。
    func write(into extra: inout [String: FlutterJSON]) {
        extra[Self.expansionKey] = .number(roundedTwoDecimals(expansion))
        if infinite {
            extra[Self.infiniteKey] = .bool(true)
        } else {
            extra.removeValue(forKey: Self.infiniteKey)
        }
        if left > 0 || top > 0 || right > 0 || bottom > 0 {
            extra[Self.boardKey] = .array([left, top, right, bottom].map { .number(roundedTwoDecimals($0)) })
        } else {
            extra.removeValue(forKey: Self.boardKey)
        }
    }

    /// ページの外に広げているか（広げていなければ、ページそのものだけを見せる）。
    var isExpanded: Bool {
        expansion > 0 || left > 0 || top > 0 || right > 0 || bottom > 0
    }

    /// 四方へ同じだけ広げる幅（画像座標。今のアプリの freeboardMargin）。
    func margin(imageWidth: Double) -> Double {
        imageWidth * min(max(expansion, 0), 1)
    }

    /// ページの外を含む、書ける範囲（画像座標。今のアプリの freeboardBounds）。
    func bounds(imageWidth: Double, imageHeight: Double) -> CGRect {
        let m = margin(imageWidth: imageWidth)
        let l = m + max(left, 0), t = m + max(top, 0)
        let r = m + max(right, 0), b = m + max(bottom, 0)
        return CGRect(x: -l, y: -t, width: imageWidth + l + r, height: imageHeight + t + b)
    }

    // MARK: 無限フリーボード（今のアプリの growBoardFor と同じ）

    /// 書いたものが端からこの距離に入ったら広げる（画像座標）。
    static func growThreshold(imageWidth: Double) -> Double { imageWidth * 0.3 }
    /// 一度に広げる量（画像座標）。
    static func growStep(imageWidth: Double) -> Double { imageWidth * 0.8 }

    /// `content`（書いたもの全体の範囲）が端に近ければ、その向きへ広げた設定。広げなければ nil。
    func grown(for content: CGRect, imageWidth: Double, imageHeight: Double) -> PageFreeboard? {
        guard infinite, imageWidth > 0, !content.isNull, !content.isInfinite else { return nil }
        let threshold = CGFloat(Self.growThreshold(imageWidth: imageWidth))
        let step = Self.growStep(imageWidth: imageWidth)
        var next = self
        var grew = false
        // 1回に広げすぎない（とても遠くに書いた時でも固まらないよう、向きごとに 50 回まで）。
        var guardCount = 0
        while content.minX < next.bounds(imageWidth: imageWidth, imageHeight: imageHeight).minX + threshold, guardCount < 50 {
            next.left += step
            grew = true
            guardCount += 1
        }
        guardCount = 0
        while content.minY < next.bounds(imageWidth: imageWidth, imageHeight: imageHeight).minY + threshold, guardCount < 50 {
            next.top += step
            grew = true
            guardCount += 1
        }
        guardCount = 0
        while content.maxX > next.bounds(imageWidth: imageWidth, imageHeight: imageHeight).maxX - threshold, guardCount < 50 {
            next.right += step
            grew = true
            guardCount += 1
        }
        guardCount = 0
        while content.maxY > next.bounds(imageWidth: imageWidth, imageHeight: imageHeight).maxY - threshold, guardCount < 50 {
            next.bottom += step
            grew = true
            guardCount += 1
        }
        return grew ? next : nil
    }
}

extension StudyPage {
    /// フリーボードの設定（`boardExpansion`・`inf`・`board`）。
    var freeboard: PageFreeboard {
        get { PageFreeboard(page: self) }
        set { newValue.write(into: &extra) }
    }

    /// ページの外を含む、書ける範囲（画像座標）。広げていなければページそのもの。
    var boardRect: CGRect {
        let board = freeboard
        guard board.isExpanded else { return CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight) }
        return board.bounds(imageWidth: imageWidth, imageHeight: imageHeight)
    }
}

// MARK: - 書いたものの範囲・書き出す範囲

enum PageContentBounds {
    /// ページに書いたもの全体の範囲（画像座標。今のアプリの pageContentBounds）。何も無ければ nil。
    /// 線は太さのぶん広げる。付箋・テキスト・画像・あとで質問は枠。
    static func of(_ page: StudyPage) -> CGRect? {
        var out: CGRect?
        func add(_ rect: CGRect) {
            guard !rect.isNull, !rect.isInfinite else { return }
            out = out.map { $0.union(rect) } ?? rect
        }
        for stroke in page.strokes {
            guard let first = stroke.points.first else { continue }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in stroke.points {
                minX = min(minX, p.x)
                maxX = max(maxX, p.x)
                minY = min(minY, p.y)
                maxY = max(maxY, p.y)
            }
            let w = CGFloat(stroke.width)
            add(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -w, dy: -w))
        }
        for sticker in page.stickers { add(sticker.rect) }
        for note in page.textNotes { add(note.rect) }
        for note in page.imageNotes { add(note.rect) }
        if page.extra["questions"] != nil {
            for marker in page.questionMarkers { add(marker.rect) }
        }
        return out
    }
}

enum PageExportArea {
    /// 書き出す範囲（画像座標）。広げていないページはページそのもの。広げたページは、
    /// ページと「書いたもの（少し余白を付ける）」を合わせた範囲を、広げた範囲の中に収めたもの（使った所だけ）。
    static func rect(for page: StudyPage) -> CGRect {
        let paper = CGRect(x: 0, y: 0, width: page.imageWidth, height: page.imageHeight)
        let board = page.boardRect
        guard board != paper, let content = PageContentBounds.of(page) else { return paper }
        let pad = CGFloat(max(page.imageWidth * 0.02, 8))
        let used = paper.union(content.insetBy(dx: -pad, dy: -pad)).intersection(board)
        return used.isNull ? paper : used.integral
    }

    /// 書き出す範囲の中での、ページ（背景）の枠。左上が書き出す範囲の左上になる座標。
    static func paperRect(in area: CGRect, page: StudyPage) -> CGRect {
        CGRect(x: -area.minX, y: -area.minY, width: page.imageWidth, height: page.imageHeight)
    }
}

// MARK: - 並べ方（ボードの枠 → ページの枠）

enum PageBoardLayout {
    /// ボードの枠（画面の座標）から、その中のページの枠を求める。ボードがページと同じなら、そのまま。
    static func paperFrame(boardFrame: CGRect, board: CGRect, imageSize: CGSize) -> CGRect {
        guard board.width > 0, board.height > 0,
              board != CGRect(origin: .zero, size: imageSize) else { return boardFrame }
        let k = boardFrame.width / board.width
        return CGRect(
            x: boardFrame.minX - board.minX * k,
            y: boardFrame.minY - board.minY * k,
            width: imageSize.width * k,
            height: imageSize.height * k
        )
    }

    /// 無限フリーボードで、キャンバスに先に持たせておく余白（一度に広げる量の何回ぶんか）。
    /// キャンバスを載せている間は、キャンバスの座標を変えられない（元に戻す履歴の線がその座標で残る）ので、
    /// 広がっても収まるよう、先に大きく持っておく。
    static let reservedGrowSteps: Double = 3

    /// キャンバスが受け持つ範囲（画像座標）。無限フリーボードは、広がる分を先に足しておく。
    static func inkRegion(board: CGRect, infinite: Bool, imageWidth: Double) -> CGRect {
        guard infinite else { return board }
        let reserve = CGFloat(PageFreeboard.growStep(imageWidth: imageWidth) * reservedGrowSteps)
        return board.insetBy(dx: -reserve, dy: -reserve)
    }
}

// MARK: - フリーボードのノート

extension StudyDocument {
    /// フリーボードのノートの1ページの大きさ（今のアプリの _createFreeboard と同じ横長の白紙）。
    static let freeboardPageWidth: Double = 2400
    static let freeboardPageHeight: Double = 1600

    /// フリーボードのノート（白紙1枚。書くほど上下左右に広がる。今のアプリの _createFreeboard と同じ形）。
    /// まわりにページ幅の半分ずつ広がった状態から始める。
    static func freeboard(title: String, folder: String = "", now: Date = Date(), id: String = NoteID.make()) -> StudyDocument {
        var page = StudyPage(id: NoteID.make(), imageKey: "", imageWidth: freeboardPageWidth, imageHeight: freeboardPageHeight)
        let half = freeboardPageWidth * 0.5
        page.freeboard = PageFreeboard(expansion: 0, infinite: true, left: half, top: half, right: half, bottom: half)
        var document = StudyDocument(id: id, title: title, createdAt: now, updatedAt: now, pages: [page])
        document.group = folder
        return document
    }

    /// フリーボードのノートの題（今のアプリと同じ「フリーボード 12/13」）。
    static func freeboardTitle(now: Date = Date(), calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.month, .day], from: now)
        return "フリーボード \(parts.month ?? 1)/\(parts.day ?? 1)"
    }
}
