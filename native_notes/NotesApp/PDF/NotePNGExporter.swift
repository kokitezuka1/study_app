import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// ノートのページを1枚ずつ PNG にする（今のアプリの「画像 (PNG)」の書き出し）。
/// 重ねる順と描き方は PDF の書き出し（NotePDFExporter）と同じ: 背景 → 手書き → 画像 → テキスト → 暗記マーカー。
enum NotePNGExporter {
    /// ページの画像ピクセル1つあたりの画素（150dpi のページを 225dpi ほどで書き出す）。
    static let pixelScale: CGFloat = 1.5

    private static let queue = DispatchQueue(label: "notes.png.export", qos: .utility)

    /// 1ページを画像にする（白地の上に重ねる）。裏のキューで呼んでよい。
    static func render(page original: StudyPage, layers: NotePDFLayers, background: NoteBackground?, scale requested: CGFloat = pixelScale) -> CGImage? {
        // 隠した層・レイヤーは描かない。ページの外に広げたページは、使った所まで描く（PDF の書き出しと同じ）。
        let page = original.visibleForRendering
        let area = PageExportArea.rect(for: page)
        // 大きなページ（広げたボード）でも 8192 画素に収まるよう、倍率を下げる。
        let longest = max(area.width, area.height, 1)
        let scale = min(requested, 8192 / longest)
        let width = Int((area.width * scale).rounded())
        let height = Int((area.height * scale).rounded())
        guard width > 0, height > 0, width <= 8192, height <= 8192,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        let box = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(box)
        // 背景は上下を戻す前の座標（CGContext のまま）で描くと正しい向きになる。
        if original.showsBackground, let image = background?(page) {
            context.interpolationQuality = .high
            let paper = PageExportArea.paperRect(in: area, page: page)
            context.draw(image, in: CGRect(
                x: paper.minX * scale, y: CGFloat(height) - paper.maxY * scale,
                width: paper.width * scale, height: paper.height * scale
            ))
        }
        // ここから先は、ページの画像ピクセル座標（左上が原点・y が下向き）。
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -area.minX, y: -area.minY)
        NotePDFExporter.drawInk(page.strokes, in: area, context: context)
        layers.images?(page, context)
        layers.texts?(page, context)
        layers.studyMarks?(page, context)
        context.restoreGState()
        return context.makeImage()
    }

    /// PNG のデータにする。
    static func pngData(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    /// ファイルの名前（「題名-3.png」。3 はノートの中のページの番号）。
    static func fileName(base: String, pageNumber: Int) -> String {
        "\(base)-\(pageNumber).png"
    }

    /// 裏のキューで書き出す。`pageNumbers` は document.pages と同じ数（ファイル名に使う元のページの番号、1始まり）。
    /// できたファイルの並びを main で返す。止めた・失敗した時は作りかけを消す。
    @discardableResult
    static func start(
        document: StudyDocument,
        pageNumbers: [Int],
        folder: URL,
        baseName: String,
        layers: NotePDFLayers = NotePDFLayers(),
        background: NoteBackground? = nil,
        completion: @escaping @Sendable (Result<[URL], Error>) -> Void
    ) -> NotePDFExportJob {
        let progress = Progress(totalUnitCount: Int64(document.pages.count))
        let job = NotePDFExportJob(progress: progress)
        queue.async {
            var written: [URL] = []
            let result: Result<[URL], Error>
            do {
                guard !document.pages.isEmpty else { throw NotePDFExporter.ExportError.noPages }
                for (offset, page) in document.pages.enumerated() {
                    if progress.isCancelled { throw NotePDFExporter.ExportError.cancelled }
                    let number = offset < pageNumbers.count ? pageNumbers[offset] : offset + 1
                    let url = folder.appendingPathComponent(fileName(base: baseName, pageNumber: number))
                    try autoreleasepool {
                        guard let image = render(page: page, layers: layers, background: background),
                              let data = pngData(image) else {
                            throw NotePDFExporter.ExportError.cannotCreate
                        }
                        try data.write(to: url, options: .atomic)
                    }
                    written.append(url)
                    progress.completedUnitCount += 1
                }
                result = .success(written)
            } catch {
                for url in written { try? FileManager.default.removeItem(at: url) }
                result = .failure(error)
            }
            DispatchQueue.main.async {
                completion(result)
            }
        }
        return job
    }
}
