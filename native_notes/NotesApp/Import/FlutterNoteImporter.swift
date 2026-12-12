import Foundation

/// 今のアプリ（Flutter 版、study_app/lib/models/models.dart）の JSON の値を、型のまま持つ箱。
/// このアプリのモデルに無い項目（stickers・textNotes・imageNotes・questions・ink など）を、
/// 読んだ形のまま書き戻すために使う。
enum FlutterJSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([FlutterJSON])
    case object([String: FlutterJSON])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([FlutterJSON].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: FlutterJSON].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "読めない JSON の値")
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// 読み込んだノート1冊。`document` はこのアプリの形（読めた項目）、`original` は読んだ元の JSON 全体。
/// 書き戻すときは `original` を土台に、`document` の内容を重ねる（知らない項目は消えない）。
struct FlutterNoteBundle: Sendable {
    /// このアプリの形のノート。編集したらここを書き換える。
    var document: StudyDocument
    /// 読んだ元の JSON（知らない項目を含む全体）。
    let original: FlutterJSON

    /// 元の JSON に `document` の内容を重ねた JSON（Data）を作る。
    func encodedData() throws -> Data {
        let modelData = try NoteJSON.encoder().encode(document)
        let model = try JSONDecoder().decode(FlutterJSON.self, from: modelData)
        let merged = FlutterJSONMerge.merge(original: original, model: model)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(merged)
    }

    /// ページ（id）の、このアプリがまだモデルに持たない項目（"stickers"・"textNotes"・"imageNotes"・"questions" など）を、
    /// 生の JSON の配列のまま返す。無ければ空。
    func rawItems(pageID: String, key: String) -> [FlutterJSON] {
        guard case .object(let root) = original,
              case .array(let pages)? = root["pages"] else { return [] }
        for page in pages {
            guard case .object(let fields) = page,
                  case .string(let id)? = fields["id"], id == pageID,
                  case .array(let items)? = fields[key] else { continue }
            return items
        }
        return []
    }
}

/// 今のアプリのノートの JSON を読む。
enum FlutterNoteImporter {
    enum ImportError: Error, Equatable {
        /// 最上位が JSON のオブジェクトでない。
        case notAnObject
    }

    static func read(_ data: Data) throws -> FlutterNoteBundle {
        let original = try JSONDecoder().decode(FlutterJSON.self, from: data)
        guard case .object = original else { throw ImportError.notAnObject }
        // 日付・キー名は既存の Codable（NoteJSON・InkModel）に任せる。知らないキーは無視される。
        let document = try NoteJSON.decoder().decode(StudyDocument.self, from: data)
        return FlutterNoteBundle(document: document, original: original)
    }

    static func read(url: URL) throws -> FlutterNoteBundle {
        try read(Data(contentsOf: url))
    }
}

/// 元の JSON に、このアプリのモデルの内容を重ねる。
/// - オブジェクト: モデルにあるキーだけ上書きし、無いキーは元の値を残す。元に無くて、モデルの空の配列は書かない。
/// - 「id」を持つ要素だけの配列（pages・strokes）: モデルの並びに合わせ、同じ id の元の要素へ重ねる。
///   元にあってモデルに無い要素は消える（消された線・ページ）。新しい要素はそのまま入る。
/// - 日付の文字列: 同じ時刻（1ms 未満の差）なら元の書き方を残す（Flutter の書き方を崩さない）。
/// - それ以外（数・文字・pts のような数の配列）: モデルの値。
enum FlutterJSONMerge {
    static func merge(original: FlutterJSON, model: FlutterJSON) -> FlutterJSON {
        switch (original, model) {
        case (.object(let old), .object(let new)):
            var result = old
            for (key, value) in new {
                if let before = old[key] {
                    result[key] = merge(original: before, model: value)
                } else if case .array(let items) = value, items.isEmpty {
                    // 元の JSON に無い空の配列（モデルの既定値）は書き足さない。
                    continue
                } else {
                    result[key] = value
                }
            }
            return .object(result)

        case (.array(let old), .array(let new)) where old.allSatisfy(hasID) && new.allSatisfy(hasID):
            var byID: [String: FlutterJSON] = [:]
            for item in old {
                if let id = idOf(item), byID[id] == nil { byID[id] = item }
            }
            return .array(new.map { item in
                guard let id = idOf(item), let before = byID[id] else { return item }
                return merge(original: before, model: item)
            })

        case (.string(let a), .string(let b)) where a != b && sameInstant(a, b):
            return original

        default:
            return model
        }
    }

    private static func idOf(_ item: FlutterJSON) -> String? {
        guard case .object(let fields) = item, case .string(let id)? = fields["id"] else { return nil }
        return id
    }

    private static func hasID(_ item: FlutterJSON) -> Bool {
        idOf(item) != nil
    }

    private static func sameInstant(_ a: String, _ b: String) -> Bool {
        guard let x = NoteJSON.parseDate(a), let y = NoteJSON.parseDate(b) else { return false }
        return abs(x.timeIntervalSince(y)) < 0.001
    }
}
