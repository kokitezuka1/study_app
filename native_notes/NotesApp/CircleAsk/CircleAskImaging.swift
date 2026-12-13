import CoreGraphics
import Foundation
import PDFKit
import PencilKit
import UIKit
import Vision

// 「囲んで質問」の絵: ページの枠の中を細かく描く・囲みの外を薄くする・AI に送る JPEG にする・Vision で文字を読む。
// どれも重いので裏の直列キューで行う（表のスレッドを止めない）。

// MARK: - ページの枠を描く

/// ページの枠（画像座標）の中を、背景（写真・PDF）・貼った画像・手書き・テキストボックスを重ねて描く。
/// 編集画面は `circleAskPageImage` の中でこれを使えばよい。
struct CircleAskPageRenderer: Sendable {
    let imageDirectory: URL
    let pdfURL: URL
    let pageMapURL: URL

    /// 背景の絵の長い辺の上限（ピクセル。メモリを使いすぎない）。
    static let maxBackgroundSide: CGFloat = 4096
    private static let queue = DispatchQueue(label: "notes.circle-ask.render", qos: .userInitiated)

    /// 例: `CircleAskPageRenderer(imageDirectory: store.images.directory, pdfURL: store.pdfURL(noteID: doc.id), pageMapURL: store.pageMapURL(noteID: doc.id))`
    init(imageDirectory: URL, pdfURL: URL, pageMapURL: URL) {
        self.imageDirectory = imageDirectory
        self.pdfURL = pdfURL
        self.pageMapURL = pageMapURL
    }

    func image(page: StudyPage, rect: CGRect, maxPixel: Int) async -> CircleAskImageBox? {
        let imageDirectory = imageDirectory
        let pdfURL = pdfURL
        let pageMapURL = pageMapURL
        return await withCheckedContinuation { (continuation: CheckedContinuation<CircleAskImageBox?, Never>) in
            Self.queue.async {
                let box: CircleAskImageBox? = autoreleasepool {
                    let map: [String: Int] = page.usesTemplate ? [:] : PDFPageMapFile.read(pageMapURL)
                    let pdfPage: PDFPage? = map[page.id].flatMap { index in PDFDocument(url: pdfURL)?.page(at: index) }
                    guard let image = Self.render(page: page, pdfPage: pdfPage, rect: rect, maxPixel: maxPixel,
                                                  imageDirectory: imageDirectory) else { return nil }
                    return CircleAskImageBox(image: image)
                }
                continuation.resume(returning: box)
            }
        }
    }

    /// 枠の中を描く（裏のキューで呼ぶ）。白地。枠がページ（広げたページは広げた所まで）の外なら nil。
    /// 隠した層・レイヤーは描かない。
    nonisolated static func render(page original: StudyPage, pdfPage sourcePDF: PDFPage?, rect: CGRect, maxPixel: Int, imageDirectory: URL) -> CGImage? {
        guard original.imageWidth > 0, original.imageHeight > 0 else { return nil }
        let page = original.visibleForRendering
        let pdfPage = page.showsBackground ? sourcePDF : nil
        let pageRect = CGRect(x: 0, y: 0, width: page.imageWidth, height: page.imageHeight)
        let crop = rect.standardized.intersection(page.boardRect)
        guard !crop.isNull, crop.width >= 1, crop.height >= 1 else { return nil }
        let scale = CircleAskGeometry.renderScale(for: crop, maxPixel: maxPixel)
        let size = CGSize(width: max(1, (crop.width * scale).rounded()), height: max(1, (crop.height * scale).rounded()))

        let backgroundSide = min(maxBackgroundSide, max(pageRect.width, pageRect.height) * scale)
        let background: CGImage? = pdfPage.flatMap { renderPDF($0, pageSize: pageRect.size, longSide: backgroundSide) }
            ?? PageBackgroundImage.load(page, directory: imageDirectory, maxPixel: max(1, Int(backgroundSide)))
        let ink = page.strokes.filter { !$0.isMarker }
        // 手書きは枠の中だけを、この細かさで描かせる（ページ全体を描いてから切らない）。
        let inkImage: CGImage? = ink.isEmpty ? nil : InkBridge.drawing(from: ink).image(from: crop, scale: scale).cgImage
        let imageLayer = NotePDFExporter.imageLayer(directory: imageDirectory)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            context.saveGState()
            // ここから先はページの画像座標で描く（枠の左上が絵の左上になる）。
            context.scaleBy(x: size.width / crop.width, y: size.height / crop.height)
            context.translateBy(x: -crop.minX, y: -crop.minY)
            context.clip(to: crop)
            if let background {
                NotePDFExporter.drawUpright(background, in: pageRect, in: context)
            }
            imageLayer(page, context)
            if let inkImage {
                NotePDFExporter.drawUpright(inkImage, in: crop, in: context)
            }
            TextNoteDrawing.layer(page, context)
            context.restoreGState()
        }
        return image.cgImage
    }

    /// PDF のページを、長い辺 longSide ピクセルの絵にする（白地）。
    nonisolated static func renderPDF(_ page: PDFPage, pageSize: CGSize, longSide: CGFloat) -> CGImage? {
        let longest = max(pageSize.width, pageSize.height)
        guard longest > 0, longSide > 0 else { return nil }
        let k = longSide / longest
        let target = CGSize(width: max(1, (pageSize.width * k).rounded()), height: max(1, (pageSize.height * k).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: target))
            page.thumbnail(of: target, for: .cropBox).draw(in: CGRect(origin: .zero, size: target))
        }.cgImage
    }
}

// MARK: - 囲みの外を薄くして、送る JPEG にする

/// 薄くした絵と、AI に送る JPEG。
struct CircleAskPreparedImage: @unchecked Sendable {
    let image: CGImage
    let jpeg: Data
    let fadedOutside: Bool
}

enum CircleAskImageProcessing {
    /// host に頼む絵の長い辺（ピクセル）。送るときは AIImagePreparer で 1568px まで縮める。
    static let renderPixels = 2048
    /// 囲みの外を白で覆う濃さ（0 で覆わない・1 で真っ白）。
    static let outsideFade: CGFloat = 0.72
    /// 囲んだ線のまわりで薄くしない幅（絵の長い辺に対する割合）。
    static let edgeMarginFraction: CGFloat = 0.04

    private static let queue = DispatchQueue(label: "notes.circle-ask.process", qos: .userInitiated)

    /// 囲みの外を薄くし、JPEG にする（裏のキュー）。
    static func prepare(_ box: CircleAskImageBox, region: CircleAskRegion) async -> CircleAskPreparedImage? {
        await withCheckedContinuation { (continuation: CheckedContinuation<CircleAskPreparedImage?, Never>) in
            queue.async {
                let result: CircleAskPreparedImage? = autoreleasepool {
                    let polygon = region.polygon
                    let faded = polygon.count >= 3
                        ? CircleAskImageProcessing.fade(box.image, crop: region.rect, polygon: polygon,
                                                        amount: CircleAskImageProcessing.outsideFade)
                        : nil
                    let image = faded ?? box.image
                    guard let jpeg = AIImagePreparer.jpeg(from: image) else { return nil }
                    return CircleAskPreparedImage(image: image, jpeg: jpeg, fadedOutside: faded != nil)
                }
                continuation.resume(returning: result)
            }
        }
    }

    /// 囲んだ線（ページの画像座標）の外を白で薄くした絵。線のすぐまわりは薄くしない（線に重なった文字を残す）。
    nonisolated static func fade(_ image: CGImage, crop: CGRect, polygon: [CGPoint], amount: CGFloat) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        let points = CircleAskGeometry.pixelPolygon(polygon, crop: crop, size: size)
        guard points.count >= 3, amount > 0 else { return nil }
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        let margin = max(size.width, size.height) * edgeMarginFraction
        let band = path.copy(strokingWithWidth: margin * 2, lineCap: .round, lineJoin: .round, miterLimit: 10)
        let picture = UIImage(cgImage: image)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let out = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            let full = CGRect(origin: .zero, size: size)
            picture.draw(in: full)
            // 外側（全体 − 囲み）を白で覆う。
            context.saveGState()
            context.addRect(full)
            context.addPath(path)
            context.clip(using: .evenOdd)
            context.setFillColor(UIColor.white.withAlphaComponent(amount).cgColor)
            context.fill(full)
            context.restoreGState()
            // 線のまわりの帯は元の絵に戻す。
            context.saveGState()
            context.addPath(band)
            context.clip()
            picture.draw(in: full)
            context.restoreGState()
        }
        return out.cgImage
    }
}

// MARK: - 文字を読む（Vision）

/// 切り抜いた絵の文字を、端末の中で読む（日本語・英語・正確さ優先）。
final class CircleAskTextReader: @unchecked Sendable {
    static let shared = CircleAskTextReader()
    static let languages = ["ja-JP", "en-US"]

    private let queue = DispatchQueue(label: "notes.circle-ask.ocr", qos: .userInitiated)

    func recognize(_ box: CircleAskImageBox) async -> String {
        await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            queue.async {
                let text = autoreleasepool { Self.recognizeNow(box.image) }
                continuation.resume(returning: text)
            }
        }
    }

    /// 読んだ文字（読む順に行を並べる）。読めなければ空。
    nonisolated static func recognizeNow(_ image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languages
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return ""
        }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        var lines: [TextLine] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            // Vision の枠は 0〜1・左下が原点。並べ替えのために左上が原点のピクセルにする。
            let box = observation.boundingBox
            let bounds = CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
            lines.append(TextLine(text: text, bounds: bounds, chars: []))
        }
        return PageTextLayout(lines).fullText
    }
}
