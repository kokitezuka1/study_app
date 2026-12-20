import UIKit
import UniformTypeIdentifiers

/// 共有された1つのもの（NSItemProvider）と、その種類。
/// NSItemProvider は読み込みを自分の裏のキューで行い、どのスレッドから頼んでもよいので、
/// 写す処理（ShareStaging）へ渡せるよう @unchecked Sendable にする。
struct ShareAttachment: @unchecked Sendable {
    enum Kind: Sendable, Equatable {
        case image, pdf, fileURL, url, text, unsupported
    }

    let provider: NSItemProvider
    let kind: Kind
    /// 読み込みに使う型（UTI）。
    let typeIdentifier: String
    /// 共有元が付けた名前（無いことが多い）。
    let suggestedName: String?

    init(provider: NSItemProvider) {
        self.provider = provider
        suggestedName = SharedInboxItem.clean(provider.suggestedName)
        let identifiers = provider.registeredTypeIdentifiers
        func first(_ type: UTType) -> String? {
            identifiers.first { UTType($0)?.conforms(to: type) == true }
        }
        // PDF → 画像 → ファイルの場所 → リンク → 文字の順（今のアプリの Share Extension と同じ）。
        if let id = first(.pdf) {
            kind = .pdf
            typeIdentifier = id
        } else if let id = first(.image) {
            kind = .image
            typeIdentifier = id
        } else if let id = first(.fileURL) {
            kind = .fileURL
            typeIdentifier = id
        } else if let id = first(.url) {
            kind = .url
            typeIdentifier = id
        } else if let id = first(.plainText) ?? first(.text) {
            kind = .text
            typeIdentifier = id
        } else {
            kind = .unsupported
            typeIdentifier = identifiers.first ?? UTType.data.identifier
        }
    }

    var isFile: Bool { kind == .image || kind == .pdf || kind == .fileURL }

    /// 送るものを並べる。Safari などは PDF・画像と一緒にページの URL も渡してくるので、
    /// ファイルがあるときは URL・文字を別のページにしない（今のアプリと同じ）。
    static func collect(from inputItems: [Any]) -> [ShareAttachment] {
        let providers = inputItems
            .compactMap { $0 as? NSExtensionItem }
            .flatMap { $0.attachments ?? [] }
        let all = providers.map { ShareAttachment(provider: $0) }
        guard all.contains(where: { $0.isFile }) else { return all }
        return all.filter { $0.kind != .url && $0.kind != .text }
    }
}

/// シートに出す「何を送るか」。読み込まずに、型と名前だけで作る。
struct ShareSummary {
    let title: String
    let detail: String?
    let symbolName: String
    /// 送れるものの数（送れない形式を除く）。
    let sendableCount: Int

    init(_ attachments: [ShareAttachment], contentText: String?) {
        let order: [ShareAttachment.Kind] = [.image, .pdf, .fileURL, .url, .text, .unsupported]
        var parts: [String] = []
        var kinds: [ShareAttachment.Kind] = []
        for kind in order {
            let count = attachments.filter { $0.kind == kind }.count
            guard count > 0 else { continue }
            kinds.append(kind)
            parts.append(Self.label(kind, count: count))
        }
        title = parts.isEmpty ? "送れるものがありません" : parts.joined(separator: "・")
        let sendable = kinds.filter { $0 != .unsupported }
        sendableCount = attachments.filter { $0.kind != .unsupported }.count
        symbolName = sendable.count == 1 ? Self.symbol(sendable[0]) : (sendable.isEmpty ? "questionmark.square.dashed" : "square.on.square")

        let names = attachments.filter { $0.kind != .unsupported }.compactMap(\.suggestedName)
        if !names.isEmpty {
            var text = names.prefix(3).joined(separator: "、")
            if names.count > 3 { text += " ほか\(names.count - 3)件" }
            detail = text
        } else if let contentText = SharedInboxItem.clean(contentText) {
            detail = String(contentText.prefix(160))
        } else {
            detail = nil
        }
    }

    static func label(_ kind: ShareAttachment.Kind, count: Int) -> String {
        switch kind {
        case .image: return "画像 \(count)枚"
        case .pdf: return "PDF \(count)件"
        case .fileURL: return "ファイル \(count)件"
        case .url: return count == 1 ? "リンク" : "リンク \(count)件"
        case .text: return count == 1 ? "テキスト" : "テキスト \(count)件"
        case .unsupported: return "送れない形式 \(count)件"
        }
    }

    static func symbol(_ kind: ShareAttachment.Kind) -> String {
        switch kind {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .fileURL: return "doc"
        case .url: return "link"
        case .text: return "text.alignleft"
        case .unsupported: return "questionmark.square.dashed"
        }
    }
}

/// 共有されたものを、App Group の受信箱へ1つずつ写す（manifest はまだ書かない。SharedInboxWriter.commit で書く）。
/// NSItemProvider の読み込みの返事は裏のキューに来る。一時ファイルはその返事の中でしか使えないので、その中で写し切る。
/// 1つずつ順に写すので、拡張機能のメモリに大きなものが重ならない。
enum ShareStaging {
    struct Outcome: Sendable {
        var items: [SharedInboxItem] = []
        var failures = 0
        var firstError: String?
    }

    /// 1回の送るの間で同じ値（裏のキューへ渡す）。
    private struct Context: Sendable {
        let writer: SharedInboxWriter
        let batchId: String
        let index: Int
        let name: String?
        let destinationTitle: String?
        let destinationDocumentId: String?
    }

    static func stageAll(_ attachments: [ShareAttachment], writer: SharedInboxWriter, destinationTitle: String?,
                         destinationDocumentId: String? = nil) async -> Outcome {
        let batchId = UUID().uuidString
        var outcome = Outcome()
        for (index, attachment) in attachments.enumerated() {
            if Task.isCancelled { break }
            let context = Context(writer: writer, batchId: batchId, index: index, name: attachment.suggestedName, destinationTitle: destinationTitle,
                                  destinationDocumentId: destinationDocumentId)
            do {
                let item = try await stage(attachment, context: context)
                outcome.items.append(item)
            } catch {
                outcome.failures += 1
                if outcome.firstError == nil { outcome.firstError = error.localizedDescription }
            }
        }
        return outcome
    }

    private static func stage(_ attachment: ShareAttachment, context: Context) async throws -> SharedInboxItem {
        switch attachment.kind {
        case .image, .pdf:
            // まずファイルのまま（メモリに読まない）。だめなら中身（URL・データ・画像）で。
            if let item = try? await loadFile(attachment, context: context) { return item }
            return try await loadItem(attachment, context: context)
        case .fileURL, .url, .text:
            return try await loadItem(attachment, context: context)
        case .unsupported:
            throw SharedInboxWriter.WriteError.unsupportedPayload
        }
    }

    /// ファイルとして受け取る。返事が来なければ nil。
    private static func loadFile(_ attachment: ShareAttachment, context: Context) async throws -> SharedInboxItem? {
        let identifier = attachment.typeIdentifier
        let type: SharedInboxItemType = attachment.kind == .pdf ? .pdf : .image
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SharedInboxItem?, Error>) in
            _ = attachment.provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                // この URL の一時ファイルは、ここを抜けると消える。ここで写し切る。
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                do {
                    let item = try context.writer.stageFile(
                        at: url,
                        batchId: context.batchId,
                        inputIndex: context.index,
                        type: ShareStaging.fileType(forExtension: url.pathExtension) ?? type,
                        name: ShareStaging.fileName(context.name, url: url, identifier: identifier),
                        mimeType: ShareStaging.mimeType(url: url, identifier: identifier),
                        destinationDocumentId: context.destinationDocumentId,
                destinationTitle: context.destinationTitle
                    )
                    continuation.resume(returning: item)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// 中身として受け取る（URL・文字・データ・画像のどれかが来る）。
    private static func loadItem(_ attachment: ShareAttachment, context: Context) async throws -> SharedInboxItem {
        let identifier = attachment.typeIdentifier
        let kind = attachment.kind
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SharedInboxItem, Error>) in
            attachment.provider.loadItem(forTypeIdentifier: identifier, options: nil) { value, loadError in
                do {
                    guard let value else { throw loadError ?? SharedInboxWriter.WriteError.unsupportedPayload }
                    let item = try ShareStaging.stageLoaded(value, kind: kind, identifier: identifier, context: context)
                    continuation.resume(returning: item)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func stageLoaded(_ value: Any, kind: ShareAttachment.Kind, identifier: String, context: Context) throws -> SharedInboxItem {
        if let url = value as? URL {
            return try stage(url: url, kind: kind, identifier: identifier, context: context)
        }
        if let text = value as? String {
            return try stage(text: text, kind: kind, context: context)
        }
        if let attributed = value as? NSAttributedString {
            return try stage(text: attributed.string, kind: kind, context: context)
        }
        if let data = value as? Data {
            if kind == .url || kind == .text {
                guard let text = String(data: data, encoding: .utf8) else { throw SharedInboxWriter.WriteError.unsupportedPayload }
                return try stage(text: text, kind: kind, context: context)
            }
            let name = fileName(context.name, url: nil, identifier: identifier)
            guard let type = fileType(forExtension: (name as NSString).pathExtension) ?? fileType(kind) else {
                throw SharedInboxWriter.WriteError.unsupportedPayload
            }
            return try context.writer.stageData(
                data,
                batchId: context.batchId,
                inputIndex: context.index,
                type: type,
                name: name,
                mimeType: UTType(identifier)?.preferredMIMEType,
                destinationDocumentId: context.destinationDocumentId,
                destinationTitle: context.destinationTitle
            )
        }
        if let image = value as? UIImage {
            // スクリーンショットの編集画面などは画像そのものを渡してくる。
            guard let png = image.pngData() else { throw SharedInboxWriter.WriteError.emptyPayload }
            let base = context.name.map { ($0 as NSString).deletingPathExtension }
            return try context.writer.stageData(
                png,
                batchId: context.batchId,
                inputIndex: context.index,
                type: .image,
                name: SharedInboxWriter.safeFileName(base ?? "画像", fallbackExtension: "png"),
                mimeType: "image/png",
                destinationDocumentId: context.destinationDocumentId,
                destinationTitle: context.destinationTitle
            )
        }
        throw SharedInboxWriter.WriteError.unsupportedPayload
    }

    private static func stage(url: URL, kind: ShareAttachment.Kind, identifier: String, context: Context) throws -> SharedInboxItem {
        if url.isFileURL {
            guard let type = fileType(forExtension: url.pathExtension) ?? fileType(kind) else {
                throw SharedInboxWriter.WriteError.unsupportedPayload
            }
            return try context.writer.stageFile(
                at: url,
                batchId: context.batchId,
                inputIndex: context.index,
                type: type,
                name: fileName(context.name, url: url, identifier: identifier),
                mimeType: mimeType(url: url, identifier: identifier),
                destinationDocumentId: context.destinationDocumentId,
                destinationTitle: context.destinationTitle
            )
        }
        return try context.writer.stageURL(
            url,
            batchId: context.batchId,
            inputIndex: context.index,
            name: context.name,
            destinationDocumentId: context.destinationDocumentId,
                destinationTitle: context.destinationTitle
        )
    }

    private static func stage(text: String, kind: ShareAttachment.Kind, context: Context) throws -> SharedInboxItem {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .url, let url = URL(string: trimmed), url.scheme != nil {
            return try stage(url: url, kind: kind, identifier: UTType.url.identifier, context: context)
        }
        return try context.writer.stageText(
            text,
            batchId: context.batchId,
            inputIndex: context.index,
            title: context.name,
            destinationDocumentId: context.destinationDocumentId,
                destinationTitle: context.destinationTitle
        )
    }

    // MARK: 種類・名前

    /// 拡張子から、ノートに取り込める種類を決める。分からなければ nil。
    static func fileType(forExtension ext: String) -> SharedInboxItemType? {
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return nil }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .text) { return .text }
        return nil
    }

    private static func fileType(_ kind: ShareAttachment.Kind) -> SharedInboxItemType? {
        switch kind {
        case .image: return .image
        case .pdf: return .pdf
        case .text: return .text
        case .fileURL, .url, .unsupported: return nil
        }
    }

    /// 共有元の名前（無ければファイル名）。拡張子が無ければ、ファイルか型から補う。
    static func fileName(_ suggested: String?, url: URL?, identifier: String) -> String {
        var ext = url?.pathExtension ?? ""
        if ext.isEmpty { ext = UTType(identifier)?.preferredFilenameExtension ?? "" }
        return SharedInboxWriter.safeFileName(suggested ?? url?.lastPathComponent, fallbackExtension: ext)
    }

    private static func mimeType(url: URL, identifier: String) -> String? {
        if !url.pathExtension.isEmpty, let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType {
            return mime
        }
        return UTType(identifier)?.preferredMIMEType
    }
}
