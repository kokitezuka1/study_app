import CoreGraphics
import Foundation
import PDFKit
import UIKit
import Vision

/// ノート内検索のための、ページの文字の配置を作って覚えておく（今のアプリの PageTextLayoutService）。
///
/// - PDF から作ったページ: PDF に入っている文字をそのまま使う（読み取りの間違いが無く、速い）。
///   手書きがあれば、手書きだけを描いた絵を Vision で読み、行を足す。
/// - 写真・プリントのページ: 背景と手書きを1枚に描いて Vision で読む。
/// - 白紙で手書きも無いページ: 読まない。
///
/// 端末の中だけで読む（どこにも送らない）。裏の直列キューで1ページずつ読む。
final class PageTextIndex: @unchecked Sendable {
    /// Vision に渡す絵の長い辺（ピクセル）。今のアプリと同じ 3200。
    static let maxSide: Double = 3200

    private let queue = DispatchQueue(label: "notes.text-index", qos: .utility)
    private let lock = NSLock()
    private var cache: [String: (signature: String, layout: PageTextLayout)] = [:]
    /// 走らせた回の番号。cancel で増やし、古い回の続きを止める。
    private var generation = 0
    private let imageDirectory: URL
    private let pdfURL: URL
    private let pageMapURL: URL

    init(imageDirectory: URL, pdfURL: URL, pageMapURL: URL) {
        self.imageDirectory = imageDirectory
        self.pdfURL = pdfURL
        self.pageMapURL = pageMapURL
    }

    /// 手書きを書き足したり消したり、背景を変えたりすると変わる値。
    nonisolated static func signature(_ page: StudyPage) -> String {
        var hasher = Hasher()
        hasher.combine(page.imageKey)
        hasher.combine(page.templateStyle?.rawValue ?? "")
        hasher.combine(Locale.preferredLanguages.first ?? "")
        for stroke in page.strokes where !stroke.isMarker {
            hasher.combine(stroke.id)
            hasher.combine(stroke.points.count)
            if let first = stroke.points.first {
                hasher.combine(first.x)
                hasher.combine(first.y)
            }
        }
        return String(hasher.finalize())
    }

    /// 覚えている配置（ページが変わっていれば nil）。
    func cached(_ page: StudyPage) -> PageTextLayout? {
        let signature = Self.signature(page)
        lock.lock(); defer { lock.unlock() }
        guard let entry = cache[page.id], entry.signature == signature else { return nil }
        return entry.layout
    }

    func cachedLayouts(for pages: [StudyPage]) -> [String: PageTextLayout] {
        var result: [String: PageTextLayout] = [:]
        for page in pages {
            if let layout = cached(page) { result[page.id] = layout }
        }
        return result
    }

    /// まだ読んでいないページ。
    func pending(_ pages: [StudyPage]) -> [StudyPage] {
        pages.filter { cached($0) == nil }
    }

    /// 読みかけの回を止める（読み終えたページは覚えたまま）。
    func cancel() {
        lock.lock(); generation += 1; lock.unlock()
    }

    /// まだ読んでいないページを順に読む。1ページ読むたびに progress（読んだ数, 全体）、終わったら completion。どちらもメインスレッド。
    func index(
        _ pages: [StudyPage],
        progress: @escaping @MainActor @Sendable (Int, Int) -> Void,
        completion: @escaping @MainActor @Sendable () -> Void
    ) {
        let todo = pending(pages)
        guard !todo.isEmpty else {
            Task { @MainActor in completion() }
            return
        }
        lock.lock(); generation += 1; let run = generation; lock.unlock()
        queue.async { [self] in
            let map = PDFPageMapFile.read(pageMapURL)
            let pdf = map.isEmpty ? nil : PDFDocument(url: pdfURL)
            for (done, page) in todo.enumerated() {
                lock.lock(); let stopped = generation != run; lock.unlock()
                if stopped { return }
                let pdfPage = page.usesTemplate ? nil : map[page.id].flatMap { pdf?.page(at: $0) }
                let layout = autoreleasepool { recognize(page, pdfPage: pdfPage) }
                lock.lock(); cache[page.id] = (Self.signature(page), layout); lock.unlock()
                let count = done + 1, total = todo.count
                Task { @MainActor in progress(count, total) }
            }
            Task { @MainActor in completion() }
        }
    }

    // MARK: 読み取り（裏のキュー）

    private func recognize(_ page: StudyPage, pdfPage: PDFPage?) -> PageTextLayout {
        let ink = page.strokes.filter { !$0.isMarker }
        let size = CGSize(width: page.imageWidth, height: page.imageHeight)
        guard size.width > 0, size.height > 0 else { return PageTextLayout([]) }
        if let pdfPage {
            let printed = Self.pdfLines(pdfPage, imageSize: size)
            if !printed.isEmpty {
                let handwritten = ink.isEmpty ? [] : Self.recognize(Self.render(page: page, strokes: ink, background: nil))
                return PageTextLayout(printed + handwritten)
            }
        }
        let background: CGImage? = pdfPage.flatMap { Self.renderPDF($0, imageSize: size) }
            ?? PageBackgroundImage.load(page, directory: imageDirectory, maxPixel: Int(Self.maxSide))
        if background == nil, ink.isEmpty { return PageTextLayout([]) }
        return PageTextLayout(Self.recognize(Self.render(page: page, strokes: ink, background: background)))
    }

    /// 背景と手書きを1枚の絵にする（画像の座標はページと同じ比率。長い辺は maxSide まで）。
    nonisolated static func render(page: StudyPage, strokes: [Stroke], background: CGImage?) -> (image: CGImage, scale: Double)? {
        let longSide = max(page.imageWidth, page.imageHeight)
        let scale = min(1.5, maxSide / longSide)
        let size = CGSize(width: (page.imageWidth * scale).rounded(), height: (page.imageHeight * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            if let background {
                NotePDFExporter.drawUpright(background, in: CGRect(origin: .zero, size: size), in: context)
            }
            context.saveGState()
            context.scaleBy(x: scale, y: scale)
            NotePDFExporter.drawInk(strokes, width: page.imageWidth, height: page.imageHeight, in: context)
            context.restoreGState()
        }
        guard let cgImage = image.cgImage else { return nil }
        return (cgImage, scale)
    }

    nonisolated static func renderPDF(_ page: PDFPage, imageSize: CGSize) -> CGImage? {
        let longSide = max(imageSize.width, imageSize.height)
        let scale = min(1.5, maxSide / longSide)
        let target = CGSize(width: (imageSize.width * scale).rounded(), height: (imageSize.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: target))
            page.thumbnail(of: target, for: .cropBox).draw(in: CGRect(origin: .zero, size: target))
        }.cgImage
    }

    /// Vision で文字を読む。返す座標はページの画像座標。
    nonisolated static func recognize(_ rendered: (image: CGImage, scale: Double)?) -> [TextLine] {
        guard let rendered else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = recognitionLanguages
        let handler = VNImageRequestHandler(cgImage: rendered.image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let w = Double(rendered.image.width) / rendered.scale
        let h = Double(rendered.image.height) / rendered.scale
        func toPage(_ box: CGRect) -> CGRect {
            // Vision の枠は 0〜1・左下が原点。
            CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
        }
        var lines: [TextLine] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            var chars: [CGRect] = []
            for index in text.indices {
                let range = index..<text.index(after: index)
                guard let box = try? candidate.boundingBox(for: range) else {
                    chars = []
                    break
                }
                chars.append(toPage(box.boundingBox))
            }
            lines.append(TextLine(text: text, bounds: toPage(observation.boundingBox), chars: chars))
        }
        return lines
    }

    /// 端末の言語に合わせた、Vision の読む言語（優先順）。今のアプリの「文書の言語」の既定と同じく日本語を先に。
    nonisolated static var recognitionLanguages: [String] {
        switch Locale.preferredLanguages.first?.prefix(2) {
        case "en": ["en-US", "ja-JP"]
        case "zh": ["zh-Hans", "en-US"]
        case "ko": ["ko-KR", "en-US"]
        default: ["ja-JP", "en-US"]
        }
    }

    /// PDF に入っている文字を、ページの画像座標の行にする。改行と、行が大きく上下に飛んだ所で行を分ける。
    nonisolated static func pdfLines(_ page: PDFPage, imageSize: CGSize) -> [TextLine] {
        guard let string = page.string, !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let box = page.bounds(for: .cropBox)
        let quarter = ((page.rotation % 360) + 360) % 360
        let turned = quarter == 90 || quarter == 270
        let displayWidth = turned ? box.height : box.width
        let displayHeight = turned ? box.width : box.height
        guard displayWidth > 0, displayHeight > 0 else { return [] }
        let transform = page.transform(for: .cropBox)
        let sx = imageSize.width / displayWidth, sy = imageSize.height / displayHeight
        func toImage(_ r: CGRect) -> CGRect {
            let t = r.applying(transform)
            return CGRect(x: t.minX * sx, y: (displayHeight - t.maxY) * sy, width: t.width * sx, height: t.height * sy)
        }

        var lines: [TextLine] = []
        var text = ""
        var rects: [CGRect] = []
        var last: CGRect?
        func flush() {
            defer { text = ""; rects = []; last = nil }
            let solid = rects.filter { $0.width > 0 && $0.height > 0 }
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty, !solid.isEmpty else { return }
            let bounds = solid.reduce(CGRect.null) { $0.union($1) }
            // 空白など枠の無い文字は、前の文字の右に細く置く（行の枠の外へ飛ばさない）。
            var filled: [CGRect] = []
            for r in rects {
                if r.width > 0, r.height > 0 {
                    filled.append(r)
                } else {
                    let prev = filled.last ?? CGRect(x: bounds.minX, y: bounds.minY, width: 0, height: bounds.height)
                    filled.append(CGRect(x: prev.maxX, y: prev.minY, width: 0, height: prev.height))
                }
            }
            lines.append(TextLine(text: text, bounds: bounds, chars: filled))
        }
        var offset = 0
        for character in string {
            let length = character.utf16.count
            defer { offset += length }
            if character.isNewline {
                flush()
                continue
            }
            let r = toImage(page.characterBounds(at: offset))
            if let previous = last, r.width > 0, r.height > 0,
               abs(r.midY - previous.midY) > max(previous.height, r.height) {
                flush()
            }
            text.append(character)
            rects.append(r)
            if r.width > 0, r.height > 0 { last = r }
        }
        flush()
        return lines
    }
}
