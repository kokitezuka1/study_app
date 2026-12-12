import CoreGraphics
import Foundation
import UIKit

/// 履歴バージョンのページの絵（一覧の小さな絵と、中身を見る画面の大きな絵）。
/// 描き方は一覧のサムネイルと同じ（`NoteThumbnailRenderer.draw`）。裏の直列キューで描き、メインスレッドで返す。
final class NoteVersionRenderer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "notes.history.render", qos: .userInitiated)
    private let images = NSCache<NSString, RenderedThumbnail>()
    /// 読んだバージョンのノート（キューの中でだけ触る）。
    private let documents = NSCache<NSString, VersionDocumentBox>()
    private let history: NoteHistoryStore
    private let imageDirectory: URL
    private let pdfURL: URL
    private let pageMapURL: URL

    init(history: NoteHistoryStore, imageDirectory: URL, pdfURL: URL, pageMapURL: URL) {
        self.history = history
        self.imageDirectory = imageDirectory
        self.pdfURL = pdfURL
        self.pageMapURL = pageMapURL
        images.countLimit = 120
        // 大きな絵（中身を見る画面）はメモリを食うので、合計の大きさでも抑える。
        images.totalCostLimit = 160 * 1024 * 1024
        documents.countLimit = 4
    }

    func cachedImage(for version: NoteVersion, pageIndex: Int, pixelWidth: Double) -> UIImage? {
        images.object(forKey: Self.key(version, pageIndex, pixelWidth) as NSString)?.image
    }

    /// バージョンのノート全体を読む（中身を見る画面で使う）。
    func loadDocument(_ version: NoteVersion, completion: @escaping @MainActor @Sendable (StudyDocument?) -> Void) {
        queue.async { [self] in
            let document = self.document(for: version)
            Task { @MainActor in completion(document) }
        }
    }

    /// `pageIndex` ページ目を幅 `pixelWidth` で描く。ページが無い・描けなければ nil。
    func render(_ version: NoteVersion, pageIndex: Int, pixelWidth: Double, completion: @escaping @MainActor @Sendable (UIImage?) -> Void) {
        if let image = cachedImage(for: version, pageIndex: pageIndex, pixelWidth: pixelWidth) {
            Task { @MainActor in completion(image) }
            return
        }
        let key = Self.key(version, pageIndex, pixelWidth)
        queue.async { [self] in
            guard let document = self.document(for: version), document.pages.indices.contains(pageIndex) else {
                Task { @MainActor in completion(nil) }
                return
            }
            let page = document.pages[pageIndex]
            let background = pdfBackground(page: page, pixelWidth: pixelWidth)
                ?? PageBackgroundImage.load(page, directory: imageDirectory, maxPixel: Int(pixelWidth * 1.5))
            guard let image = NoteThumbnailRenderer.draw(page: page, background: background, imageDirectory: imageDirectory, pixelWidth: pixelWidth) else {
                Task { @MainActor in completion(nil) }
                return
            }
            let rendered = RenderedThumbnail(image: image)
            let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
            images.setObject(rendered, forKey: key as NSString, cost: cost)
            Task { @MainActor in completion(rendered.image) }
        }
    }

    // MARK: キューの中

    private func document(for version: NoteVersion) -> StudyDocument? {
        let key = "\(version.noteID)/\(version.id)" as NSString
        if let box = documents.object(forKey: key) { return box.document }
        guard let document = try? history.load(version) else { return nil }
        documents.setObject(VersionDocumentBox(document), forKey: key)
        return document
    }

    /// PDF から作ったページなら、その PDF のページを描く（一覧のサムネイルと同じ）。
    private func pdfBackground(page: StudyPage, pixelWidth: Double) -> CGImage? {
        guard !page.usesTemplate,
              let data = try? Data(contentsOf: pageMapURL),
              let map = try? JSONDecoder().decode([String: Int].self, from: data),
              let index = map[page.id],
              let importer = try? PDFPageImporter(url: pdfURL),
              let size = try? importer.pageSize(at: index),
              size.width > 0
        else { return nil }
        return try? importer.renderImage(pageAt: index, pixelsPerPoint: pixelWidth / size.width)
    }

    private static func key(_ version: NoteVersion, _ pageIndex: Int, _ pixelWidth: Double) -> String {
        "\(version.noteID)/\(version.id)#\(pageIndex)@\(Int(pixelWidth))"
    }
}

final class VersionDocumentBox: @unchecked Sendable {
    let document: StudyDocument

    init(_ document: StudyDocument) {
        self.document = document
    }
}
