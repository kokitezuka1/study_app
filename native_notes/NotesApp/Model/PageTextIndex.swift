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
///
/// 1冊の編集画面で1つを、ノート内検索・目次・ノートのAI が一緒に使う（どれもメインスレッドから頼む）。
/// 本棚の検索の読み取り（GlobalSearchOCRRunner）は1冊ずつ別のものを作る。
/// どのスレッドから同時に呼んでもよい:
/// - 覚えた配置（cache）と頼まれている回（jobs）は lock の中でだけ触る。ファイルには書かない（ノートを開いている間だけ）。
/// - 読むのは裏の直列キューの1本だけ。同じページを2つの回が頼んでも1度だけ読み、両方に数える。
/// - 頼みは足し合わせる（新しい頼みが前の回を止めない）。新しく頼まれたページから先に読む（いま待っている人の分）。
/// - completion は、読み終えた時も止めた時も、どの回も必ず1度だけ呼ぶ。completion の後に progress は来ない。
final class PageTextIndex: @unchecked Sendable {
    /// Vision に渡す絵の長い辺（ピクセル）。今のアプリと同じ 3200。
    static let maxSide: Double = 3200

    /// index の1回の頼み。cancel(_:) で、その回だけ止める。
    struct Run: Hashable, Sendable {
        fileprivate let id: Int
    }

    /// 1ページの読み方（テスト用に差し替えられる。nil なら Vision・PDF の文字で読む）。
    typealias Reader = @Sendable (StudyPage, PDFPage?) -> PageTextLayout

    /// 1回分の、progress・completion をメインスレッドで1度ずつに保つ印。
    @MainActor
    fileprivate final class Delivery {
        var finished = false
        nonisolated init() {}
    }

    /// 読み終えるのを待っている1回分。中身は lock の中でだけ触る。
    fileprivate final class Job {
        let id: Int
        /// まだ読み終えていないページと、頼まれた時の印（頼まれた順）。
        var remaining: [(page: StudyPage, signature: String)]
        let total: Int
        var done = 0
        let delivery = Delivery()
        let progress: @MainActor @Sendable (Int, Int) -> Void
        let completion: @MainActor @Sendable () -> Void

        init(
            id: Int,
            remaining: [(page: StudyPage, signature: String)],
            progress: @escaping @MainActor @Sendable (Int, Int) -> Void,
            completion: @escaping @MainActor @Sendable () -> Void
        ) {
            self.id = id
            self.remaining = remaining
            self.total = remaining.count
            self.progress = progress
            self.completion = completion
        }
    }

    private let queue = DispatchQueue(label: "notes.text-index", qos: .utility)
    private let lock = NSLock()
    private var cache: [String: (signature: String, layout: PageTextLayout)] = [:]
    /// 頼まれている回（古い順）。どれもまだ読むページが残っている。
    private var jobs: [Job] = []
    private var lastJobID = 0
    /// 裏のキューで読み続けているか。
    private var workerRunning = false
    /// 頼まれるたびに増やす。PDF の対応表を読み直す合図（ページが足されているかもしれない）。
    private var requestGeneration = 0
    private let imageDirectory: URL
    private let pdfURL: URL
    private let pageMapURL: URL
    private let reader: Reader?

    init(imageDirectory: URL, pdfURL: URL, pageMapURL: URL, reader: Reader? = nil) {
        self.imageDirectory = imageDirectory
        self.pdfURL = pdfURL
        self.pageMapURL = pageMapURL
        self.reader = reader
    }

    /// 手書きを書き足したり消したり、背景を変えたりすると変わる値。
    nonisolated static func signature(_ original: StudyPage) -> String {
        // 隠した層・レイヤーは読まない（見せ方を変えたら読み直す）。
        let page = original.visibleForRendering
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

    /// 読みかけの回を全部止める（読み終えたページは覚えたまま）。止めた回の completion はすぐ呼ぶ。
    func cancel() {
        lock.lock()
        let stopped = jobs
        jobs.removeAll()
        lock.unlock()
        for job in stopped { Self.deliverCompletion(job) }
    }

    /// その回だけ止める（ほかの画面が頼んだ分は読み続ける）。止めた回の completion はすぐ呼ぶ。
    func cancel(_ run: Run) {
        lock.lock()
        let stopped = jobs.filter { $0.id == run.id }
        jobs.removeAll { $0.id == run.id }
        lock.unlock()
        for job in stopped { Self.deliverCompletion(job) }
    }

    /// まだ読んでいないページを順に読む。1ページ読むたびに progress（読んだ数, 全体）、終わったら（止めた時も）completion。どちらもメインスレッド。
    @discardableResult
    func index(
        _ pages: [StudyPage],
        progress: @escaping @MainActor @Sendable (Int, Int) -> Void,
        completion: @escaping @MainActor @Sendable () -> Void
    ) -> Run {
        // 同じ id が2度あっても1度だけ読む。
        var seen = Set<String>()
        let todo = pending(pages)
            .filter { seen.insert($0.id).inserted }
            .map { (page: $0, signature: Self.signature($0)) }
        lock.lock()
        lastJobID += 1
        let run = Run(id: lastJobID)
        guard !todo.isEmpty else {
            lock.unlock()
            Task { @MainActor in completion() }
            return run
        }
        jobs.append(Job(id: run.id, remaining: todo, progress: progress, completion: completion))
        requestGeneration += 1
        let start = !workerRunning
        workerRunning = true
        lock.unlock()
        if start {
            queue.async { [self] in drain() }
        }
        return run
    }

    // MARK: 頼みの順番（裏のキュー）

    /// 頼まれている回が無くなるまで、1ページずつ読む。裏のキューで1本だけ走る。
    private func drain() {
        // PDF の対応表と PDF は、このキューの中だけで使う（PDFDocument は他のスレッドへ渡さない）。
        var loadedGeneration = -1
        var map: [String: Int] = [:]
        var pdf: PDFDocument?
        while true {
            lock.lock()
            // 新しい頼みほど先に（いま待っている人のページから読む）。
            guard let job = jobs.last, let next = job.remaining.first else {
                workerRunning = false
                lock.unlock()
                return
            }
            let page = next.page, signature = next.signature
            let alreadyRead = cache[page.id]?.signature == signature
            let generation = requestGeneration
            lock.unlock()

            if !alreadyRead {
                if loadedGeneration != generation {
                    map = PDFPageMapFile.read(pageMapURL)
                    pdf = map.isEmpty ? nil : PDFDocument(url: pdfURL)
                    loadedGeneration = generation
                }
                let pdfPage = page.usesTemplate ? nil : map[page.id].flatMap { pdf?.page(at: $0) }
                let layout = autoreleasepool { reader?(page, pdfPage) ?? recognize(page, pdfPage: pdfPage) }
                finishPage(page.id, signature: signature, layout: layout)
            } else {
                finishPage(page.id, signature: signature, layout: nil)
            }
        }
    }

    /// 読んだページを覚え、そのページを待っていた回（同じ印のもの）に数える。layout が nil なら覚えてあった分。
    private func finishPage(_ pageID: String, signature: String, layout: PageTextLayout?) {
        var updates: [(job: Job, count: Int)] = []
        lock.lock()
        if let layout { cache[pageID] = (signature, layout) }
        for job in jobs {
            guard let i = job.remaining.firstIndex(where: { $0.page.id == pageID && $0.signature == signature }) else { continue }
            job.remaining.remove(at: i)
            job.done += 1
            updates.append((job: job, count: job.done))
        }
        jobs.removeAll { $0.remaining.isEmpty }
        lock.unlock()
        for update in updates {
            Self.deliverProgress(update.job, count: update.count)
            if update.count >= update.job.total { Self.deliverCompletion(update.job) }
        }
    }

    private static func deliverProgress(_ job: Job, count: Int) {
        let delivery = job.delivery, progress = job.progress, total = job.total
        Task { @MainActor in
            guard !delivery.finished else { return }
            progress(count, total)
        }
    }

    private static func deliverCompletion(_ job: Job) {
        let delivery = job.delivery, completion = job.completion
        Task { @MainActor in
            guard !delivery.finished else { return }
            delivery.finished = true
            completion()
        }
    }

    // MARK: 読み取り（裏のキュー）

    private func recognize(_ original: StudyPage, pdfPage sourcePDF: PDFPage?) -> PageTextLayout {
        // 隠した層・レイヤーは読まない。
        let page = original.visibleForRendering
        let pdfPage = page.showsBackground ? sourcePDF : nil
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

    /// Vision の読む言語（優先順）。設定の「文字の読み取りの言語」（今のアプリの「文書の言語」）に従い、
    /// 「端末に合わせる」なら端末の言語から（日本語を先に）。
    nonisolated static var recognitionLanguages: [String] {
        RecognitionLanguage.load().languages()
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
