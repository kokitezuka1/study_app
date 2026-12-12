import Foundation

// 共有シート（Share Extension）からの受け渡し（今のアプリの ios_integration_service.dart と
// ios/Shared/PrintNoteSharedStore.swift と同じ形）。
//
// Share Extension は App Group の container の `PrintNoteIntegration/Payloads/` にファイルを写し、
// 写し終わってから `PrintNoteIntegration/Manifests/<id>.json` を書く。アプリは Manifests を読んで取り込み、
// 取り込めたものだけを消す（complete）。取り込めなかったものは残し、次に開いたときにもう一度試す。

enum SharedInboxItemType: String, Codable, Sendable, CaseIterable {
    case image, pdf, url, text, file
}

/// 共有された1項目。キーは Share Extension が書く manifest と同じ。
struct SharedInboxItem: Codable, Equatable, Sendable {
    var id: String
    var batchId: String
    var type: SharedInboxItemType
    var path: String?
    var url: String?
    var text: String?
    var name: String?
    var mimeType: String?
    var destinationDocumentId: String?
    var destinationTitle: String?
    var inputIndex: Int = 0
    var createdAt: Date?

    init(
        id: String,
        batchId: String? = nil,
        type: SharedInboxItemType,
        path: String? = nil,
        url: String? = nil,
        text: String? = nil,
        name: String? = nil,
        mimeType: String? = nil,
        destinationDocumentId: String? = nil,
        destinationTitle: String? = nil,
        inputIndex: Int = 0,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.batchId = batchId ?? id
        self.type = type
        self.path = path
        self.url = url
        self.text = text
        self.name = name
        self.mimeType = mimeType
        self.destinationDocumentId = destinationDocumentId
        self.destinationTitle = destinationTitle
        self.inputIndex = inputIndex
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, batchId, type, path, url, text, name, mimeType, destinationDocumentId, destinationTitle, inputIndex, createdAt
    }

    /// 空の文字は無いものとして読む。知らない種類は file（今のアプリの tryParse と同じ）。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? {
            Self.clean(try? c.decodeIfPresent(String.self, forKey: key))
        }
        guard let id = text(.id) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "id が無い")
        }
        self.id = id
        batchId = text(.batchId) ?? id
        type = text(.type).flatMap { SharedInboxItemType(rawValue: $0.lowercased()) } ?? .file
        path = text(.path)
        url = text(.url)
        self.text = text(.text)
        name = text(.name)
        mimeType = text(.mimeType)
        destinationDocumentId = text(.destinationDocumentId)
        destinationTitle = text(.destinationTitle)
        inputIndex = (try? c.decodeIfPresent(Int.self, forKey: .inputIndex)) ?? 0
        createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
    }

    /// 辞書から読む（今のアプリの SharedInboxItem.tryParse）。id が無ければ nil。
    init?(dictionary: [String: Any]) {
        func text(_ key: String) -> String? {
            guard let value = dictionary[key], !(value is NSNull) else { return nil }
            return Self.clean("\(value)")
        }
        guard let id = text("id") else { return nil }
        self.init(
            id: id,
            batchId: text("batchId"),
            type: text("type").flatMap { SharedInboxItemType(rawValue: $0.lowercased()) } ?? .file,
            path: text("path"),
            url: text("url"),
            text: text("text"),
            name: text("name"),
            mimeType: text("mimeType"),
            destinationDocumentId: text("destinationDocumentId"),
            destinationTitle: text("destinationTitle")
        )
    }

    static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// ホーム画面のクイックアクション（Share Extension・ウィジェットと共有の受け渡し）。
enum SharedQuickAction: String, Codable, CaseIterable, Sendable {
    case scan, blank, lastNote, agenda, goals, morningAudio

    /// "morningAudio" か {"action": "morningAudio"} から読む。
    static func parse(_ value: Any?) -> SharedQuickAction? {
        if let text = value as? String { return SharedQuickAction(rawValue: text) }
        if let map = value as? [String: Any], let text = map["action"] as? String { return SharedQuickAction(rawValue: text) }
        return nil
    }
}

/// App Group の受信箱を読む・消す（書くのは Share Extension）。
final class SharedInboxStore: @unchecked Sendable {
    /// 今のアプリと同じ App Group（アプリと Share Extension の両方の entitlements に要る）。
    static let appGroupIdentifier = "group.com.kokitezuka.printnote"

    let payloadsURL: URL
    let manifestsURL: URL
    let quickActionURL: URL
    private let lock = NSLock()

    /// `baseURL` はテスト用。App Group が使えなければ nil（entitlements が無いとき）。
    init?(baseURL: URL? = nil) {
        let container: URL
        if let baseURL {
            container = baseURL
        } else if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier) {
            container = group
        } else {
            return nil
        }
        let root = container.appendingPathComponent("PrintNoteIntegration", isDirectory: true)
        payloadsURL = root.appendingPathComponent("Payloads", isDirectory: true)
        manifestsURL = root.appendingPathComponent("Manifests", isDirectory: true)
        quickActionURL = root.appendingPathComponent("pending-quick-action.json")
        try? FileManager.default.createDirectory(at: payloadsURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: manifestsURL, withIntermediateDirectories: true)
    }

    /// 取り込み待ちの項目（まとまりごとに、渡された順）。壊れた・中身の無いものは飛ばす。
    func pendingItems() -> [SharedInboxItem] {
        lock.lock()
        defer { lock.unlock() }
        let urls = (try? FileManager.default.contentsOfDirectory(at: manifestsURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        let decoder = JSONDecoder()
        let items = urls.compactMap { url -> SharedInboxItem? in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let item = try? decoder.decode(SharedInboxItem.self, from: data),
                  isReadable(item) else { return nil }
            return item
        }
        return Self.sorted(items)
    }

    /// まとまりの中は inputIndex の順、まとまりどうしは作った順（Share Extension と同じ）。
    static func sorted(_ items: [SharedInboxItem]) -> [SharedInboxItem] {
        items.sorted { a, b in
            let at = a.createdAt ?? .distantPast
            let bt = b.createdAt ?? .distantPast
            if a.batchId == b.batchId {
                if a.inputIndex != b.inputIndex { return a.inputIndex < b.inputIndex }
                return at < bt
            }
            return at < bt
        }
    }

    /// 取り込めた項目を消す（ファイルも）。もう無い id は済んだものとする。
    func complete(ids: [String]) {
        lock.lock()
        defer { lock.unlock() }
        let decoder = JSONDecoder()
        for id in Set(ids) where UUID(uuidString: id) != nil {
            let manifest = manifestsURL.appendingPathComponent("\(id).json")
            if let data = try? Data(contentsOf: manifest),
               let item = try? decoder.decode(SharedInboxItem.self, from: data),
               let path = item.path {
                let payload = URL(fileURLWithPath: path).standardizedFileURL
                if isInsidePayloads(payload) { try? FileManager.default.removeItem(at: payload) }
            }
            try? FileManager.default.removeItem(at: manifest)
        }
    }

    /// 待っているクイックアクションを1回だけ取り出す（読めたら消す）。
    func takePendingQuickAction() -> SharedQuickAction? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: quickActionURL) else { return nil }
        try? FileManager.default.removeItem(at: quickActionURL)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["version"] as? NSNumber)?.intValue == 1 else { return nil }
        return SharedQuickAction.parse(object)
    }

    private func isReadable(_ item: SharedInboxItem) -> Bool {
        if item.type == .url {
            guard let raw = item.url, let url = URL(string: raw), let scheme = url.scheme?.lowercased() else { return false }
            return scheme == "http" || scheme == "https"
        }
        guard let path = item.path else { return item.text != nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard isInsidePayloads(url) else { return false }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return size > 0
    }

    private func isInsidePayloads(_ url: URL) -> Bool {
        url.path.hasPrefix(payloadsURL.standardizedFileURL.path + "/")
    }
}

/// アプリに直接渡されたファイル（ファイルアプリの「共有」→このアプリ、ほかのアプリの「このアプリで開く」）を、
/// アプリの中の受け皿（Application Support/IncomingShares）に写して、受信箱の項目にする。
enum SharedIncomingFiles {
    static func directory() -> URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("IncomingShares", isDirectory: true)
    }

    /// 拡張子・MIME から種類を決める（今のアプリの _resolvedType と同じ）。
    static func resolvedType(_ item: SharedInboxItem) -> SharedInboxItemType {
        guard item.type == .file else { return item.type }
        let mime = item.mimeType?.lowercased() ?? ""
        let ext = fileExtension(item.name ?? item.path ?? "")
        if mime == "application/pdf" || ext == "pdf" { return .pdf }
        if mime.hasPrefix("image/") || imageExtensions.contains(ext) { return .image }
        if mime.hasPrefix("text/") || textExtensions.contains(ext) { return .text }
        return .file
    }

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "bmp", "tif", "tiff"]
    static let textExtensions: Set<String> = ["txt", "md", "markdown", "rtf", "csv", "tsv", "json", "xml", "html", "htm", "url"]

    static func fileName(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return path.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: false).last.map(String.init)
    }

    static func fileExtension(_ value: String) -> String {
        let name = fileName(value) ?? value
        guard let dot = name.lastIndex(of: ".") else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }

    /// 開いたファイルを写す（ファイルアプリの外のファイルは、写す間だけ開く）。
    static func stage(_ source: URL, destinationDocumentId: String? = nil) throws -> SharedInboxItem {
        let opened = source.startAccessingSecurityScopedResource()
        defer { if opened { source.stopAccessingSecurityScopedResource() } }
        let folder = directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let name = source.lastPathComponent.isEmpty ? "shared-item" : source.lastPathComponent
        let target = folder.appendingPathComponent("\(id)-\(name)")
        try FileManager.default.copyItem(at: source, to: target)
        return SharedInboxItem(
            id: id,
            type: .file,
            path: target.path,
            name: name,
            destinationDocumentId: destinationDocumentId,
            createdAt: Date()
        )
    }

    /// 取り込み終わった（または取り込めなかった）写しを消す。
    static func remove(_ items: [SharedInboxItem]) {
        let folder = directory().standardizedFileURL.path + "/"
        for item in items {
            guard let path = item.path else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if url.path.hasPrefix(folder) { try? FileManager.default.removeItem(at: url) }
        }
    }
}
