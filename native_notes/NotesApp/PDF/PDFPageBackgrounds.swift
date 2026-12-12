import CoreGraphics
import Foundation
import UIKit

/// 編集画面でページの下に敷く、PDF の背景。
///
/// ノートを PDF から作ると、PDF は `pdf/<id>.pdf`、ページの id → PDF のページ番号は
/// `pdf/<id>.pages.json` に置かれる（NoteFileImporter）。ここではそれを読み、
/// 見えているページだけを、いまの拡大率に合った細かさで、裏のキューで画像にする。
///
/// PDFPageImporter（PDFDocument）は同時に複数のスレッドで使えないので、描くのは1本の直列キューだけ。
final class PDFPageBackgrounds: @unchecked Sendable {
    /// 1ページの背景画像のピクセル数の上限（メモリを使いすぎないため。A4 なら横 2900 ピクセルほど）。
    /// これより拡大すると背景は少しぼやける（細かい所だけを描き分けるのは、後の改善）。
    static let maxPixelsPerPage: Double = 12_000_000
    /// 描いた画像を覚えておく量の上限（バイト）。
    static let cacheLimitBytes = 160 * 1024 * 1024

    private let importer: PDFPageImporter
    /// ページの id → PDF のページ番号。読み書きはメインスレッドだけ（ページの複製で増える）。
    private var pageMap: [String: Int]
    private let queue = DispatchQueue(label: "notes.pdf.background", qos: .userInitiated)
    private let cache = NSCache<NSString, RenderedBackground>()
    private let lock = NSLock()
    /// いま欲しい細かさ（ページの id → 1点あたりのピクセル数）。見えなくなったページは消す。
    private var wanted: [String: Double] = [:]

    init(importer: PDFPageImporter, pageMap: [String: Int]) {
        self.importer = importer
        self.pageMap = pageMap
        cache.totalCostLimit = Self.cacheLimitBytes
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
        return PDFPageBackgrounds(importer: importer, pageMap: valid)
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
    private let cache = NSCache<NSString, RenderedBackground>()

    init(directory: URL) {
        self.directory = directory
        cache.totalCostLimit = Self.cacheLimitBytes
    }

    /// 背景を返す（覚えていればすぐ、無ければ読んでから。どちらもメインスレッド）。読めなければ呼ばない。
    @MainActor
    func load(_ page: StudyPage, completion: @escaping @MainActor @Sendable (RenderedBackground) -> Void) {
        let key = page.imageKey
        guard !key.isEmpty else { return }
        if let cached = cache.object(forKey: key as NSString) {
            completion(cached)
            return
        }
        let directory = directory
        let maxPixel = Int(min(max(page.imageWidth, page.imageHeight), 4096))
        queue.async { [self] in
            guard let image = PageBackgroundImage.load(page, directory: directory, maxPixel: max(maxPixel, 320)) else { return }
            let rendered = RenderedBackground(image: image, pixelsPerPoint: Self.marker)
            cache.setObject(rendered, forKey: key as NSString, cost: image.width * image.height * 4)
            Task { @MainActor in completion(rendered) }
        }
    }
}
