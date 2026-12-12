import Foundation

// 古典文法・漢文の句形の小さな辞典（アプリに内蔵。ネットも AI も使わない）。
// 中身は今のアプリの study_app/lib/data/kobun_grammar.dart・kanbun_grammar.dart と同じ。
// Dart 側を直したら `python3 tools/kobun_to_json.py` で Resources/*.json を作り直す。

/// 表1つ（例:「活用表」「意味と見分け方」）。
struct KobunTable: Decodable, Hashable, Sendable {
    var caption: String
    var header: [String]
    var rows: [[String]]

    /// 活用表（形の列を真ん中に揃え、1列目を太くする）。
    var isConjugationTable: Bool { caption == "活用表" }
}

/// 辞典の1項目。
struct KobunEntry: Decodable, Hashable, Identifiable, Sendable {
    /// 辞典の中の並び順（検索で同じ点数のときの順番にも使う）。
    var id: Int = 0
    /// 「助動詞」「敬語」「識別」「助詞」、漢文は「再読文字」など。
    var category: String
    /// 見出し。例:「む(ん)」。
    var title: String
    /// 検索に使う言葉（表記ゆれ・意味など）。
    var keywords: [String]
    var tables: [KobunTable]
    /// 表の下に書く補足。
    var notes: [String] = []
    /// 一覧の1行に使う表の番号（-1 なら最後の表）。
    var previewTable: Int = -1

    private enum CodingKeys: String, CodingKey {
        case category, title, keywords, tables, notes, previewTable
    }

    init(id: Int = 0, category: String, title: String, keywords: [String], tables: [KobunTable], notes: [String] = [], previewTable: Int = -1) {
        self.id = id
        self.category = category
        self.title = title
        self.keywords = keywords
        self.tables = tables
        self.notes = notes
        self.previewTable = previewTable
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        category = try c.decode(String.self, forKey: .category)
        title = try c.decode(String.self, forKey: .title)
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        tables = try c.decodeIfPresent([KobunTable].self, forKey: .tables) ?? []
        notes = try c.decodeIfPresent([String].self, forKey: .notes) ?? []
        previewTable = try c.decodeIfPresent(Int.self, forKey: .previewTable) ?? -1
    }

    /// 一覧に出す1行（previewTable の表の、各行の1列目を「・」でつなぐ）。
    var preview: String {
        guard !tables.isEmpty else { return "" }
        let t = previewTable >= 0 && previewTable < tables.count ? tables[previewTable] : tables[tables.count - 1]
        return t.rows.compactMap(\.first).joined(separator: "・")
    }

    /// 文字でノートに貼るとき（あとから直せる）。Dart の pasteText と同じ形。
    var pasteText: String {
        var s = "【\(title)】"
        for t in tables {
            s += "\n\(t.caption)"
            s += "\n" + t.header.joined(separator: "　")
            for r in t.rows {
                s += "\n" + r.joined(separator: "　")
            }
        }
        for n in notes {
            s += "\n\(n)"
        }
        return s
    }

    /// 検索の対象になる文字（見出し・検索語・表の中身・補足）。
    var haystack: String {
        var parts = [title]
        parts += keywords
        for t in tables {
            for r in t.rows { parts += r }
        }
        parts += notes
        return parts.joined(separator: " ")
    }

    /// 見出しを「()（）・」で分けた名前。「む(ん)」→ む・ん。
    var names: [String] {
        title.components(separatedBy: CharacterSet(charactersIn: "()（）・")).filter { !$0.isEmpty }
    }
}

/// 助動詞の活用（活用表の1行目から）。
struct KobunConjugation: Equatable, Sendable {
    static let formNames = ["未然形", "連用形", "終止形", "連体形", "已然形", "命令形"]

    var word: String
    /// 接続（例:「未然形」）。
    var connection: String
    /// 活用の型（例:「下二段型」）。
    var kind: String
    /// 未然形〜命令形の6つ（「○」は無い形）。
    var forms: [String]
    /// 補助活用など2行目以降。
    var extraRows: [Row]

    struct Row: Equatable, Sendable {
        var label: String
        var forms: [String]
    }

    /// 形の名前（「連体形」など）で引く。無い形・知らない名前は nil。
    func form(_ name: String) -> String? {
        guard let i = Self.formNames.firstIndex(of: name), i < forms.count else { return nil }
        let f = forms[i]
        return f == "○" ? nil : f
    }
}

/// 辞典の種類。
enum KobunDictionaryKind: String, CaseIterable, Sendable {
    case kobun
    case kanbun

    var title: String {
        switch self {
        case .kobun: "古典文法"
        case .kanbun: "漢文の句形"
        }
    }

    var searchPrompt: String {
        switch self {
        case .kobun: "古典文法を検索（例: む / 推量 / ぬ 識別）"
        case .kanbun: "漢文の句形を検索（例: 未 / いまだ / 反語）"
        }
    }

    var symbolName: String {
        switch self {
        case .kobun: "character.book.closed.ja"
        case .kanbun: "text.book.closed"
        }
    }

    var resourceName: String {
        switch self {
        case .kobun: "kobun_grammar"
        case .kanbun: "kanbun_grammar"
        }
    }
}

/// バンドルの中のファイルを探すための目印（テストからもアプリのバンドルを指せる）。
final class KobunBundleToken {}

/// 辞典1冊（分類と項目）。
struct KobunDictionary: Sendable {
    var kind: KobunDictionaryKind
    var categories: [String]
    var entries: [KobunEntry]

    private struct File: Decodable {
        var categories: [String]
        var entries: [KobunEntry]
    }

    /// JSON から読む。並び順を id に入れる。
    static func decode(_ data: Data, kind: KobunDictionaryKind) throws -> KobunDictionary {
        let file = try JSONDecoder().decode(File.self, from: data)
        var entries = file.entries
        for i in entries.indices { entries[i].id = i }
        return KobunDictionary(kind: kind, categories: file.categories, entries: entries)
    }

    /// アプリに入っている辞典。読めなければ空。
    static func load(_ kind: KobunDictionaryKind, bundle: Bundle = Bundle(for: KobunBundleToken.self)) -> KobunDictionary {
        let url = bundle.url(forResource: kind.resourceName, withExtension: "json")
            ?? bundle.url(forResource: kind.resourceName, withExtension: "json", subdirectory: "Resources")
        guard let url, let data = try? Data(contentsOf: url), let dict = try? decode(data, kind: kind) else {
            return KobunDictionary(kind: kind, categories: [], entries: [])
        }
        return dict
    }

    private static let cachedKobun = load(.kobun)
    private static let cachedKanbun = load(.kanbun)

    /// 1度だけ読んで使い回す。
    static func shared(_ kind: KobunDictionaryKind) -> KobunDictionary {
        switch kind {
        case .kobun: cachedKobun
        case .kanbun: cachedKanbun
        }
    }

    /// `query` を空白で区切った言葉がすべて入っている項目を、近い順に返す（Dart の searchKobunEntries と同じ）。
    /// 見出しが一致するものを先に、次に検索語、最後に表や補足の文字。空なら全部（分類で絞る）。
    func search(_ query: String, category: String? = nil) -> [KobunEntry] {
        KobunSearch.search(entries, query: query, category: category)
    }

    /// 見出しで引く（「む」で「む(ん)」も見つかる）。
    func entry(named word: String) -> KobunEntry? {
        let w = KobunSearch.normalize(word)
        guard !w.isEmpty else { return nil }
        if let exact = entries.first(where: { KobunSearch.normalize($0.title) == w }) { return exact }
        return entries.first(where: { $0.names.map(KobunSearch.normalize).contains(w) })
    }

    /// 助動詞の活用を引く（例:「ず」「む」「たり」）。活用表の無い項目は nil。
    func conjugation(of word: String) -> KobunConjugation? {
        let w = KobunSearch.normalize(word)
        let candidates = entries.filter { e in
            e.tables.contains(where: \.isConjugationTable)
                && (KobunSearch.normalize(e.title) == w || e.names.map(KobunSearch.normalize).contains(w))
        }
        guard let entry = candidates.first,
              let table = entry.tables.first(where: \.isConjugationTable),
              let first = table.rows.first, first.count >= 9
        else { return nil }
        let extra = table.rows.dropFirst().filter { $0.count >= 8 }.map { KobunConjugation.Row(label: $0[0], forms: Array($0[2...7])) }
        return KobunConjugation(word: first[0], connection: first[1], kind: first[8], forms: Array(first[2...7]), extraRows: extra)
    }

    /// ある形（例:「ぬる」「ざり」）が、どの助動詞のどの活用形かを引く。「まほしく(まほしから)」のような
    /// かっこの中の形も数える。見つかった順に返す。
    func formsMatching(_ form: String) -> [KobunFormMatch] {
        let f = KobunSearch.normalize(form)
        guard !f.isEmpty else { return [] }
        var result: [KobunFormMatch] = []
        for e in entries {
            guard let table = e.tables.first(where: \.isConjugationTable) else { continue }
            for row in table.rows where row.count >= 8 {
                for (i, cell) in row[2...7].enumerated() {
                    let variants = cell.components(separatedBy: CharacterSet(charactersIn: "()（）・"))
                        .map(KobunSearch.normalize).filter { !$0.isEmpty && $0 != "○" }
                    let name = KobunConjugation.formNames[i]
                    if variants.contains(f), !result.contains(where: { $0.entry.id == e.id && $0.formName == name }) {
                        result.append(KobunFormMatch(entry: e, formName: name))
                    }
                }
            }
        }
        return result
    }
}

/// 形から引いた結果（どの助動詞の、どの活用形か）。
struct KobunFormMatch: Equatable, Sendable {
    var entry: KobunEntry
    var formName: String
}

enum KobunSearch {
    /// ひらがな・カタカナの違いと空白（半角・全角・改行）を無視して比べるための形（Dart の kobunNormalize と同じ）。
    static func normalize(_ s: String) -> String {
        var scalars = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            let v = u.value
            if v >= 0x30A1 && v <= 0x30F6, let h = Unicode.Scalar(v - 0x60) {
                scalars.append(h)
            } else if v == 0x20 || v == 0x3000 || v == 0x0A {
                continue
            } else {
                scalars.append(u)
            }
        }
        return String(scalars).lowercased()
    }

    static func search(_ all: [KobunEntry], query: String, category: String? = nil) -> [KobunEntry] {
        let pool = category.map { c in all.filter { $0.category == c } } ?? all
        let tokens = query
            .components(separatedBy: CharacterSet(charactersIn: " \t\n\u{3000}"))
            .map(normalize)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return pool }
        var scored: [(score: Int, entry: KobunEntry)] = []
        for e in pool {
            let title = normalize(e.title)
            let names = Set(e.names.map(normalize).filter { !$0.isEmpty })
            let keys = normalize(e.keywords.joined(separator: " "))
            let hay = normalize(e.haystack)
            var score = 0
            var ok = true
            for t in tokens {
                if title == t {
                    score += 100
                } else if names.contains(t) {
                    score += 90
                } else if title.contains(t) {
                    score += 60
                } else if keys.contains(t) {
                    score += 30
                } else if hay.contains(t) {
                    score += 5
                } else {
                    ok = false
                    break
                }
            }
            if ok { scored.append((score, e)) }
        }
        scored.sort { a, b in a.score != b.score ? a.score > b.score : a.entry.id < b.entry.id }
        return scored.map(\.entry)
    }
}

/// 古典のノートかどうか。ノートの名前か、入っているフォルダ（「国語/古典/単語」の道筋の各段）の名前に
/// 「古典」または「古文」が入っていれば古典とみなす（Dart の isClassicalNote と同じ）。
func isClassicalNote(title: String, group: String) -> Bool {
    let words = ["古典", "古文"]
    func hit(_ s: String) -> Bool { words.contains { s.contains($0) } }
    if hit(title) { return true }
    return group.split(separator: "/", omittingEmptySubsequences: false).contains { hit(String($0)) }
}
