import CoreGraphics
import Foundation
import UIKit

/// 一覧に出す、ノートの1ページ目の小さな絵（フリーボードのボードや、メモのギャラリー表示と同じ見せ方）。
///
/// 白地 → PDF の背景 → 手書き → 画像 → テキスト の順に描く（PDF の書き出しと同じ順・同じ描き方）。
/// 裏の直列キューで描き、出来たらメインスレッドで返す。ノートの id と更新日時で覚えておく。
final class NoteThumbnailRenderer: @unchecked Sendable {
    /// 絵の幅（ピクセル）。一覧の1枚は 200 点前後なので、Retina で足りる大きさ。
    static let pixelWidth: Double = 480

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
            guard let image = Self.draw(page: page, background: background, imageDirectory: imageDirectory) else { return }
            let rendered = RenderedThumbnail(image: image)
            cache.setObject(rendered, forKey: key as NSString)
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
    static func draw(page: StudyPage, background: CGImage?, imageDirectory: URL, pixelWidth: Double = NoteThumbnailRenderer.pixelWidth) -> UIImage? {
        guard page.imageWidth > 0, page.imageHeight > 0 else { return nil }
        let scale = pixelWidth / page.imageWidth
        let size = CGSize(width: pixelWidth, height: (page.imageHeight * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            // UIGraphicsImageRenderer の座標は左上が原点・y が下向き（ページの画像座標と同じ向き）。
            if let background {
                NotePDFExporter.drawUpright(background, in: CGRect(origin: .zero, size: size), in: context)
            }
            context.saveGState()
            context.scaleBy(x: scale, y: scale)
            NotePDFExporter.drawInk(page.strokes, width: page.imageWidth, height: page.imageHeight, in: context)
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
}
