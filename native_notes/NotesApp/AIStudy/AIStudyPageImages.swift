import CoreGraphics
import Foundation
import PDFKit
import UIKit

// AI に送るページの絵（長辺1568px以内の JPEG。今のアプリの AiImageCache / prepareImagesForAi と同じ大きさ）。

/// ページの絵を作る口（テストでは偽物に差し替える）。
protocol AIStudyPageImaging: Sendable {
    /// ページごとの JPEG（作れなかったページは飛ばす）。
    func jpegs(for pages: [StudyPage]) async -> [Data]
}

enum AIStudyPages {
    /// Claude の画像入力に合う長辺（今のアプリと同じ 1568px）。
    static let maxSide: Double = 1568

    /// 間違えた回数（付箋の ng）が1回以上ある付箋を含むページ（collectWeakPages と同じ選び方）。
    static func weakPages(_ doc: StudyDocument) -> [StudyPage] {
        doc.pages.filter { page in page.stickers.contains { wrongCount($0) > 0 } }
    }

    /// 付箋の間違えた回数（Dart の Sticker.wrongCount、JSON の ng）。
    static func wrongCount(_ sticker: MarkerSticker) -> Int {
        sticker.extra["ng"]?.intValue ?? 0
    }

    /// ページの大きさで割った枠（0〜1、小数4桁。marker_suggestion_service の norm と同じ）。
    static func normalized(_ rect: CGRect, page: StudyPage) -> [Double] {
        let w = page.imageWidth > 0 ? page.imageWidth : 1
        let h = page.imageHeight > 0 ? page.imageHeight : 1
        func round4(_ v: Double) -> Double { (min(max(v, 0), 1) * 10000).rounded() / 10000 }
        return [round4(rect.minX / w), round4(rect.minY / h), round4(rect.width / w), round4(rect.height / h)]
    }
}

/// 端末の中で、背景（プリントの写真・PDF）・手書き・貼った画像・テキストを1枚の JPEG にする。
/// 重いので裏の直列キューで描く。
final class AIStudyPageRenderer: AIStudyPageImaging, @unchecked Sendable {
    private let queue = DispatchQueue(label: "notes.ai-study.render", qos: .userInitiated)
    private let imageDirectory: URL
    private let pdfURL: URL
    private let pageMapURL: URL

    /// 例: `AIStudyPageRenderer(imageDirectory: store.images.directory, pdfURL: store.pdfURL(noteID: doc.id), pageMapURL: store.pageMapURL(noteID: doc.id))`
    init(imageDirectory: URL, pdfURL: URL, pageMapURL: URL) {
        self.imageDirectory = imageDirectory
        self.pdfURL = pdfURL
        self.pageMapURL = pageMapURL
    }

    func jpegs(for pages: [StudyPage]) async -> [Data] {
        let list = Array(pages.prefix(AIStudyRequest.maxImages))
        let imageDirectory = imageDirectory
        let pdfURL = pdfURL
        let pageMapURL = pageMapURL
        return await withCheckedContinuation { continuation in
            queue.async {
                let map = PDFPageMapFile.read(pageMapURL)
                let pdf = map.isEmpty ? nil : PDFDocument(url: pdfURL)
                var out: [Data] = []
                for page in list {
                    let data: Data? = autoreleasepool {
                        let pdfPage = page.usesTemplate ? nil : map[page.id].flatMap { pdf?.page(at: $0) }
                        return Self.jpeg(page: page, pdfPage: pdfPage, imageDirectory: imageDirectory)
                    }
                    if let data { out.append(data) }
                }
                continuation.resume(returning: out)
            }
        }
    }

    /// 1ページを長辺1568pxの JPEG（品質0.85）にする。
    nonisolated static func jpeg(page: StudyPage, pdfPage: PDFPage?, imageDirectory: URL) -> Data? {
        guard page.imageWidth > 0, page.imageHeight > 0 else { return nil }
        let longSide = max(page.imageWidth, page.imageHeight)
        let pixelWidth = page.imageWidth * (AIStudyPages.maxSide / longSide)
        let size = CGSize(width: page.imageWidth, height: page.imageHeight)
        let background: CGImage? = pdfPage.flatMap { PageTextIndex.renderPDF($0, imageSize: size) }
            ?? PageBackgroundImage.load(page, directory: imageDirectory, maxPixel: Int(AIStudyPages.maxSide))
        let image = NoteThumbnailRenderer.draw(page: page, background: background,
                                               imageDirectory: imageDirectory, pixelWidth: pixelWidth)
        return image?.jpegData(compressionQuality: 0.85)
    }
}
