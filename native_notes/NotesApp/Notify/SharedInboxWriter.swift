import Foundation

// 共有シート（Share Extension）が App Group の受信箱に書く側。
// アプリ（読む側 = SharedInboxStore）と Share Extension の両方に、このファイルをそのまま入れる（project.yml）。
//
// 書き方は今のアプリの PrintNoteSharedStore と同じ形:
// - 中身は `PrintNoteIntegration/Payloads/<id>-<名前>` に写す（写している間は `.<id>.partial` という隠しファイル）。
// - 写し終わってから `PrintNoteIntegration/Manifests/<id>.json`（SharedInboxItem を JSONEncoder の既定で）を書く。
// ここでは、まとまり（batch）の中身をぜんぶ写してから manifest をまとめて書く（`commit`）。
// 途中でアプリが読みに来ても、半分だけのまとまりを取り込まないように。

/// App Group の受信箱に書く。中身を写す（`stage…`）→ まとめて manifest を書く（`commit`）。やめたら `discard`。
/// 状態を持たない（ファイル名は毎回新しい UUID）ので、どのスレッドから呼んでもよい。
struct SharedInboxWriter: Sendable {
    let payloadsURL: URL
    let manifestsURL: URL

    enum WriteError: LocalizedError, Equatable {
        case emptyPayload
        case unsupportedPayload

        var errorDescription: String? {
            switch self {
            case .emptyPayload: return "中身が空のものは送れません。"
            case .unsupportedPayload: return "この形式はノートに送れません。"
            }
        }
    }

    /// `baseURL` はテスト用（SharedInboxStore と同じ）。App Group が使えなければ nil。
    init?(baseURL: URL? = nil) {
        guard let store = SharedInboxStore(baseURL: baseURL) else { return nil }
        payloadsURL = store.payloadsURL
        manifestsURL = store.manifestsURL
    }

    // MARK: 写す（manifest はまだ書かない）

    /// ファイルを写す（中身をメモリに読まず、ファイルのまま写す。大きな PDF でも拡張機能のメモリに乗せない）。
    func stageFile(
        at source: URL,
        batchId: String,
        inputIndex: Int,
        type: SharedInboxItemType,
        name: String?,
        mimeType: String? = nil,
        destinationDocumentId: String? = nil,
        destinationTitle: String? = nil,
        now: Date = Date()
    ) throws -> SharedInboxItem {
        guard type != .url else { throw WriteError.unsupportedPayload }
        let opened = source.startAccessingSecurityScopedResource()
        defer { if opened { source.stopAccessingSecurityScopedResource() } }

        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw WriteError.unsupportedPayload }
        guard (values.fileSize ?? 0) > 0 else { throw WriteError.emptyPayload }

        let id = UUID().uuidString
        let fileName = Self.safeFileName(name ?? source.lastPathComponent, fallbackExtension: source.pathExtension)
        let destination = payloadsURL.appendingPathComponent("\(id)-\(fileName)", isDirectory: false)
        let partial = payloadsURL.appendingPathComponent(".\(id).partial", isDirectory: false)
        let manager = FileManager.default
        do {
            try? manager.removeItem(at: partial)
            try manager.copyItem(at: source, to: partial)
            let copied = (try partial.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
            guard copied > 0 else { throw WriteError.emptyPayload }
            try manager.moveItem(at: partial, to: destination)
        } catch {
            try? manager.removeItem(at: partial)
            try? manager.removeItem(at: destination)
            throw error
        }
        return SharedInboxItem(
            id: id,
            batchId: batchId,
            type: type,
            path: destination.path,
            name: fileName,
            mimeType: SharedInboxItem.clean(mimeType),
            destinationDocumentId: SharedInboxItem.clean(destinationDocumentId),
            destinationTitle: SharedInboxItem.clean(destinationTitle),
            inputIndex: max(inputIndex, 0),
            createdAt: now
        )
    }

    /// 手元にあるデータを書く（読み込めたのがデータや画像だけだったとき）。
    func stageData(
        _ data: Data,
        batchId: String,
        inputIndex: Int,
        type: SharedInboxItemType,
        name: String,
        mimeType: String? = nil,
        destinationDocumentId: String? = nil,
        destinationTitle: String? = nil,
        now: Date = Date()
    ) throws -> SharedInboxItem {
        guard type != .url else { throw WriteError.unsupportedPayload }
        guard !data.isEmpty else { throw WriteError.emptyPayload }
        let id = UUID().uuidString
        let fileName = Self.safeFileName(name, fallbackExtension: nil)
        let destination = payloadsURL.appendingPathComponent("\(id)-\(fileName)", isDirectory: false)
        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return SharedInboxItem(
            id: id,
            batchId: batchId,
            type: type,
            path: destination.path,
            name: fileName,
            mimeType: SharedInboxItem.clean(mimeType),
            destinationDocumentId: SharedInboxItem.clean(destinationDocumentId),
            destinationTitle: SharedInboxItem.clean(destinationTitle),
            inputIndex: max(inputIndex, 0),
            createdAt: now
        )
    }

    /// 文字を書く。中身はファイル（今のアプリも読めるように path を持たせる）。
    /// `title` は共有元が付けた名前（無ければ nil。アプリが「共有されたテキスト」と題を付ける）。
    func stageText(
        _ text: String,
        batchId: String,
        inputIndex: Int,
        title: String? = nil,
        destinationDocumentId: String? = nil,
        destinationTitle: String? = nil,
        now: Date = Date()
    ) throws -> SharedInboxItem {
        guard SharedInboxItem.clean(text) != nil else { throw WriteError.emptyPayload }
        var item = try stageData(
            Data(text.utf8),
            batchId: batchId,
            inputIndex: inputIndex,
            type: .text,
            name: "text.txt",
            mimeType: "text/plain",
            destinationDocumentId: destinationDocumentId,
            destinationTitle: destinationTitle,
            now: now
        )
        item.name = SharedInboxItem.clean(title)
        return item
    }

    /// リンク（http・https だけ）。ファイルは作らず、manifest に URL だけを書く。
    func stageURL(
        _ url: URL,
        batchId: String,
        inputIndex: Int,
        name: String? = nil,
        destinationDocumentId: String? = nil,
        destinationTitle: String? = nil,
        now: Date = Date()
    ) throws -> SharedInboxItem {
        guard !url.isFileURL,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil else { throw WriteError.unsupportedPayload }
        return SharedInboxItem(
            id: UUID().uuidString,
            batchId: batchId,
            type: .url,
            url: url.absoluteString,
            name: SharedInboxItem.clean(name),
            mimeType: "text/uri-list",
            destinationDocumentId: SharedInboxItem.clean(destinationDocumentId),
            destinationTitle: SharedInboxItem.clean(destinationTitle),
            inputIndex: max(inputIndex, 0),
            createdAt: now
        )
    }

    // MARK: 渡す・やめる

    /// 写し終わった項目の manifest を書く（これでアプリから見える）。1つでも書けなければ、書いた分も消して投げる。
    func commit(_ items: [SharedInboxItem]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var written: [URL] = []
        do {
            for item in items {
                let url = manifestURL(for: item.id)
                try encoder.encode(item).write(to: url, options: .atomic)
                written.append(url)
            }
        } catch {
            written.forEach { try? FileManager.default.removeItem(at: $0) }
            throw error
        }
    }

    /// 写したけれど渡さない項目のファイルを消す（manifest があればそれも）。
    func discard(_ items: [SharedInboxItem]) {
        for item in items {
            if let path = item.path {
                let url = URL(fileURLWithPath: path).standardizedFileURL
                if isInsidePayloads(url) { try? FileManager.default.removeItem(at: url) }
            }
            try? FileManager.default.removeItem(at: manifestURL(for: item.id))
        }
    }

    /// どの manifest からも指されていない古いファイル（拡張機能が途中で終わった残り）を消す。消した数を返す。
    @discardableResult
    func sweepOrphans(olderThan age: TimeInterval = 24 * 60 * 60, now: Date = Date()) -> Int {
        let manager = FileManager.default
        let decoder = JSONDecoder()
        let manifests = (try? manager.contentsOfDirectory(at: manifestsURL, includingPropertiesForKeys: nil)) ?? []
        var referenced: Set<String> = []
        for url in manifests where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url),
               let item = try? decoder.decode(SharedInboxItem.self, from: data),
               let path = item.path {
                // 置き場の書き方（/var と /private/var など）に左右されないよう、ファイル名で比べる。
                referenced.insert(URL(fileURLWithPath: path).lastPathComponent)
            }
        }
        let payloads = (try? manager.contentsOfDirectory(at: payloadsURL, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var removed = 0
        for url in payloads {
            guard !referenced.contains(url.lastPathComponent) else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            guard now.timeIntervalSince(modified) > age else { continue }
            if (try? manager.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    // MARK: 名前

    /// ファイル名に使えない文字（/ \ : と制御文字）を - にし、100文字までにする。拡張子が無ければ補う（今のアプリと同じ）。
    static func safeFileName(_ raw: String?, fallbackExtension: String?) -> String {
        var value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        value = value.components(separatedBy: invalid).joined(separator: "-")
        value = String(value.prefix(100))
        if value.isEmpty || value == "." || value == ".." { value = "shared-item" }
        if (value as NSString).pathExtension.isEmpty,
           let ext = SharedInboxItem.clean(fallbackExtension) {
            value += ".\(ext)"
        }
        return value
    }

    private func manifestURL(for id: String) -> URL {
        manifestsURL.appendingPathComponent("\(id).json", isDirectory: false)
    }

    private func isInsidePayloads(_ url: URL) -> Bool {
        url.path.hasPrefix(payloadsURL.standardizedFileURL.path + "/")
    }
}
