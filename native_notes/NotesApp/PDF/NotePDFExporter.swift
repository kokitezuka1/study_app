import CoreGraphics
import Foundation
import PencilKit

/// 線以外の絵を重ねる口。座標は「ページの画像ピクセル座標」（左上が原点、y は下向き）。
/// 渡される context はその座標で描ける状態になっている。
/// 画像を `context.draw` で描くと上下が逆になるので、呼ぶ側で向きを戻すこと。
/// 裏のキューで呼ばれるので、UI に触らない描き方にすること。
typealias NotePageDrawing = @Sendable (_ page: StudyPage, _ context: CGContext) -> Void

/// 背景（PDF などの画像）。ページごとに呼ばれ、nil なら白地。裏のキューで呼ばれる。
typealias NoteBackground = @Sendable (_ page: StudyPage) -> CGImage?

/// 線の上に重ねる層。描く順は Flutter 版と同じ（背景 → 手書き → 画像 → テキスト → 暗記マーカー）。
struct NotePDFLayers: Sendable {
    /// 画像（ImageNote）。
    var images: NotePageDrawing?
    /// テキスト（TextNote）。
    var texts: NotePageDrawing?
    /// 暗記マーカー（Sticker）。「隠した状態」「見せた状態」のどちらを描くかは、この関数の中で決める。
    var studyMarks: NotePageDrawing?
}

/// 裏で動いている書き出し。進みは `progress`（完成したページ数／全ページ数）、止めるのは `cancel()`。
final class NotePDFExportJob: @unchecked Sendable {
    let progress: Progress

    init(progress: Progress) {
        self.progress = progress
    }

    func cancel() {
        progress.cancel()
    }

    var isCancelled: Bool {
        progress.isCancelled
    }
}

/// ノート（ページの大きさ・PDF の背景・線）を PDF に書き出す。
/// 線は PencilKit ではなく、点をつないだベクターで描く（拡大しても、線は紙の上で切れない）。
/// 1ページの大きさは、ノートのページの画像ピクセル数を 72/150 倍した PDF の点（A4 縦 = 595×842 点）。
enum NotePDFExporter {
    enum ExportError: Error, Equatable {
        case noPages
        case cannotCreate
        case cancelled
    }

    private static let queue = DispatchQueue(label: "notes.pdf.export", qos: .utility)

    /// 裏のキューで書き出す。完了（成功・失敗・キャンセル）は main で `completion` に返す。
    /// 失敗・キャンセル時は作りかけの PDF を消す。
    @discardableResult
    static func start(
        document: StudyDocument,
        to url: URL,
        layers: NotePDFLayers = NotePDFLayers(),
        background: NoteBackground? = nil,
        vectorPages: NotePDFVectorPages? = nil,
        completion: @escaping @Sendable (Result<URL, Error>) -> Void
    ) -> NotePDFExportJob {
        let progress = Progress(totalUnitCount: Int64(document.pages.count))
        let job = NotePDFExportJob(progress: progress)
        queue.async {
            let result: Result<URL, Error>
            do {
                try write(document, to: url, layers: layers, background: background, vectorPages: vectorPages,
                          progress: progress)
                result = .success(url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                result = .failure(error)
            }
            DispatchQueue.main.async {
                completion(result)
            }
        }
        return job
    }

    /// 書き出しの本体（裏のキューで動く）。ページごとに止まったかを確かめる。
    static func write(
        _ document: StudyDocument,
        to url: URL,
        layers: NotePDFLayers,
        background: NoteBackground?,
        vectorPages: NotePDFVectorPages? = nil,
        progress: Progress
    ) throws {
        guard !document.pages.isEmpty else { throw ExportError.noPages }
        var defaultBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: &defaultBox, nil) else {
            throw ExportError.cannotCreate
        }
        let scale = CGFloat(NotePageGeometry.pointsPerPixel)

        for original in document.pages {
            if progress.isCancelled { throw ExportError.cancelled }
            autoreleasepool {
                // 隠した層・レイヤーは書き出さない（Model/PageLayers.swift）。
                let page = original.visibleForRendering
                // ページの外に広げたページは、使った所まで広げて書き出す（Model/PageBoard.swift）。
                let area = PageExportArea.rect(for: page)
                let width = area.width * scale
                let height = area.height * scale
                var box = CGRect(x: 0, y: 0, width: width, height: height)
                context.beginPage(mediaBox: &box)

                // 背景（白地の上に画像）。まだ上下を戻していない座標で描く（y が上向き）。
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(box)
                if original.showsBackground {
                    let paper = PageExportArea.paperRect(in: area, page: page)
                    let paperBox = CGRect(
                        x: paper.minX * scale, y: height - paper.maxY * scale,
                        width: paper.width * scale, height: paper.height * scale
                    )
                    // PDF から作ったページは、元の PDF のページをそのまま（ベクターで）描く。
                    // 前は毎ページ2倍の画像に描いてから貼っていたので、遅く、できた PDF も大きかった（12/20）。
                    if let pdfPage = vectorPages?.pdfPage(for: page) {
                        NotePDFAnnotationExporter.drawVectorPage(pdfPage, in: paperBox, context: context)
                    } else if let image = background?(page) {
                        context.draw(image, in: paperBox)
                    }
                }

                // ここから先は、ページの画像ピクセル座標（左上が原点）で描く。
                context.saveGState()
                context.translateBy(x: 0, y: height)
                context.scaleBy(x: scale, y: -scale)
                context.translateBy(x: -area.minX, y: -area.minY)
                drawInk(page.strokes, in: area, context: context)
                layers.images?(page, context)
                layers.texts?(page, context)
                layers.studyMarks?(page, context)
                context.restoreGState()

                context.endPage()
            }
            progress.completedUnitCount += 1
        }
        context.closePDF()
    }

    /// 線の画像の倍率（ページの画像ピクセル1つに対して、書き出す画素の数）。画面の見た目を保つため2倍以上。
    static let inkScale: CGFloat = 2

    /// 線を描く（ページの画像ピクセル座標の中）。画面と同じ見た目にするため、PencilKit の PKDrawing を
    /// 画像にして重ねる。描き方は InkBridge（画面と同じ PKStroke）と同じ。
    static func drawInk(_ strokes: [Stroke], width: Double, height: Double, in context: CGContext) {
        drawInk(strokes, in: CGRect(x: 0, y: 0, width: width, height: height), context: context)
    }

    /// 線を、画像座標の範囲 `rect` の中に描く（ページの外に広げた所も描ける）。
    static func drawInk(_ strokes: [Stroke], in rect: CGRect, context: CGContext) {
        guard !strokes.isEmpty, rect.width > 0, rect.height > 0 else { return }
        let drawing = InkBridge.drawing(from: strokes)
        // 線のある所だけを画像にする（ページ全体を2倍の画像にしていたのが、書き出しの遅さの1つだった）。
        let used = drawing.bounds.insetBy(dx: -4, dy: -4).intersection(rect)
        guard !used.isNull, used.width > 0, used.height > 0 else { return }
        let target = used.integral.intersection(rect)
        // 大きく広げたボードでも、線の画像が 8192 画素に収まるよう倍率を下げる。
        let scale = min(inkScale, 8192 / max(target.width, target.height, 1))
        let image = drawing.image(from: target, scale: scale)
        guard let cgImage = image.cgImage else { return }
        drawUpright(cgImage, in: target, in: context)
    }

    /// 画像を、ページの画像座標（左上が原点・y が下向き）の rect に、向きを正しくして描く。
    static func drawUpright(_ image: CGImage, in rect: CGRect, in context: CGContext) {
        context.saveGState()
        // y が下向きの座標で CGImage をそのまま描くと上下が逆になるので、rect の中で向きを戻す。
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        context.restoreGState()
    }

    /// 貼った画像（ImageNote）を描く層。画像のファイルは `directory`（Documents/notes/images）から読む。
    static func imageLayer(directory: URL) -> NotePageDrawing {
        { page, context in
            for note in page.imageNotes {
                guard let image = ImageStore.loadThumbnail(at: directory.appendingPathComponent(note.imageKey)) else {
                    continue
                }
                context.saveGState()
                // rect の中心で回転させ（時計回り・度）、枠の中に描く。
                context.translateBy(x: note.rect.midX, y: note.rect.midY)
                context.rotate(by: CGFloat(note.rotation) * .pi / 180)
                let local = CGRect(x: -note.rect.width / 2, y: -note.rect.height / 2,
                                   width: note.rect.width, height: note.rect.height)
                drawUpright(image, in: local, in: context)
                context.restoreGState()
            }
        }
    }

    /// ページの背景画像（今のアプリのプリントの写真・テンプレート。ページの `img`）。
    static func imageBackground(directory: URL) -> NoteBackground {
        { page in PageBackgroundImage.load(page, directory: directory) }
    }

    /// 先の背景が無いページだけ、次の背景を使う（PDF → ページの画像の順）。
    static func firstBackground(_ backgrounds: [NoteBackground]) -> NoteBackground {
        { page in
            for background in backgrounds {
                if let image = background(page) { return image }
            }
            return nil
        }
    }

    /// PDF の背景。`pageMap` は「ページの id → PDF のページ番号」。該当しないページは白地のまま。
    /// 書き出しの裏のキューでだけ呼ばれる（PDFPageImporter は1つの書き出しだけが使う）。
    static func pdfBackground(importer: PDFPageImporter, pageMap: [String: Int]) -> NoteBackground {
        { page in
            // テンプレートに替えたページは、ページの画像（テンプレート）のほうを使う。
            guard !page.usesTemplate, let index = pageMap[page.id] else { return nil }
            return try? importer.renderImage(pageAt: index, pixelsPerPoint: Double(inkScale))
        }
    }
}
