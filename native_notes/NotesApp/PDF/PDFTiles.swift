import CoreGraphics
import Foundation
import PDFKit

// 拡大した PDF の背景を、見えている所だけ細かいタイルで描く部品（GoodNotes のような大きな PDF の拡大のため）。
//
// - 下には今までどおりページ全体の画像（PDFPageBackgrounds。粗め・ピクセル数に上限）を敷き、
//   その上に、いまの拡大率に合う細かさ（段）のタイルを、見えている所の分だけ重ねる（PDFTileView）。
// - タイルは 512×512 ピクセル。段が上がるほど1枚が覆う PDF の点は小さくなる。
// - 描くのは裏の2本の作業キュー。PDFDocument は同時に複数のスレッドで使えないので、
//   作業キューごとに別の PDFDocument を開く（ページ全体の画像のキューとも別）。

/// 1枚のタイル（段・列・行）。段は PDF の1点あたりのピクセル数。
struct PDFTile: Hashable, Sendable {
    var level: Double
    var column: Int
    var row: Int
}

/// タイルの並べ方・段の選び方（画面に関わらない計算だけ。テストする）。
/// 座標はすべて PDF の「回した後の見た目」の点で、左上が原点・y が下向き（ノートの座標と同じ向き）。
enum PDFTileGeometry {
    /// 1枚のタイルの辺（ピクセル）。
    static let tilePixels: Double = 512
    /// タイルの段（PDF の1点あたりのピクセル数）。少し拡大するたびに描き直さないよう、段に丸める。
    /// 最大拡大（5倍）の大きな画面（Mac の広いウインドウ）でも足りるよう 64 まで。
    static let levels: [Double] = [2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64]
    /// 下の画像の細かさがこの倍より足りない時だけタイルを重ねる（少し足りないだけなら下の画像で十分）。
    static let threshold: Double = 1.15
    /// 1ページに重ねるタイルの上限（縮めながらの拡大で、細かい段のまま広い所を覆わないため）。
    static let maxTilesPerPage = 160

    /// タイルを重ねる段。下の画像（`base`）で足りるなら nil。
    /// - Parameters:
    ///   - needed: いまの拡大率で欲しい細かさ（PDF の1点あたりのピクセル数。上限で丸めていない値）。
    ///   - base: 下に敷くページ全体の画像の細かさ。
    static func level(needed: Double, base: Double) -> Double? {
        guard needed.isFinite, needed > 0, needed > base * threshold else { return nil }
        return levels.first(where: { $0 >= needed - 0.0001 }) ?? levels[levels.count - 1]
    }

    /// 1枚のタイルが覆う PDF の点（辺）。
    static func tilePoints(level: Double) -> Double {
        tilePixels / max(level, 0.0001)
    }

    /// ページを覆うタイルの列・行の数。
    static func gridSize(pageSize: PDFPageSize, level: Double) -> (columns: Int, rows: Int) {
        let columns = Int(max(1, (pageSize.width * level / tilePixels - 0.000001).rounded(.up)))
        let rows = Int(max(1, (pageSize.height * level / tilePixels - 0.000001).rounded(.up)))
        return (columns, rows)
    }

    /// 見えている所（PDF の点）に掛かるタイル。見えている所の真ん中に近い順（先に描く順）。
    /// 多すぎる時は、真ん中に近い `maxTilesPerPage` 枚だけ。
    static func tiles(visible: CGRect, pageSize: PDFPageSize, level: Double) -> [PDFTile] {
        guard level > 0, pageSize.width > 0, pageSize.height > 0, !visible.isNull, !visible.isInfinite else { return [] }
        let page = CGRect(x: 0, y: 0, width: pageSize.width, height: pageSize.height)
        let clipped = visible.intersection(page)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return [] }
        let size = tilePoints(level: level)
        let grid = gridSize(pageSize: pageSize, level: level)
        let firstColumn = max(0, Int((Double(clipped.minX) / size).rounded(.down)))
        let lastColumn = min(grid.columns - 1, Int((Double(clipped.maxX) / size).rounded(.up)) - 1)
        let firstRow = max(0, Int((Double(clipped.minY) / size).rounded(.down)))
        let lastRow = min(grid.rows - 1, Int((Double(clipped.maxY) / size).rounded(.up)) - 1)
        guard firstColumn <= lastColumn, firstRow <= lastRow else { return [] }
        let centerX = Double(clipped.midX)
        let centerY = Double(clipped.midY)
        var found: [(tile: PDFTile, distance: Double)] = []
        for row in firstRow...lastRow {
            for column in firstColumn...lastColumn {
                let dx = (Double(column) + 0.5) * size - centerX
                let dy = (Double(row) + 0.5) * size - centerY
                found.append((PDFTile(level: level, column: column, row: row), dx * dx + dy * dy))
            }
        }
        found.sort { a, b in
            if a.distance != b.distance { return a.distance < b.distance }
            if a.tile.row != b.tile.row { return a.tile.row < b.tile.row }
            return a.tile.column < b.tile.column
        }
        return found.prefix(maxTilesPerPage).map { $0.tile }
    }

    /// タイルが覆う所（PDF の点）。右端・下端のタイルはページの端で切る。
    static func rect(of tile: PDFTile, pageSize: PDFPageSize) -> CGRect {
        let size = tilePoints(level: tile.level)
        let minX = Double(tile.column) * size
        let minY = Double(tile.row) * size
        let maxX = min(Double(tile.column + 1) * size, pageSize.width)
        let maxY = min(Double(tile.row + 1) * size, pageSize.height)
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    /// タイルの画像の大きさ（ピクセル）。端のタイルは小さい。
    static func pixelSize(of tile: PDFTile, pageSize: PDFPageSize) -> (width: Int, height: Int) {
        let rect = rect(of: tile, pageSize: pageSize)
        let width = Int(max(1, (Double(rect.width) * tile.level - 0.001).rounded(.up)))
        let height = Int(max(1, (Double(rect.height) * tile.level - 0.001).rounded(.up)))
        return (width, height)
    }

    /// 描いたタイルを覚えておく鍵。PDF のページ番号で持つ（複製したページは同じ PDF のページなので使い回せる）。
    static func cacheKey(pdfPageIndex: Int, tile: PDFTile) -> String {
        "\(pdfPageIndex)@\(tile.level)/\(tile.column),\(tile.row)"
    }

    /// 出しているタイルのうち、残すもの。
    /// - いまの段のタイルは、欲しいもの（見えている所）だけ残す。
    /// - ほかの段（拡大率が変わる前）のタイルは、いまの段で見えている所が全部そろうまで、見えている所の分だけ残す
    ///   （細かいタイルが出来上がるまで、前の絵を出したままにして、ちらつかせない）。
    static func tilesToKeep(shown: Set<PDFTile>, wanted: Set<PDFTile>, level: Double,
                            visible: CGRect, pageSize: PDFPageSize) -> Set<PDFTile> {
        let complete = wanted.isSubset(of: shown)
        return shown.filter { tile in
            if tile.level == level { return wanted.contains(tile) }
            guard !complete, !visible.isNull else { return false }
            return rect(of: tile, pageSize: pageSize).intersects(visible)
        }
    }

    /// 1つの画像（`pixelWidth`×`pixelHeight`、y が上向きのビットマップ）に、ページの `region`（PDF の点・y が下向き）を
    /// 描く時の、ページ全体を描く枠（ビットマップの座標）。この枠にページの見た目をそのまま描けば、region がぴったり収まる。
    static func pageDrawRect(region: CGRect, pageSize: PDFPageSize, pixelWidth: Int, pixelHeight: Int) -> CGRect {
        guard region.width > 0, region.height > 0 else { return .zero }
        let sx = Double(pixelWidth) / Double(region.width)
        let sy = Double(pixelHeight) / Double(region.height)
        return CGRect(
            x: -Double(region.minX) * sx,
            y: -(pageSize.height - Double(region.maxY)) * sy,
            width: pageSize.width * sx,
            height: pageSize.height * sy
        )
    }
}

/// タイルを裏で描き、覚えておく（ノートを開いている間、1冊に1つ）。
///
/// 頼みはページの絵（PDFTileView）ごとに持ち、新しい頼みが来たら、その絵のまだ描いていない古い頼みは捨てる
/// （スクロール・拡大で見えなくなったタイルを描かない）。描き上がった画像はメインスレッドで返す。
final class PDFTileRenderer: @unchecked Sendable {
    /// 覚えておくタイルの量（バイト）。1枚 1MB（512×512×4）。
    static let cacheLimitBytes = 64 * 1024 * 1024
    /// 同時に描く数（作業キューの数。キューごとに PDFDocument を1つ開く）。
    static let workerCount = 2

    struct Job: Sendable {
        let owner: String
        let pdfPageIndex: Int
        let pageSize: PDFPageSize
        let tile: PDFTile
        let completion: @MainActor @Sendable (PDFTile, RenderedBackground) -> Void
    }

    /// 1本の作業キューと、そのキューの中だけで使う PDFDocument。
    private final class Worker: @unchecked Sendable {
        let queue: DispatchQueue
        var document: PDFDocument?

        init(index: Int) {
            queue = DispatchQueue(label: "notes.pdf.tiles.\(index)", qos: .userInitiated)
        }
    }

    private let url: URL
    private let cache = NSCache<NSString, RenderedBackground>()
    private let lock = NSLock()
    /// まだ描いていない頼み（先頭から描く）。lock の中で触る。
    private var pending: [Job] = []
    private let workers: [Worker]
    /// 手の空いている作業キュー。lock の中で触る。
    private var idle: [Worker]
    /// 描いている最中のタイル（鍵）→ 同じタイルを待っているほかの頼み。lock の中で触る。
    private var inFlight: [String: [Job]] = [:]

    init(url: URL) {
        self.url = url
        let made = (0..<PDFTileRenderer.workerCount).map { Worker(index: $0) }
        workers = made
        idle = made
        cache.totalCostLimit = Self.cacheLimitBytes
    }

    /// 覚えているタイルがあれば返す。
    func cachedTile(pdfPageIndex: Int, tile: PDFTile) -> RenderedBackground? {
        cache.object(forKey: PDFTileGeometry.cacheKey(pdfPageIndex: pdfPageIndex, tile: tile) as NSString)
    }

    /// `owner`（ページの絵）のタイルを頼む。前に頼んでまだ描いていない分は取りやめ、これに置き換える。
    /// `tiles` は先に描く順。空なら取りやめだけ。
    func request(owner: String, pdfPageIndex: Int, pageSize: PDFPageSize, tiles: [PDFTile],
                 completion: @escaping @MainActor @Sendable (PDFTile, RenderedBackground) -> Void) {
        lock.lock()
        pending.removeAll { $0.owner == owner }
        pending.append(contentsOf: tiles.map {
            Job(owner: owner, pdfPageIndex: pdfPageIndex, pageSize: pageSize, tile: $0, completion: completion)
        })
        var starting: [Worker] = []
        while !idle.isEmpty, starting.count < pending.count {
            starting.append(idle.removeLast())
        }
        lock.unlock()
        for worker in starting {
            worker.queue.async { [self] in run(worker) }
        }
    }

    /// `owner` のまだ描いていない頼みを取りやめる。
    func cancel(owner: String) {
        lock.lock()
        pending.removeAll { $0.owner == owner }
        lock.unlock()
    }

    /// メモリが足りない時: 覚えているタイルを捨て、まだ描いていない頼みも取りやめる。
    /// 開いている PDFDocument（中で描いた物を覚えている）も手放す（次に描く時に開き直す）。
    func purge() {
        lock.lock()
        pending.removeAll()
        lock.unlock()
        cache.removeAllObjects()
        for worker in workers {
            worker.queue.async { worker.document = nil }
        }
    }

    /// まだ描いていない頼みの数（テスト用）。
    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pending.count
    }

    // MARK: 作業キューの中

    private func run(_ worker: Worker) {
        while let job = nextJob(for: worker) {
            render(job, on: worker)
        }
    }

    /// 次の頼み。無ければ作業キューを手の空いた側に戻して nil。
    /// ほかの作業キューが同じタイルを描いている最中なら、その頼みは描き上がった時に一緒に返す（同じタイルを2回描かない）。
    private func nextJob(for worker: Worker) -> Job? {
        lock.lock()
        defer { lock.unlock() }
        while !pending.isEmpty {
            let job = pending.removeFirst()
            let key = PDFTileGeometry.cacheKey(pdfPageIndex: job.pdfPageIndex, tile: job.tile)
            if inFlight[key] != nil {
                inFlight[key]?.append(job)
                continue
            }
            inFlight[key] = []
            return job
        }
        idle.append(worker)
        return nil
    }

    /// 描き終えたタイルを待っていた、ほかの頼み。
    private func finish(key: String) -> [Job] {
        lock.lock()
        defer { lock.unlock() }
        return inFlight.removeValue(forKey: key) ?? []
    }

    private func render(_ job: Job, on worker: Worker) {
        let key = PDFTileGeometry.cacheKey(pdfPageIndex: job.pdfPageIndex, tile: job.tile)
        let rendered = cache.object(forKey: key as NSString) ?? draw(job, on: worker)
        let waiting = finish(key: key)
        guard let rendered else { return }
        cache.setObject(rendered, forKey: key as NSString, cost: rendered.image.width * rendered.image.height * 4)
        for done in [job] + waiting {
            let tile = done.tile
            let completion = done.completion
            Task { @MainActor in completion(tile, rendered) }
        }
    }

    /// タイルを描く（作業キューの PDFDocument で）。
    private func draw(_ job: Job, on worker: Worker) -> RenderedBackground? {
        if worker.document == nil {
            worker.document = PDFDocument(url: url)
        }
        guard let page = worker.document?.page(at: job.pdfPageIndex) else { return nil }
        let region = PDFTileGeometry.rect(of: job.tile, pageSize: job.pageSize)
        let size = PDFTileGeometry.pixelSize(of: job.tile, pageSize: job.pageSize)
        guard let image = PDFPageImporter.draw(page, pageSize: job.pageSize, region: region,
                                               pixelWidth: size.width, pixelHeight: size.height)
        else { return nil }
        return RenderedBackground(image: image, pixelsPerPoint: job.tile.level)
    }
}
