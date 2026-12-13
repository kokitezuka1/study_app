import CoreGraphics
import Foundation
import UIKit

/// 一覧に出す、ノートの1ページ目の小さな絵（フリーボードのボードや、メモのギャラリー表示と同じ見せ方）。
///
/// 白地 → PDF の背景 → 手書き → 画像 → テキスト の順に描く（PDF の書き出しと同じ順・同じ描き方）。
/// 裏の直列キューで描き、出来たらメインスレッドで返す。ノートの id と更新日時で覚えておく。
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

    init(imageDirectory: URL, pdfURL: @escaping @Sendable (String) -> URL, pageMapURL: @escaping @Sendable (String) -> URL) {
        self.imageDirectory = imageDirectory
        self.pdfURL = pdfURL
        self.pageMapURL = pageMapURL
        cache.countLimit = 200
        cache.totalCostLimit = Self.cacheLimitBytes
    }

    /// 覚えている絵があれば返す（ノートが変わっていれば nil）。
    func cached(for document: StudyDocument) -> UIImage? {
        cache.object(forKey: Self.key(document) as NSString)?.image
    }

    /// 1ページ目を描く。出来たら completion（メインスレッド）。ページが無ければ呼ばない。
    func render(_ document: StudyDocument, completion: @escaping @MainActor @Sendable (UIImage) -> Void) {
        if let image = cached(for: document) {
            Task { @MainActor in completion(image) }
            return
        }
        guard let page = document.pages.first else { return }
        let key = Self.key(document)
        let noteID = document.id
        queue.async { [self] in
            let background = pdfBackground(noteID: noteID, page: page)
                ?? PageBackgroundImage.load(page, directory: imageDirectory, maxPixel: Int(Self.pixelWidth * 1.5))
            guard let image = Self.draw(page: page, background: background, imageDirectory: imageDirectory, usedArea: true) else { return }
            let rendered = RenderedThumbnail(image: image)
            cache.setObject(rendered, forKey: key as NSString, cost: rendered.byteCost)
            Task { @MainActor in completion(rendered.image) }
        }
    }

    /// PDF から作ったページなら、その PDF のページを小さく描く。
    private func pdfBackground(noteID: String, page: StudyPage) -> CGImage? {
        guard !page.usesTemplate,
              let data = try? Data(contentsOf: pageMapURL(noteID)),
              let map = try? JSONDecoder().decode([String: Int].self, from: data),
              let index = map[page.id],
              let importer = try? PDFPageImporter(url: pdfURL(noteID)),
              let size = try? importer.pageSize(at: index),
              size.width > 0
        else { return nil }
        return try? importer.renderImage(pageAt: index, pixelsPerPoint: Self.pixelWidth / size.width)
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
