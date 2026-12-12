import Foundation

/// 本棚の操作で、ノートの JSON ファイルを直接書き換える部分。
///
/// フォルダの移動・お気に入り・ゴミ箱・題名と教科は、いちばん上の項目（group・favorite・trashed・title・subject）だけを
/// 書き換え、ほかの中身（今のアプリだけが知る項目も）はそのまま残す。更新日時（updated）は動かさない
/// （Dart の LibraryProvider._edit の touch: false と同じ）。
enum LibraryFileEditor {
    enum EditError: Error, Equatable {
        case notAnObject
    }

    /// いちばん上の項目を書き換える。値に nil を入れると、その項目を消す。
    nonisolated static func editTopLevel(at url: URL, _ edit: (inout [String: Any]) -> Void) throws {
        let data = try Data(contentsOf: url)
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EditError.notAnObject
        }
        edit(&object)
        let output = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        try output.write(to: url, options: .atomic)
    }

    nonisolated static func setGroup(_ group: String, at url: URL) throws {
        try editTopLevel(at: url) { $0["group"] = group }
    }

    /// Dart と同じく、お気に入りのときだけ `favorite: true` を書く（外すときは項目を消す）。
    nonisolated static func setFavorite(_ favorite: Bool, at url: URL) throws {
        try editTopLevel(at: url) { object in
            if favorite { object[StudyDocument.favoriteKey] = true } else { object.removeValue(forKey: StudyDocument.favoriteKey) }
        }
    }

    /// ゴミ箱に入れた時刻（nil ならゴミ箱から出す＝項目を消す）。
    nonisolated static func setTrashed(_ date: Date?, at url: URL) throws {
        try editTopLevel(at: url) { object in
            if let date { object[StudyDocument.trashedKey] = NoteJSON.formatUTC(date) } else { object.removeValue(forKey: StudyDocument.trashedKey) }
        }
    }

    nonisolated static func setInfo(title: String, subject: String, at url: URL) throws {
        try editTopLevel(at: url) { object in
            object["title"] = title
            object["subject"] = subject
        }
    }

    /// 同期の ON/OFF（今のアプリの `sync`。false が「この端末だけに保存」）。
    /// 今のアプリの setDocumentSync と同じく、更新日時も今にする（同期に戻した時、消した印より新しくなるように）。
    nonisolated static func setSync(_ enabled: Bool, now: Date, at url: URL) throws {
        try editTopLevel(at: url) { object in
            object["sync"] = enabled
            object["updated"] = NoteJSON.formatUTC(now)
        }
    }

    /// ノートが使う画像のキー（ページの背景と、貼った画像）。
    nonisolated static func referencedImageKeys(_ document: StudyDocument) -> [String] {
        var keys: [String] = []
        var seen = Set<String>()
        for page in document.pages {
            for key in [page.imageKey] + page.imageNotes.map(\.imageKey) {
                if !key.isEmpty, !seen.contains(key) {
                    seen.insert(key)
                    keys.append(key)
                }
            }
        }
        return keys
    }

    /// ノートを複製する（Dart の LibraryProvider.duplicate と同じ）。
    /// 画像は別のキーにコピーするので、元を消しても残る。PDF の背景と対応表も新しい id でコピーする。
    /// 名前は「◯◯のコピー」、同じフォルダに入る。ゴミ箱の印は外す。作ったノートの JSON の場所を返す。
    nonisolated static func duplicate(
        noteURL: URL,
        newID: String,
        now: Date,
        notesDirectory: URL,
        imageDirectory: URL,
        pdfDirectory: URL
    ) throws -> URL {
        let data = try Data(contentsOf: noteURL)
        let document = try NoteJSON.decoder().decode(StudyDocument.self, from: data)
        guard var text = String(data: data, encoding: .utf8) else { throw EditError.notAnObject }

        let manager = FileManager.default
        for key in referencedImageKeys(document) {
            let source = imageDirectory.appendingPathComponent(key)
            // キーはファイル名だけ（フォルダの外は触らない）。
            guard key == source.lastPathComponent, manager.fileExists(atPath: source.path) else { continue }
            let ext = source.pathExtension
            let newKey = ext.isEmpty ? NoteID.make() : NoteID.make() + "." + ext
            try manager.copyItem(at: source, to: imageDirectory.appendingPathComponent(newKey))
            text = text.replacingOccurrences(of: "\"\(key)\"", with: "\"\(newKey)\"")
        }

        guard var object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw EditError.notAnObject
        }
        let title = (object["title"] as? String) ?? document.title
        object["id"] = newID
        object["title"] = title + "のコピー"
        object.removeValue(forKey: StudyDocument.trashedKey)
        let stamp = NoteJSON.formatUTC(now)
        object["created"] = stamp
        object["updated"] = stamp
        let output = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        let target = notesDirectory.appendingPathComponent("\(newID).json")
        try output.write(to: target, options: .atomic)

        // PDF から作ったノートなら、背景の PDF とページの対応表も（ページの id は同じなので対応表はそのまま使える）。
        let oldID = document.id
        let pairs = [
            (DocumentStore.pdfFile(in: pdfDirectory, noteID: oldID), DocumentStore.pdfFile(in: pdfDirectory, noteID: newID)),
            (DocumentStore.pageMapFile(in: pdfDirectory, noteID: oldID), DocumentStore.pageMapFile(in: pdfDirectory, noteID: newID)),
        ]
        for (from, to) in pairs where manager.fileExists(atPath: from.path) {
            try? manager.removeItem(at: to)
            try? manager.copyItem(at: from, to: to)
        }
        return target
    }
}
