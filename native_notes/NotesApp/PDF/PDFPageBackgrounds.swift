import CoreGraphics
import Foundation
import UIKit

/// 編集画面でページの下に敷く、PDF の背景。
///
/// ノートを PDF から作ると、PDF は `pdf/<id>.pdf`、ページの id → PDF のページ番号は
/// `pdf/<id>.pages.json` に置かれる（NoteFileImporter）。ここではそれを読み、
/// 見えているページだけを、いまの拡大率に合った細かさで、裏のキューで画像にする。
///
/// 2段で描く（GoodNotes のような大きな PDF の拡大のため）:
/// - 下: ページ全体の画像。ピクセル数に上限（A4 で 1点 3 ピクセルまで）があり、拡大しすぎると粗い。
/// - 上: それより細かさが要る時だけ、見えている所のタイル（PDFTileView・PDFTileRenderer）。
///   拡大の途中は前のタイルをそのまま拡大して見せ、止まったら新しい段のタイルを描く。
///   新しいタイルがそろうまで前のタイル・下の画像を出したままにするので、ちらつかない。
///
/// PDFPageImporter（PDFDocument）は同時に複数のスレッドで使えないので、ページ全体の画像は1本の直列キューで描く。
/// タイルは別の作業キューで、キューごとに別の PDFDocument を開いて描く。
final class PDFPageBackgrounds: @unchecked Sendable {
    /// 1ページの全体の画像のピクセル数の上限（A4 なら 1点 3 ピクセル・横 1785 ピクセルまで。約 18MB）。
    /// これより細かさが要る時は、見えている所だけタイルで重ねる（前は 1200 万ピクセルまで全体を描き、それより先はぼやけていた）。
    static let maxPixelsPerPage: Double = 4_600_000
    /// 描いた全体の画像を覚えておく量の上限（バイト）。
    static let cacheLimitBytes = 96 * 1024 * 1024

    private let importer: PDFPageImporter
    /// ページの id → PDF のページ番号。読み書きはメインスレッドだけ（ページの複製で増える）。
    private var pageMap: [String: Int]
    private let queue = DispatchQueue(label: "notes.pdf.background", qos: .userInitiated)
    private let cache = NSCache<NSString, RenderedBackground>()
    private let lock = NSLock()
    /// いま欲しい細かさ（ページの id → 1点あたりのピクセル数）。見えなくなったページは消す。
    private var wanted: [String: Double] = [:]
    /// 拡大した時に重ねるタイル。
    let tiles: PDFTileRenderer
    /// メモリが足りない知らせの見張り（メインスレッドで1回だけ付ける）。
    private var memoryObserver: (any NSObjectProtocol)?

    init(importer: PDFPageImporter, pageMap: [String: Int], pdfURL: URL) {
        self.importer = importer
        self.pageMap = pageMap
        tiles = PDFTileRenderer(url: pdfURL)
        cache.totalCostLimit = Self.cacheLimitBytes
    }

    deinit {
        if let memoryObserver {
            NotificationCenter.default.removeObserver(memoryObserver)
        }
    }

    /// ノートの PDF と対応表を読む。PDF から作ったノートでなければ nil。
    static func load(pdfURL: URL, pageMapURL: URL) -> PDFPageBackgrounds? {
        guard FileManager.default.fileExists(atPath: pdfURL.path),
              let data = try? Data(contentsOf: pageMapURL),
              let map = try? JSONDecoder().decode([String: Int].self, from: data),
              !map.isEmpty,
              let importer = try? PDFPageImporter(url: pdfURL)
        else { return nil }
        let valid = map.filter { $0.value >= 0 && $0.value < importer.pageCount }
        guard !valid.isEmpty else { return nil }
        return PDFPageBackgrounds(importer: importer, pageMap: valid, pdfURL: pdfURL)
    }

    /// このページに PDF の背景があるか。
    func hasBackground(pageID: String) -> Bool {
        pageMap[pageID] != nil
    }

    /// 複製したページにも、元のページと同じ PDF の背景を敷く。
    func addAlias(pageID: String, sameAs sourceID: String) {
        guard let index = pageMap[sourceID] else { return }
        pageMap[pageID] = index
    }

    /// このページの PDF の背景をやめる（回すために画像にしたページなど）。
    func removeMapping(pageID: String) {
        lock.lock()
        pageMap[pageID] = nil
        lock.unlock()
    }

    /// 背景に使う PDF のページ番号。
    func pdfPageIndex(pageID: String) -> Int? {
        pageMap[pageID]
    }

    /// いま見えているページと、それぞれに欲しい細かさを伝える。ここに無いページの描画は取りやめる。
    func setWanted(_ resolutions: [String: Double]) {
        lock.lock()
        wanted = resolutions
        lock.unlock()
    }

    private func isWanted(pageID: String, pixelsPerPoint: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return wanted[pageID] == pixelsPerPoint
    }

    /// 覚えている画像があれば、すぐ返す。
    func cachedImage(pageID: String, pixelsPerPoint: Double) -> RenderedBackground? {
        cache.object(forKey: Self.cacheKey(pageID: pageID, pixelsPerPoint: pixelsPerPoint))
    }

    /// 背景を裏で描き、出来たらメインスレッドで返す。描く前に、もう要らなくなっていたら（スクロールで外れた・
    /// 拡大率が変わった）描かずに nil も返さない（completion は呼ばれない）。
    func render(
        pageID: String,
        pixelsPerPoint: Double,
        completion: @escaping @MainActor @Sendable (RenderedBackground) -> Void
    ) {
        guard let index = pageMap[pageID] else { return }
        if let cached = cachedImage(pageID: pageID, pixelsPerPoint: pixelsPerPoint) {
            Task { @MainActor in completion(cached) }
            return
        }
        queue.async { [self] in
            guard isWanted(pageID: pageID, pixelsPerPoint: pixelsPerPoint) else { return }
            let key = Self.cacheKey(pageID: pageID, pixelsPerPoint: pixelsPerPoint)
            let result: RenderedBackground
            if let cached = cache.object(forKey: key) {
                result = cached
            } else {
                guard let image = try? importer.renderImage(pageAt: index, pixelsPerPoint: pixelsPerPoint) else { return }
                result = RenderedBackground(image: image, pixelsPerPoint: pixelsPerPoint)
                cache.setObject(result, forKey: key, cost: image.width * image.height * 4)
            }
            Task { @MainActor in completion(result) }
        }
    }

    private static func cacheKey(pageID: String, pixelsPerPoint: Double) -> NSString {
        "\(pageID)@\(pixelsPerPoint)" as NSString
    }

    // MARK: タイル

    /// 見えているページに、要るだけタイルを重ねる（いらなくなったページのタイルは外す）。
    /// - Parameters:
    ///   - pages: 並んでいるページの絵。
    ///   - viewport: 画面に見えている所（ページの入れ物の座標。余裕は足さない）。
    ///   - isZooming: 拡大の途中か。途中は段を変えず、新しく描かない（覚えているタイルだけ出す）。
    ///   - displayScale: 画面の1点あたりのピクセル数。
    ///   - excluded: PDF の背景を使わないページ（テンプレートに替えたページ）。
    @MainActor
    func updateTiles(pages: [PageCanvasView], viewport: CGRect, isZooming: Bool,
                     displayScale: Double, excluded: Set<String>) {
        observeMemoryWarnings()
        // 見えている所の上下左右に 1/4 画面の余裕（スクロールの先を少し先に描く）。
        let area = viewport.insetBy(dx: -viewport.width / 4, dy: -viewport.height / 4)
        for page in pages {
            guard let index = pageMap[page.pageID], !excluded.contains(page.pageID),
                  let container = page.superview, page.frame.intersects(area)
            else {
                page.removePDFTiles()
                continue
            }
            let pageSize = PDFBackgroundResolution.pdfPageSize(imageSize: page.imageSize)
            var tileView = page.pdfTileView
            if let current = tileView,
               current.renderer !== tiles || current.pdfPageIndex != index || current.pageSize != pageSize {
                // PDF が読み直された・ページの大きさが変わった: 作り直す。
                page.removePDFTiles()
                tileView = nil
            }
            let level: Double
            if isZooming, let current = tileView?.level {
                level = current
            } else {
                let width = Double(page.frame.width)
                let needed = PDFBackgroundResolution.neededPixelsPerPoint(
                    viewWidth: width, displayScale: displayScale, pageSize: pageSize
                )
                let base = PDFBackgroundResolution.pixelsPerPoint(
                    viewWidth: width, displayScale: displayScale, pageSize: pageSize
                )
                guard let chosen = PDFTileGeometry.level(needed: needed, base: base) else {
                    page.removePDFTiles()
                    continue
                }
                level = chosen
            }
            let view = tileView ?? page.installPDFTiles(pdfPageIndex: index, pageSize: pageSize, renderer: tiles)
            view.update(visible: page.convert(area, from: container), level: level, rendersMissing: !isZooming)
        }
    }

    /// メモリが足りない知らせで、覚えている画像とタイルを捨てる（出しているタイルは PDFTileView が自分で減らす）。
    @MainActor
    private func observeMemoryWarnings() {
        guard memoryObserver == nil else { return }
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.purgeMemory()
        }
    }

    /// 覚えている全体の画像とタイルを捨てる（いま敷いている画像はページの絵が持っているので消えない）。
    func purgeMemory() {
        cache.removeAllObjects()
        tiles.purge()
    }
}

/// 描いた背景画像と、その細かさ。
final class RenderedBackground: @unchecked Sendable {
    let image: CGImage
    let pixelsPerPoint: Double

    init(image: CGImage, pixelsPerPoint: Double) {
        self.image = image
        self.pixelsPerPoint = pixelsPerPoint
    }
}

/// 背景をどの細かさで描くか。
enum PDFBackgroundResolution {
    /// 描く細かさの段（PDF の1点あたりのピクセル数）。少し拡大するたびに描き直さないよう、段に丸める。
    static let steps: [Double] = [0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8, 12, 16]

    /// 画面に出ているページの幅（点）と画面の倍率から、欲しい細かさを決める。
    /// - Parameters:
    ///   - viewWidth: ページの枠の幅（画面の点。拡大率を含む）。
    ///   - displayScale: 画面の1点あたりのピクセル数（Retina なら 2）。
    ///   - pageSize: PDF のページの大きさ（PDF の点）。
    static func pixelsPerPoint(viewWidth: Double, displayScale: Double, pageSize: PDFPageSize) -> Double {
        guard viewWidth > 0, displayScale > 0, pageSize.width > 0, pageSize.height > 0 else { return steps[0] }
        let needed = viewWidth * displayScale / pageSize.width
        let cap = (PDFPageBackgrounds.maxPixelsPerPage / (pageSize.width * pageSize.height)).squareRoot()
        let capped = min(needed, cap)
        // 欲しい細かさ以上の一番小さい段。ただし上限を超える段は使わない。
        if let step = steps.first(where: { $0 >= capped - 0.0001 }), step <= cap + 0.0001 {
            return step
        }
        return steps.last(where: { $0 <= cap + 0.0001 }) ?? steps[0]
    }

    /// 上限で丸めない、いまの拡大率でくっきり出すのに要る細かさ（タイルの段を選ぶのに使う）。
    static func neededPixelsPerPoint(viewWidth: Double, displayScale: Double, pageSize: PDFPageSize) -> Double {
        guard viewWidth > 0, displayScale > 0, pageSize.width > 0 else { return 0 }
        return viewWidth * displayScale / pageSize.width
    }

    /// ノートのページの大きさ（150dpi のピクセル）から、PDF のページの大きさ（点）を戻す。
    static func pdfPageSize(imageSize: CGSize) -> PDFPageSize {
        PDFPageSize(
            width: Double(imageSize.width) * NotePageGeometry.pointsPerPixel,
            height: Double(imageSize.height) * NotePageGeometry.pointsPerPixel
        )
    }
}

/// ページの id → PDF のページ番号の対応表のファイル（`pdf/<id>.pages.json`）。
enum PDFPageMapFile {
    static func read(_ url: URL) -> [String: Int] {
        guard let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: Int].self, from: data)
        else { return [:] }
        return map
    }

    /// ページの対応を外して書く（そのページは PDF の背景を使わなくなる）。
    static func remove(pageID: String, at url: URL) {
        var map = read(url)
        guard map.removeValue(forKey: pageID) != nil, let data = try? JSONEncoder().encode(map) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// 複製したページを、元のページと同じ PDF のページに対応させて書く。
    /// - Parameter copies: 複製したページの id → 元のページの id。
    /// - Returns: 書き足した数。
    @discardableResult
    static func addAliases(_ copies: [String: String], at url: URL) -> Int {
        var map = read(url)
        guard !map.isEmpty else { return 0 }
        var added = 0
        for (newID, sourceID) in copies {
            guard let index = map[sourceID] else { continue }
            map[newID] = index
            added += 1
        }
        guard added > 0, let data = try? JSONEncoder().encode(map) else { return 0 }
        try? data.write(to: url, options: .atomic)
        return added
    }
}

/// 編集画面でページの下に敷く、ページの背景画像（今のアプリのプリントの写真・テンプレート。ページの `img`）。
/// 見えているページの分だけ裏で読み、覚えておく。PDF の背景のあるページには使わない。
final class PageImageBackgrounds: @unchecked Sendable {
    static let cacheLimitBytes = 120 * 1024 * 1024
    /// 背景の画像だと分かるよう、細かさの代わりに入れる値（PDF の段と重ならない）。
    static let marker: Double = -1

    private let directory: URL
    private let queue = DispatchQueue(label: "notes.image.background", qos: .userInitiated)
    /// 読んだ背景の覚え。アプリで1つ（ノートを閉じても残るので、同じノートを開き直すとすぐ出る。12/26）。
    /// メモリが足りない時は NSCache が自分で捨てる。
    /// NSCache はどのスレッドから使ってもよい。
    nonisolated(unsafe) private static let sharedCache: NSCache<NSString, RenderedBackground> = {
        let cache = NSCache<NSString, RenderedBackground>()
        cache.totalCostLimit = cacheLimitBytes
        return cache
    }()
    private var cache: NSCache<NSString, RenderedBackground> { Self.sharedCache }

    init(directory: URL) {
        self.directory = directory
    }

    /// 覚えの鍵（置き場所が違えば別の画像）。
    private func cacheKey(_ key: String) -> NSString {
        directory.appendingPathComponent(key).path as NSString
    }

    /// 手元に無くてサーバーへ取りに行っている画像のキーと、届くのを待っている頼み（メインスレッドだけで触る）。
    /// 同じ画像を2つ目の頼みが待つ時に、前は黙って捨てていたので、そのページの背景が白いまま残った（12/22）。
    private var fetching: [String: [(StudyPage, Waiter)]] = [:]

    struct Waiter {
        var completion: @MainActor @Sendable (RenderedBackground) -> Void
        var failed: (@MainActor @Sendable () -> Void)?
    }

    /// 背景を返す（覚えていればすぐ、無ければ読んでから。どちらもメインスレッド）。
    /// 手元に画像が無い時は、家のサーバーから取ってきてからもう一度読む（同期は画像を後から少しずつ取るため、
    /// 開いたページの背景がまだ届いていないことがある）。読めなかった時・取れなかった時は failed を呼ぶ
    /// （呼ぶ側が「敷いた」印を外して、次に見えた時にもう一度頼めるように）。
    @MainActor
    func load(_ page: StudyPage, fetchIfMissing: Bool = true,
              failed: (@MainActor @Sendable () -> Void)? = nil,
              completion: @escaping @MainActor @Sendable (RenderedBackground) -> Void) {
        let key = page.imageKey
        guard !key.isEmpty else { failed?(); return }
        if let cached = cache.object(forKey: cacheKey(key)) {
            completion(cached)
            return
        }
        let directory = directory
        let maxPixel = Int(min(max(page.imageWidth, page.imageHeight), 4096))
        queue.async { [self] in
            guard let image = PageBackgroundImage.load(page, directory: directory, maxPixel: max(maxPixel, 320)) else {
                let missing = !FileManager.default.fileExists(atPath: directory.appendingPathComponent(key).path)
                Task { @MainActor in
                    if fetchIfMissing, missing {
                        self.fetchThenLoad(page, waiter: Waiter(completion: completion, failed: failed))
                    } else {
                        failed?()
                    }
                }
                return
            }
            let rendered = RenderedBackground(image: image, pixelsPerPoint: Self.marker)
            cache.setObject(rendered, forKey: cacheKey(key), cost: image.width * image.height * 4)
            Task { @MainActor in completion(rendered) }
        }
    }

    @MainActor
    private func fetchThenLoad(_ page: StudyPage, waiter: Waiter) {
        let key = page.imageKey
        guard HomeSyncFiles.isSafeBlobKey(key), let sync = AppServices.shared?.sync else {
            waiter.failed?()
            return
        }
        if fetching[key] != nil {
            fetching[key, default: []].append((page, waiter))
            return
        }
        fetching[key] = [(page, waiter)]
        Task { @MainActor in
            let data = await sync.ensureBlob(key)
            let waiting = self.fetching.removeValue(forKey: key) ?? []
            for (page, waiter) in waiting {
                if data == nil {
                    waiter.failed?()
                } else {
                    self.load(page, fetchIfMissing: false, failed: waiter.failed, completion: waiter.completion)
                }
            }
        }
    }
}
