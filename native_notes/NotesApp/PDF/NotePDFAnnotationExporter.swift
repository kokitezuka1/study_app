import CoreGraphics
import Foundation
import PDFKit
import UIKit

/// ノートの PDF の背景を、画像にせずそのまま（文字や線のベクターのまま）描くための元の PDF。
/// 書き出しの裏のキューで、1つの書き出しだけが使う（PDFDocument は同時に複数のスレッドで使わない）。
final class NotePDFVectorPages: @unchecked Sendable {
    private let document: PDFDocument
    /// ページの id → PDF のページ番号。
    private let pageMap: [String: Int]

    /// ノートの PDF と対応表から作る。PDF が無い・開けない・対応が無い時は nil。
    init?(url: URL, pageMap: [String: Int]) {
        guard !pageMap.isEmpty,
              FileManager.default.fileExists(atPath: url.path),
              let document = PDFDocument(url: url),
              !document.isLocked,
              document.pageCount > 0
        else { return nil }
        self.document = document
        self.pageMap = pageMap.filter { $0.value >= 0 && $0.value < document.pageCount }
        if self.pageMap.isEmpty { return nil }
    }

    /// このノートのページの背景にする PDF のページ。テンプレートに替えたページ・対応の無いページは nil。
    func pdfPage(for page: StudyPage) -> PDFPage? {
        guard !page.usesTemplate, let index = pageMap[page.id] else { return nil }
        return document.page(at: index)
    }
}

/// 書き込みを「PDF の注釈」として残す書き出し（書き出しの設定「書き込みを注釈として残す」）。
///
/// 2回に分けて作る:
/// 1. CGContext の PDF に、ページの中身を描く。PDF から作ったページは元の PDF のページをそのまま
///    （画像にせず、文字も選べるベクターのまま）描き、それ以外のページは今までどおり背景の画像を描く。
///    貼った画像・暗記マーカー・回したテキストボックスは、ページの中身として描く（注釈にはしない）。
/// 2. できた PDF を PDFKit で開き、線を ink 注釈、テキストボックスを freeText 注釈として足して書く。
///
/// 書き出したページは回転なし・cropBox = mediaBox（左下が原点）なので、注釈の座標は
/// `NotePDFCoordinates`（回転 0、ページの外に広げた分は origin でずらす）で決まる。
/// 注釈はページの中身より前に出るので、線が貼った画像の上に来ることがある（今までの書き出しは画像が上）。
enum NotePDFAnnotationExporter {
    private static let queue = DispatchQueue(label: "notes.pdf.annotation-export", qos: .utility)

    /// 裏のキューで書き出す。完了（成功・失敗・キャンセル）は main で `completion` に返す。
    /// - Parameters:
    ///   - layers: ページの中身として描く層（images・studyMarks。texts は使わず、テキストは注釈にする）。
    ///   - background: 背景の画像（PDF のページが無いページで使う）。
    ///   - vectorPages: そのまま描く元の PDF（背景を含めない時は nil）。
    ///   - writesAnnotations: 線とテキストを注釈として足すか（書き込みを含めない時は false）。
    @discardableResult
    static func start(
        document: StudyDocument,
        to url: URL,
        layers: NotePDFLayers = NotePDFLayers(),
        background: NoteBackground? = nil,
        vectorPages: NotePDFVectorPages? = nil,
        writesAnnotations: Bool = true,
        completion: @escaping @Sendable (Result<URL, Error>) -> Void
    ) -> NotePDFExportJob {
        let progress = Progress(totalUnitCount: Int64(document.pages.count + 1))
        let job = NotePDFExportJob(progress: progress)
        queue.async {
            let result: Result<URL, Error>
            do {
                try write(document, to: url, layers: layers, background: background, vectorPages: vectorPages,
                          writesAnnotations: writesAnnotations, progress: progress)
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

    /// 書き出しの本体（裏のキューで動く）。
    static func write(
        _ document: StudyDocument,
        to url: URL,
        layers: NotePDFLayers,
        background: NoteBackground?,
        vectorPages: NotePDFVectorPages?,
        writesAnnotations: Bool,
        progress: Progress
    ) throws {
        typealias ExportError = NotePDFExporter.ExportError
        guard !document.pages.isEmpty else { throw ExportError.noPages }
        let data = NSMutableData()
        var defaultBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &defaultBox, nil) else {
            throw ExportError.cannotCreate
        }
        let scale = CGFloat(NotePageGeometry.pointsPerPixel)

        // 1. ページの中身。
        for original in document.pages {
            if progress.isCancelled {
                context.closePDF()
                throw ExportError.cancelled
            }
            autoreleasepool {
                let page = original.visibleForRendering
                let area = PageExportArea.rect(for: page)
                let width = area.width * scale
                let height = area.height * scale
                var box = CGRect(x: 0, y: 0, width: width, height: height)
                context.beginPage(mediaBox: &box)
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(box)

                if original.showsBackground {
                    let paper = PageExportArea.paperRect(in: area, page: page)
                    // まだ上下を戻していない座標（y が上向き）での、ページ（背景）の枠。
                    let paperBox = CGRect(
                        x: paper.minX * scale, y: height - paper.maxY * scale,
                        width: paper.width * scale, height: paper.height * scale
                    )
                    if let pdfPage = vectorPages?.pdfPage(for: page) {
                        drawVectorPage(pdfPage, in: paperBox, context: context)
                    } else if let image = background?(page) {
                        context.draw(image, in: paperBox)
                    }
                }

                // ここから先は、ページの画像ピクセル座標（左上が原点）で描く。
                context.saveGState()
                context.translateBy(x: 0, y: height)
                context.scaleBy(x: scale, y: -scale)
                context.translateBy(x: -area.minX, y: -area.minY)
                layers.images?(page, context)
                if writesAnnotations {
                    // freeText にできない（回した）テキストボックスだけ、絵として描く。
                    var rotated = page
                    rotated.textNotes = page.textNotes.filter { $0.rotation != 0 }
                    if !rotated.textNotes.isEmpty { TextNoteDrawing.layer(rotated, context) }
                }
                layers.studyMarks?(page, context)
                context.restoreGState()
                context.endPage()
            }
            progress.completedUnitCount += 1
        }
        context.closePDF()

        // 2. 線とテキストを注釈にして足す。
        guard let output = PDFDocument(data: data as Data), output.pageCount == document.pages.count else {
            throw ExportError.cannotCreate
        }
        if writesAnnotations {
            for (index, original) in document.pages.enumerated() {
                if progress.isCancelled { throw ExportError.cancelled }
                guard let pdfPage = output.page(at: index) else { continue }
                autoreleasepool {
                    let page = original.visibleForRendering
                    addAnnotations(for: page, to: pdfPage)
                }
            }
        }
        if progress.isCancelled { throw ExportError.cancelled }
        guard output.write(to: url) else { throw ExportError.cannotCreate }
        progress.completedUnitCount += 1
    }

    /// 書き出したページ（`pdfPage`）に、ノートのページの線とテキストを注釈として足す。
    static func addAnnotations(for page: StudyPage, to pdfPage: PDFPage) {
        let area = PageExportArea.rect(for: page)
        let toPage = NotePDFCoordinates.of(pdfPage, origin: area.origin).noteToPage
        for stroke in page.strokes {
            if let annotation = NotePDFAnnotations.inkAnnotation(for: stroke, noteToPage: toPage) {
                pdfPage.addAnnotation(annotation)
            }
        }
        for note in page.textNotes {
            if let annotation = NotePDFAnnotations.freeTextAnnotation(for: note, noteToPage: toPage) {
                pdfPage.addAnnotation(annotation)
            }
        }
    }

    /// PDF のページを、`rect`（y が上向きの座標）にそのまま描く。回転と cropBox は PDFKit が合わせる。
    /// 元の PDF に残っている注釈（読み込みで背景のままにした書き込みなど）も、ページの中身として描く。
    static func drawVectorPage(_ pdfPage: PDFPage, in rect: CGRect, context: CGContext) {
        let size = NotePDFCoordinates.of(pdfPage).displaySize
        guard size.width > 0, size.height > 0, rect.width > 0, rect.height > 0 else { return }
        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        // ノートのページは PDF の見た目と同じ大きさなので、ふつうは 1 倍。
        context.scaleBy(x: rect.width / size.width, y: rect.height / size.height)
        pdfPage.draw(with: .cropBox, to: context)
        context.restoreGState()
    }
}
