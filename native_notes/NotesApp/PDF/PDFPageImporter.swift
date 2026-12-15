import CoreGraphics
import PDFKit
import UIKit

/// PDF の1ページの大きさ（PDF の点。1点 = 1/72 インチ。回転を反映した後）。
struct PDFPageSize: Equatable, Sendable {
    var width: Double
    var height: Double
}

/// ノートの座標（画像ピクセル）の基準。Dart 版の白紙A4（1240×1754）と同じ 150dpi。
enum NotePageGeometry {
    static let pixelsPerInch: Double = 150
    /// PDF の1点あたりのノートのピクセル数。
    static let pixelsPerPoint: Double = pixelsPerInch / 72
    /// ノートのピクセルあたりの PDF の点（書き出しで使う）。
    static let pointsPerPixel: Double = 72 / pixelsPerInch

    /// PDF のページの大きさを、ノートの座標の大きさにする（150dpi）。
    static func pixelSize(of size: PDFPageSize) -> PDFPageSize {
        PDFPageSize(width: size.width * pixelsPerPoint, height: size.height * pixelsPerPoint)
    }
}

enum PDFPageImportError: Error, Equatable {
    case cannotOpen
    case noPages
    case pageOutOfRange(Int)
}

/// PDF を開いて、ページの大きさを調べ、指定の倍率でページを画像にする。
///
/// PDFDocument は同じインスタンスを複数のスレッドで同時に使わないこと
/// （書き出しの裏のキューでは、1つのインスタンスを1つの処理だけが使う）。
final class PDFPageImporter: @unchecked Sendable {
    private let document: PDFDocument

    convenience init(url: URL) throws {
        guard let document = PDFDocument(url: url) else { throw PDFPageImportError.cannotOpen }
        try self.init(document: document)
    }

    convenience init(data: Data) throws {
        guard let document = PDFDocument(data: data) else { throw PDFPageImportError.cannotOpen }
        try self.init(document: document)
    }

    private init(document: PDFDocument) throws {
        guard document.pageCount > 0 else { throw PDFPageImportError.noPages }
        self.document = document
    }

    var pageCount: Int {
        document.pageCount
    }

    /// 全ページの大きさ（PDF の点、回転を反映）。
    func pageSizes() -> [PDFPageSize] {
        (0..<pageCount).compactMap { index in
            document.page(at: index).map(Self.displaySize(of:))
        }
    }

    func pageSize(at index: Int) throws -> PDFPageSize {
        guard let page = document.page(at: index) else { throw PDFPageImportError.pageOutOfRange(index) }
        return Self.displaySize(of: page)
    }

    /// ページを画像にする。`pixelsPerPoint` は PDF の1点あたりのピクセル数（例: 2 なら2倍）。
    /// 白地の上に描いた画像（不透明）を返す。拡大しても、このピクセル数までくっきり出る。
    /// 前は PDFKit の縮小画像（thumbnail）を作ってから、もう1枚の画像に写していた（同じ大きさの画像が2枚要った）。
    /// 今は1枚のビットマップに、ページを直接描く。
    func renderImage(pageAt index: Int, pixelsPerPoint: Double) throws -> CGImage {
        guard let page = document.page(at: index) else { throw PDFPageImportError.pageOutOfRange(index) }
        let size = Self.displaySize(of: page)
        let width = Int(max(1, (size.width * pixelsPerPoint).rounded()))
        let height = Int(max(1, (size.height * pixelsPerPoint).rounded()))
        let region = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        guard let image = Self.draw(page, pageSize: size, region: region, pixelWidth: width, pixelHeight: height) else {
            throw PDFPageImportError.cannotOpen
        }
        return image
    }

    /// ページの `region`（PDF の点・回した後の見た目・左上が原点で y が下向き）を、
    /// `pixelWidth`×`pixelHeight` の白地の画像に描く（ページ全体の画像にも、拡大した時のタイルにも使う）。
    ///
    /// `pageSize` はノートのページから戻した大きさ。PDF の実際の大きさと少し違っても、ページの見た目をその枠に合わせて描く
    /// （下の画像の引き伸ばしと同じ合わせ方なので、タイルと下の画像がずれない）。
    /// 回転と cropBox は PDFKit が合わせる（`PDFPage.draw(with:to:)`。書き出しの `drawVectorPage` と同じ）。
    /// 元の PDF に残っている注釈も、ページの中身として描く（前の thumbnail と同じ）。
    /// 1つの PDFDocument を同時に複数のスレッドで使わないこと（呼ぶ側が、キューごとに別の PDFDocument を使う）。
    static func draw(_ page: PDFPage, pageSize: PDFPageSize, region: CGRect, pixelWidth: Int, pixelHeight: Int) -> CGImage? {
        guard pixelWidth > 0, pixelHeight > 0, region.width > 0, region.height > 0,
              pageSize.width > 0, pageSize.height > 0
        else { return nil }
        let actual = displaySize(of: page)
        guard actual.width > 0, actual.height > 0 else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.interpolationQuality = .high
        // ビットマップは左下が原点・y が上向き（PDF と同じ向き）。ページ全体の見た目を、region が画像に収まる枠に描く。
        let rect = PDFTileGeometry.pageDrawRect(region: region, pageSize: pageSize,
                                                pixelWidth: pixelWidth, pixelHeight: pixelHeight)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / CGFloat(actual.width), y: rect.height / CGFloat(actual.height))
        page.draw(with: .cropBox, to: context)
        return context.makeImage()
    }

    /// 回転（90・270度）を反映したページの大きさ。
    static func displaySize(of page: PDFPage) -> PDFPageSize {
        let box = page.bounds(for: .cropBox)
        let quarter = ((page.rotation % 360) + 360) % 360
        let turned = quarter == 90 || quarter == 270
        return turned
            ? PDFPageSize(width: Double(box.height), height: Double(box.width))
            : PDFPageSize(width: Double(box.width), height: Double(box.height))
    }
}

/// ノートの1ページが、どの素材から来たか。
enum NotePageSource: Equatable, Sendable {
    /// PDF の `pageIndex` ページ目を背景にする。
    case pdf(pageIndex: Int)
    /// 白紙。
    case blank
}

/// 作ったノートのページと、その背景にする PDF のページ（白紙なら nil）。
/// 背景の画像は `page.imageKey` の名前で保存する（Flutter 版と同じく、ページは画像のキーだけを持つ）。
struct PDFNotePage: Equatable, Sendable {
    var page: StudyPage
    var pdfPageIndex: Int?
}

enum PDFNotePageMapping {
    /// 並べた素材の順に、ノートのページを作る。PDF のページは、ノートの座標（150dpi）の大きさにする。
    static func makeNotePages(from sources: [NotePageSource], pdfPageSizes: [PDFPageSize]) throws -> [PDFNotePage] {
        try sources.map { source in
            switch source {
            case .blank:
                return PDFNotePage(page: .blank(), pdfPageIndex: nil)
            case .pdf(let index):
                guard pdfPageSizes.indices.contains(index) else {
                    throw PDFPageImportError.pageOutOfRange(index)
                }
                let pixels = NotePageGeometry.pixelSize(of: pdfPageSizes[index])
                let id = NoteID.make()
                let page = StudyPage(
                    id: id,
                    imageKey: backgroundKey(pageID: id),
                    imageWidth: pixels.width,
                    imageHeight: pixels.height
                )
                return PDFNotePage(page: page, pdfPageIndex: index)
            }
        }
    }

    /// 背景画像の保存名（ページの id から決まる）。
    static func backgroundKey(pageID: String) -> String {
        "pdf-\(pageID)"
    }
}
