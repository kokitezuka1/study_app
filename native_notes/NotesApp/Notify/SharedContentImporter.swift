import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// 取り込めなかった項目と理由。
struct SharedImportFailure: Equatable, Sendable {
    var item: SharedInboxItem
    var message: String
}

struct SharedImportResult: Sendable {
    var document: StudyDocument?
    var createdNewDocument = false
    var completedItemIds: [String] = []
    var failures: [SharedImportFailure] = []
    var addedPageCount = 0
}

/// 共有された項目を、ふつうのノートと同じ形のページにして保存する（今のアプリの SharedContentImportService）。
///
/// - 画像: 1枚1ページ（ページの背景 `img` にする。長辺 2048 まで縮める）。
/// - PDF: 1ページずつ画像にする（150dpi）。
/// - URL・テキスト: 1600×2100 の紙に題と本文を描いたページ（27行ずつ。`\f` でページを分ける）。
///   検索用に、最初のページの `txt` に原文を1回だけ入れる。
/// 1項目ずつ作り、失敗した項目は作りかけの画像を消して、成功した項目の id だけを返す。
/// 送り先のノートが消えていれば、ほかのノートに足さず、新しいノートにする。
enum SharedContentImporter {
    private enum Outcome: Sendable {
        case pages([StudyPage], keys: [String])
        case failed(String)
    }

    @MainActor
    static func importBatch(_ items: [SharedInboxItem], into store: DocumentStore, now: Date = Date()) async -> SharedImportResult {
        guard !items.isEmpty else { return SharedImportResult() }
        var target: StudyDocument?
        if let requested = items.first(where: { $0.destinationDocumentId != nil })?.destinationDocumentId, store.exists(id: requested) {
            store.flushAndWait()
            target = try? store.load(id: requested)
        }
        let createdNew = target == nil
        let imageDirectory = store.images.directory

        // 1項目ずつ裏で作り、進み具合を画面の上の細い帯に出す（PDF は1ページずつ画像にするので時間がかかる）。
        let total = items.count
        let activity = ActivityCenter.shared.begin(ImportActivityText.sharedLabel(done: 0, total: total),
                                                   progress: total > 1 ? 0 : nil)
        defer { activity.finish() }
        var outcomes: [Outcome] = []
        for (index, item) in items.enumerated() {
            let outcome = await Task.detached(priority: .userInitiated) {
                makePages(for: item, imageDirectory: imageDirectory)
            }.value
            outcomes.append(outcome)
            if total > 1 {
                activity.update(ImportActivityText.sharedLabel(done: index + 1, total: total),
                                progress: ImportActivityText.fraction(done: index + 1, total: total))
            }
        }

        var result = SharedImportResult()
        var pages: [StudyPage] = []
        var keys: [String] = []
        for (item, outcome) in zip(items, outcomes) {
            switch outcome {
            case .pages(let made, let madeKeys):
                pages += made
                keys += madeKeys
                result.completedItemIds.append(item.id)
            case .failed(let message):
                result.failures.append(SharedImportFailure(item: item, message: message))
            }
        }
        guard !pages.isEmpty else {
            result.completedItemIds = []
            return result
        }

        var document = target ?? StudyDocument(
            id: NoteID.make(),
            title: documentTitle(items, now: now),
            createdAt: now,
            updatedAt: now,
            pages: []
        )
        document.pages += pages
        document.updatedAt = now
        do {
            try store.saveImported(document, rawJSON: nil)
        } catch {
            store.images.delete(keys: keys)
            return SharedImportResult(
                failures: items.map { SharedImportFailure(item: $0, message: "ノートを保存できませんでした") }
            )
        }
        result.document = document
        result.createdNewDocument = createdNew
        result.addedPageCount = pages.count
        return result
    }

    // MARK: 裏で行う部分

    nonisolated private static func makePages(for item: SharedInboxItem, imageDirectory: URL) -> Outcome {
        var keys: [String] = []
        do {
            let pages = try pagePayloads(item, imageDirectory: imageDirectory, keys: &keys)
            guard !pages.isEmpty else { throw ImportFailure("取り込めるページがありません") }
            return .pages(pages, keys: keys)
        } catch {
            for key in keys { try? FileManager.default.removeItem(at: imageDirectory.appendingPathComponent(key)) }
            if let failure = error as? ImportFailure, failure.unsupported {
                return .failed(failure.message)
            }
            return .failed("\(item.name ?? "共有項目")を取り込めませんでした")
        }
    }

    private struct ImportFailure: Error {
        var message: String
        var unsupported = false
        init(_ message: String, unsupported: Bool = false) {
            self.message = message
            self.unsupported = unsupported
        }
    }

    nonisolated private static func pagePayloads(_ item: SharedInboxItem, imageDirectory: URL, keys: inout [String]) throws -> [StudyPage] {
        switch SharedIncomingFiles.resolvedType(item) {
        case .image:
            let bytes = try readBytes(item)
            guard let image = ImageStore.importImage(bytes, into: imageDirectory) else {
                throw ImportFailure("画像を読めません")
            }
            keys.append(image.key)
            return [StudyPage(id: NoteID.make(), imageKey: image.key, imageWidth: image.pixelWidth, imageHeight: image.pixelHeight)]
        case .pdf:
            let bytes = try readBytes(item)
            let importer = try PDFPageImporter(data: bytes)
            var pages: [StudyPage] = []
            for index in 0..<importer.pageCount {
                let image = try importer.renderImage(pageAt: index, pixelsPerPoint: NotePageGeometry.pixelsPerPoint)
                guard let data = encode(image, as: .jpeg) else { throw ImportFailure("PDFのページを画像にできません") }
                let key = NoteID.make() + ".jpg"
                try data.write(to: imageDirectory.appendingPathComponent(key), options: .atomic)
                keys.append(key)
                pages.append(StudyPage(id: NoteID.make(), imageKey: key, imageWidth: Double(image.width), imageHeight: Double(image.height)))
            }
            return pages
        case .url:
            let value = try textValue(item)
            let title = item.name ?? urlTitle(value) ?? "共有されたリンク"
            return try textPages(value, title: title, imageDirectory: imageDirectory, keys: &keys)
        case .text:
            let value = try textValue(item)
            return try textPages(value, title: item.name ?? "共有されたテキスト", imageDirectory: imageDirectory, keys: &keys)
        case .file:
            throw ImportFailure("「\(item.name ?? "このファイル")」の形式にはまだ対応していません", unsupported: true)
        }
    }

    nonisolated private static func textPages(_ value: String, title: String, imageDirectory: URL, keys: inout [String]) throws -> [StudyPage] {
        let chunks = SharedTextPages.chunks(value)
        guard !chunks.isEmpty else { throw ImportFailure("テキストが空です") }
        var pages: [StudyPage] = []
        for (index, chunk) in chunks.enumerated() {
            guard let png = SharedTextPages.render(chunk, title: title, pageNumber: index + 1, pageCount: chunks.count) else {
                throw ImportFailure("テキストページを生成できませんでした")
            }
            let key = NoteID.make() + ".png"
            try png.write(to: imageDirectory.appendingPathComponent(key), options: .atomic)
            keys.append(key)
            var page = StudyPage(id: NoteID.make(), imageKey: key, imageWidth: SharedTextPages.width, imageHeight: SharedTextPages.height)
            // 検索用の原文は1回だけ（長い共有で JSON がページ数倍に膨らまないように）。
            if index == 0 { page.extra["txt"] = .string(value) }
            pages.append(page)
        }
        return pages
    }

    nonisolated private static func readBytes(_ item: SharedInboxItem) throws -> Data {
        guard let raw = item.path, !raw.isEmpty else { throw ImportFailure("共有ファイルの保存先がありません") }
        let url = raw.hasPrefix("file:") ? (URL(string: raw) ?? URL(fileURLWithPath: raw)) : URL(fileURLWithPath: raw)
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { throw ImportFailure("共有ファイルが空です") }
        return data
    }

    nonisolated private static func textValue(_ item: SharedInboxItem) throws -> String {
        if let direct = item.text ?? item.url, !direct.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return direct.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let data = try readBytes(item)
        let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw ImportFailure("共有テキストが空です") }
        return value
    }

    nonisolated private static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    // MARK: 題

    /// URL の題（ホスト名）。
    nonisolated static func urlTitle(_ value: String) -> String? {
        guard let host = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines))?.host, !host.isEmpty else { return nil }
        return host
    }

    /// 新しいノートの題: 送り先の題 → 最初の項目の名前（拡張子なし）→ URL のホスト → ファイル名 → 「共有ノート 月/日」。
    nonisolated static func documentTitle(_ items: [SharedInboxItem], now: Date, calendar: Calendar = ReminderSchedule.localCalendar()) -> String {
        for item in items {
            if let title = SharedInboxItem.clean(item.destinationTitle) { return title }
        }
        guard let first = items.first else { return "共有ノート" }
        if let name = SharedInboxItem.clean(first.name) { return withoutExtension(name) }
        if let url = first.url, let host = urlTitle(url) { return host }
        if let fileName = SharedInboxItem.clean(SharedIncomingFiles.fileName(first.path)) { return withoutExtension(fileName) }
        let parts = calendar.dateComponents([.month, .day], from: now)
        return "共有ノート \(parts.month ?? 0)/\(parts.day ?? 0)"
    }

    nonisolated static func withoutExtension(_ value: String) -> String {
        guard let dot = value.lastIndex(of: "."), dot != value.startIndex else { return value }
        return String(value[..<dot])
    }
}

/// 共有されたテキストを紙のページの絵にする（今のアプリの ImportService.textPages と同じ大きさ・文字の大きさ）。
enum SharedTextPages {
    static let width: Double = 1600
    static let height: Double = 2100
    static let padding: Double = 120
    static let maxLines = 27
    static let fontSize: CGFloat = 42
    static let lineHeight: CGFloat = 42 * 1.48
    static var bodyWidth: Double { width - padding * 2 }

    nonisolated static func bodyAttributes() -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        return [
            .font: UIFont.systemFont(ofSize: fontSize),
            .foregroundColor: UIColor(red: 0x2C / 255, green: 0x2C / 255, blue: 0x2E / 255, alpha: 1),
            .paragraphStyle: paragraph,
        ]
    }

    /// 改行をそろえ、`\f` で区切り、1ページ27行ずつに分ける。
    nonisolated static func chunks(_ text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.components(separatedBy: "\u{0C}")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .flatMap { splitIntoPages($0) }
    }

    /// 実際の行の折り返し（TextKit）で数え、27行ずつに切る。
    nonisolated static func splitIntoPages(_ section: String, lines: Int = maxLines) -> [String] {
        guard !section.isEmpty else { return [] }
        let storage = NSTextStorage(string: section, attributes: bodyAttributes())
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: bodyWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)

        var lineStarts: [Int] = []
        var glyph = 0
        let glyphCount = layout.numberOfGlyphs
        while glyph < glyphCount {
            var range = NSRange(location: 0, length: 0)
            _ = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range)
            lineStarts.append(layout.characterIndexForGlyph(at: range.location))
            glyph = max(NSMaxRange(range), glyph + 1)
        }
        let full = section as NSString
        guard lineStarts.count > lines else { return [section] }
        var pages: [String] = []
        var line = 0
        while line < lineStarts.count {
            let start = lineStarts[line]
            let end = line + lines < lineStarts.count ? lineStarts[line + lines] : full.length
            pages.append(full.substring(with: NSRange(location: start, length: end - start)))
            line += lines
        }
        return pages
    }

    /// 1ページを PNG にする（白い紙・題は2行まで・本文・2ページ以上なら右下に「n / N」）。
    nonisolated static func render(_ text: String, title: String, pageNumber: Int, pageCount: Int) -> Data? {
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))

            let titleParagraph = NSMutableParagraphStyle()
            titleParagraph.minimumLineHeight = 66 * 1.15
            titleParagraph.maximumLineHeight = 66 * 1.15
            titleParagraph.lineBreakMode = .byTruncatingTail
            let titleAttributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 66, weight: .bold),
                .foregroundColor: UIColor(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255, alpha: 1),
                .paragraphStyle: titleParagraph,
            ]
            let titleText = NSAttributedString(string: title, attributes: titleAttributes)
            let titleBox = CGRect(x: padding, y: 110, width: bodyWidth, height: 66 * 1.15 * 2)
            let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
            let titleHeight = min(titleBox.height, ceil(titleText.boundingRect(with: titleBox.size, options: options, context: nil).height))
            titleText.draw(with: titleBox, options: options, context: nil)

            let bodyTop = 150 + titleHeight
            let body = NSAttributedString(string: text, attributes: bodyAttributes())
            let bodyBox = CGRect(x: padding, y: bodyTop, width: bodyWidth, height: lineHeight * CGFloat(maxLines))
            body.draw(with: bodyBox, options: options, context: nil)

            if pageCount > 1 {
                let number = NSAttributedString(string: "\(pageNumber) / \(pageCount)", attributes: [
                    .font: UIFont.systemFont(ofSize: 30),
                    .foregroundColor: UIColor(red: 0x8E / 255, green: 0x8E / 255, blue: 0x93 / 255, alpha: 1),
                ])
                let numberSize = number.size()
                number.draw(at: CGPoint(x: width - padding - numberSize.width, y: 2020))
            }
        }
        return image.pngData()
    }
}
