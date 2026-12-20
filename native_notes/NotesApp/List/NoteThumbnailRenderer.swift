import CoreGraphics
import Foundation
import UIKit

/// 一覧に出す、ノートの1ページ目の小さな絵（フリーボードのボードや、メモのギャラリー表示と同じ見せ方）。
///
/// 白地 → PDF の背景 → 手書き → 画像 → テキスト の順に描く（PDF の書き出しと同じ順・同じ描き方）。
/// 裏の直列キューで描き、出来たらメインスレッドで返す。
/// - メモリ: ノートの id と更新日時で覚えておく（すぐ返せる）。
/// - ディスク: Caches/Thumbnails/notes に、1ページ目の中身と背景の PDF の版から作った指紋で置く
///   （起動し直しても描かずに出せる。名前の変更など、1ページ目が変わらない更新でも描き直さない）。
/// - 開いた PDF は少しの間覚えておく（前はノートごと・描くたびに開き直していた）。
final class NoteThumbnailRenderer: @unchecked Sendable {
    /// 絵の幅（ピクセル）。一覧の1枚は 185〜330 点（iPhone は3倍、iPad・Mac は2倍の画面）なので、
    /// 引き伸ばしてぼやけない大きさにする（前は 480 で、本人の「画質が少し低い」の元になっていた）。
    static let pixelWidth: Double = 720
    /// 覚えておく絵の合計（バイト）。枚数ではなく大きさで決める（大きな絵を200枚覚えるとメモリを使いすぎる）。
    static let cacheLimitBytes = 96 * 1024 * 1024

    private let queue = DispatchQueue(label: "notes.thumbnail", qos: .utility)
    private let cache = NSCache<NSString, RenderedThumbnail>()
    private let imageDirectory: URL
    private let pdfURL: @Sendable (String) -> URL
    private let pageMapURL: @Sendable (String) -> URL
    /// 裏のキューの中だけで使う。
    private let pdfs = PDFImporterCache()
    private let disk: ThumbnailDiskCache

    init(imageDirectory: URL, pdfURL: @escaping @Sendable (String) -> URL, pageMapURL: @escaping @Sendable (String) -> URL,
         disk: ThumbnailDiskCache = ThumbnailDiskCache(name: "notes", maxFiles: 600, keepsOnePerNote: true)) {
        self.imageDirectory = imageDirectory
        self.pdfURL = pdfURL
        self.pageMapURL = pageMapURL
        self.disk = disk
        cache.countLimit = 200
        cache.totalCostLimit = Self.cacheLimitBytes
    }

    /// 覚えている絵があれば返す（ノートが変わっていれば nil）。
    func cached(for document: StudyDocument) -> UIImage? {
        cache.object(forKey: Self.key(document) as NSString)?.image
    }

    /// 画像を取りに行っているノート（メインスレッドだけで触る）。
    private var fetchingNotes: Set<String> = []

    /// 1ページ目を描く。出来たら completion（メインスレッド）。ページが無ければ呼ばない。
    /// 1ページ目の背景や貼った画像がまだ届いていなければ、まず今ある分で描いて返し、
    /// 家のサーバーから取れたら描き直してもう一度 completion を呼ぶ。
    func render(_ document: StudyDocument, fetchIfMissing: Bool = true,
                completion: @escaping @MainActor @Sendable (UIImage) -> Void) {
        if let image = cached(for: document) {
            Task { @MainActor in completion(image) }
            return
        }
        guard let page = document.pages.first else { return }
        let key = Self.key(document)
        let noteID = document.id
        queue.async { [self] in
            // 同じノートの頼みが続いた時（一覧の描き直し）、先の分で描けていれば使う。
            if let done = cache.object(forKey: key as NSString) {
                Task { @MainActor in completion(done.image) }
                return
            }
            let background = pdfBackgroundSource(noteID: noteID, page: page)
            let fingerprint = ThumbnailFingerprint.of(page, extra: "note|\(Self.pixelWidth)|\(background?.stamp ?? "")")
            // 背景や貼った画像がまだ同期で届いていない時は、描いても覚えない（届いた後に描き直すため）。
            let missingImage = background == nil && Self.hasMissingImage(page, directory: imageDirectory)
            let image: UIImage
            if !missingImage, let stored = disk.image(noteID: noteID, fingerprint: fingerprint) {
                image = stored
            } else {
                let backgroundImage = background.flatMap { source in
                    try? source.importer.renderImage(pageAt: source.index, pixelsPerPoint: Self.pixelWidth / source.width)
                } ?? PageBackgroundImage.load(page, directory: imageDirectory, maxPixel: Int(Self.pixelWidth * 1.5))
                guard let drawn = Self.draw(page: page, background: backgroundImage, imageDirectory: imageDirectory, usedArea: true) else { return }
                if !missingImage { disk.store(drawn, noteID: noteID, fingerprint: fingerprint) }
                image = drawn
            }
            let rendered = RenderedThumbnail(image: image)
            if !missingImage { cache.setObject(rendered, forKey: key as NSString, cost: rendered.byteCost) }
            Task { @MainActor in
                completion(rendered.image)
                if missingImage && fetchIfMissing { self.fetchImagesThenRender(document, page: page, completion: completion) }
            }
        }
    }

    /// 1ページ目の画像を家のサーバーから取り、取れたら描き直す（1回だけ）。
    @MainActor
    private func fetchImagesThenRender(_ document: StudyDocument, page: StudyPage,
                                       completion: @escaping @MainActor @Sendable (UIImage) -> Void) {
        guard let sync = AppServices.shared?.sync, !fetchingNotes.contains(document.id) else { return }
        let directory = imageDirectory
        let keys = ([page.imageKey] + page.imageNotes.map(\.imageKey)).filter { key in
            HomeSyncFiles.isSafeBlobKey(key)
                && !FileManager.default.fileExists(atPath: directory.appendingPathComponent(key).path)
        }
        guard !keys.isEmpty else { return }
        fetchingNotes.insert(document.id)
        Task { @MainActor in
            var fetched = false
            for key in keys {
                if await sync.ensureBlob(key) != nil { fetched = true }
            }
            self.fetchingNotes.remove(document.id)
            if fetched { self.render(document, fetchIfMissing: false, completion: completion) }
        }
    }

    /// ページの背景か貼った画像のファイルが、まだ手元に無いか。
    private static func hasMissingImage(_ page: StudyPage, directory: URL) -> Bool {
        let keys = [page.imageKey] + page.imageNotes.map(\.imageKey)
        return keys.contains { key in
            !key.isEmpty && !FileManager.default.fileExists(atPath: directory.appendingPathComponent(key).path)
        }
    }

    /// PDF から作ったページなら、その PDF のページ（開いた PDF・ページ番号・幅・PDF の版）。裏のキューの中だけで呼ぶ。
    private func pdfBackgroundSource(noteID: String, page: StudyPage) -> PDFThumbnailSource? {
        guard !page.usesTemplate else { return nil }
        let url = pdfURL(noteID)
        guard let index = pdfs.pageMap(at: pageMapURL(noteID))[page.id],
              let importer = pdfs.importer(at: url),
              let size = try? importer.pageSize(at: index),
              size.width > 0,
              let stamp = PDFImporterCache.stamp(of: url)
        else { return nil }
        return PDFThumbnailSource(importer: importer, index: index, width: size.width, stamp: "\(stamp)#\(index)")
    }

    /// ページを幅 `pixelWidth` の画像にする（縦は、ページの縦横比のまま）。
    /// 隠した層・レイヤーは描かない。`usedArea` のとき、ページの外に広げたページは使った所まで描く（PDF の書き出しと同じ）。
    /// 付箋の切り抜きや AI に渡す絵など、ページの座標のままの絵が要る所は、ページだけ（`usedArea` なし）で描く。
    static func draw(page original: StudyPage, background: CGImage?, imageDirectory: URL,
                     pixelWidth: Double = NoteThumbnailRenderer.pixelWidth, usedArea: Bool = false) -> UIImage? {
        guard original.imageWidth > 0, original.imageHeight > 0 else { return nil }
        let page = original.visibleForRendering
        let area = usedArea
            ? PageExportArea.rect(for: page)
            : CGRect(x: 0, y: 0, width: page.imageWidth, height: page.imageHeight)
        let paper = PageExportArea.paperRect(in: area, page: page)
        let scale = pixelWidth / Double(area.width)
        let size = CGSize(width: pixelWidth, height: (Double(area.height) * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            // UIGraphicsImageRenderer の座標は左上が原点・y が下向き（ページの画像座標と同じ向き）。
            if let background, original.showsBackground {
                let k = CGFloat(scale)
                NotePDFExporter.drawUpright(background, in: CGRect(
                    x: paper.minX * k, y: paper.minY * k, width: paper.width * k, height: paper.height * k
                ), in: context)
            }
            context.saveGState()
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -area.minX, y: -area.minY)
            NotePDFExporter.drawInk(page.strokes, in: area, context: context)
            NotePDFExporter.imageLayer(directory: imageDirectory)(page, context)
            TextNoteDrawing.layer(page, context)
            context.restoreGState()
        }
    }

    /// 覚えておく鍵。String で持ち、NSCache に渡す時だけ NSString にする（@Sendable の中へ NSString を持ち込まない）。
    private static func key(_ document: StudyDocument) -> String {
        "\(document.id)@\(document.updatedAt.timeIntervalSinceReferenceDate)"
    }
}

final class RenderedThumbnail: @unchecked Sendable {
    let image: UIImage

    init(image: UIImage) {
        self.image = image
    }

    /// 覚えておく時の重さ（だいたいのバイト数。幅×高さ×4）。
    var byteCost: Int {
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        return max(Int(pixels) * 4, 1)
    }
}

/// 小さな絵の背景にする PDF のページ。
struct PDFThumbnailSource {
    let importer: PDFPageImporter
    let index: Int
    /// ページの幅（PDF の点）。
    let width: Double
    /// PDF の版とページ番号（指紋に入れる）。
    let stamp: String
}
