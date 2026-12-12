import CoreGraphics
import Foundation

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
        completion: @escaping @Sendable (Result<URL, Error>) -> Void
    ) -> NotePDFExportJob {
        let progress = Progress(totalUnitCount: Int64(document.pages.count))
        let job = NotePDFExportJob(progress: progress)
        queue.async {
            let result: Result<URL, Error>
            do {
                try write(document, to: url, layers: layers, background: background, progress: progress)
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
        progress: Progress
    ) throws {
        guard !document.pages.isEmpty else { throw ExportError.noPages }
        var defaultBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: &defaultBox, nil) else {
            throw ExportError.cannotCreate
        }
        let scale = CGFloat(NotePageGeometry.pointsPerPixel)

        for page in document.pages {
            if progress.isCancelled { throw ExportError.cancelled }
            autoreleasepool {
                let width = CGFloat(page.imageWidth) * scale
                let height = CGFloat(page.imageHeight) * scale
                var box = CGRect(x: 0, y: 0, width: width, height: height)
                context.beginPage(mediaBox: &box)

                // 背景（白地の上に画像）。まだ上下を戻していない座標で描く。
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(box)
                if let image = background?(page) {
                    context.draw(image, in: box)
                }

                // ここから先は、ページの画像ピクセル座標（左上が原点）で描く。
                context.saveGState()
                context.translateBy(x: 0, y: height)
                context.scaleBy(x: scale, y: -scale)
                drawStrokes(page.strokes, in: context)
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

    /// 線を描く（ページの画像ピクセル座標の中）。太さは画像ピクセル単位（Stroke.width と同じ）。
    static func drawStrokes(_ strokes: [Stroke], in context: CGContext) {
        for stroke in strokes {
            guard let first = stroke.points.first else { continue }
            let color = ARGB.components(stroke.color)
            context.saveGState()
            context.setStrokeColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
            context.setLineWidth(CGFloat(stroke.width))
            context.setLineCap(.round)
            context.setLineJoin(.round)
            if stroke.isMarker {
                context.setBlendMode(.multiply)
            }
            context.beginPath()
            context.move(to: first)
            for point in stroke.points.dropFirst() {
                context.addLine(to: point)
            }
            // 点が1つだけの線も、丸い点として残す。
            if stroke.points.count == 1 {
                context.addLine(to: first)
            }
            context.strokePath()
            context.restoreGState()
        }
    }
}
