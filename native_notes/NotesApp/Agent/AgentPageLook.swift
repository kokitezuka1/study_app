import Foundation

// エージェントが「ページの絵を見る」ための決まり（手書き・図・写真は、文字の命令では読めないことがあるので）。
//
// - 依頼の最初の番には、見ているページの絵を1枚つける。
// - AI が `look_at_pages` を使うと、そのページの絵を次の番の依頼につける（1回に4ページ、1つの番に6枚まで）。
// - 絵は、その番だけにつける（次の番には付けない。依頼が大きくなりすぎないように）。
// - 読むだけなので、どの権限のモードでも動く。
// 絵を作るのは「ノートへの質問」と同じ `AIPageImageRenderer`（長辺1568px の JPEG・作った絵は覚えておく）。

/// AI に見せるページの絵1枚。
struct AgentPageLook: Equatable, Sendable {
    var noteID: String
    var noteTitle: String
    /// 1から数えたページ番号。
    var pageNumber: Int
    /// JPEG。
    var image: Data
}

/// `look_at_pages` の引数から読んだ、見るページ。
struct AgentLookSelection: Equatable, Sendable {
    /// 見るページ（1から・頼まれた順・重なりなし・上限まで）。
    var pages: [Int] = []
    /// ノートに無い番号（頼まれた順）。
    var outOfRange: [Int] = []
    /// 上限を超えて見なかった枚数。
    var skipped = 0
}

/// エージェントだけの道具「ページを見る」（秘書の命令の表には入れない）。
enum AgentLookTool {
    static let name = "look_at_pages"
    /// 1回で見るページの上限。
    static let maxPagesPerCall = 4
    /// 1つの番の依頼につける絵の上限（最初の番の見ているページも含む）。
    static let maxImagesPerTurn = 6
    /// 範囲（"3-40" など）を広げるときの上限（変な指定で長く回らないように）。
    static let maxExpanded = 200

    /// 命令の一覧に出す定義（読むだけ）。
    nonisolated static var definition: SecretaryActionDefinition {
        SecretaryActionDefinition(
            name: name,
            description: "ページの絵（手書き・図・貼った画像・テキストを重ねた見た目）を見る。絵は次の番の依頼に添付される。"
                + "手書きや図の中身を確かめたいときに使う。1回に\(maxPagesPerCall)ページまで",
            args: [
                "pages": .any("見るページの番号（1から）。数・数の配列・\"3-5\" や \"2,4\" のような文字", required: true),
                "note": .string("ノートの id（省略なら開いているノート）"),
            ],
            readOnly: true,
            confirmTitle: "ページを見る"
        )
    }

    // MARK: 引数を読む

    /// ページの指定を読む。範囲外の番号は捨てて outOfRange に、excluding（もう添付するページ）は飛ばす。
    nonisolated static func select(_ value: SecretaryJSON?, pageCount: Int, limit: Int = maxPagesPerCall,
                                   excluding: Set<Int> = []) -> AgentLookSelection {
        var result = AgentLookSelection()
        var seen = excluding
        let cap = max(0, limit)
        for n in numbers(in: value) {
            guard n >= 1, n <= pageCount else {
                if !result.outOfRange.contains(n) { result.outOfRange.append(n) }
                continue
            }
            guard seen.insert(n).inserted else { continue }
            if result.pages.count < cap {
                result.pages.append(n)
            } else {
                result.skipped += 1
            }
        }
        return result
    }

    /// 指定に書かれた番号を、書かれた順に並べる（範囲は広げる）。
    nonisolated static func numbers(in value: SecretaryJSON?) -> [Int] {
        guard let value else { return [] }
        var out: [Int] = []
        switch value {
        case .number(let n):
            if n == n.rounded(), abs(n) < 1e9 { out.append(Int(n)) }
        case .string(let s):
            out += numbers(inText: s)
        case .array(let items):
            for item in items {
                out += numbers(in: item)
                if out.count > maxExpanded { break }
            }
        default:
            break
        }
        return Array(out.prefix(maxExpanded))
    }

    /// "3", "2,4、6", "3-5", "３〜５", "p.3" のような文字から番号を読む。
    nonisolated static func numbers(inText text: String) -> [Int] {
        // 全角の数字を半角に、範囲の印を "-" にそろえる。
        var normalized = ""
        for scalar in text.unicodeScalars {
            if (0xFF10...0xFF19).contains(scalar.value), let ascii = Unicode.Scalar(scalar.value - 0xFF10 + 0x30) {
                normalized.unicodeScalars.append(ascii)
            } else if "〜~～−–—".unicodeScalars.contains(scalar) {
                normalized.append("-")
            } else {
                normalized.unicodeScalars.append(scalar)
            }
        }
        guard let regex = try? NSRegularExpression(pattern: #"([0-9]{1,6})(?:\s*-\s*([0-9]{1,6}))?"#) else { return [] }
        let ns = normalized as NSString
        var out: [Int] = []
        for match in regex.matches(in: normalized, range: NSRange(location: 0, length: ns.length)) {
            guard let a = Int(ns.substring(with: match.range(at: 1))) else { continue }
            let second = match.range(at: 2)
            if second.location != NSNotFound, let b = Int(ns.substring(with: second)) {
                let lower = min(a, b), upper = max(a, b)
                let end = min(upper, lower + maxExpanded - 1)
                out += Array(lower...end)
            } else {
                out.append(a)
            }
            if out.count > maxExpanded { break }
        }
        return out
    }

    // MARK: 文

    /// 「3・5ページ目」のような言い方。
    nonisolated static func describe(_ pages: [Int]) -> String {
        pages.map(String.init).joined(separator: "・") + "ページ目"
    }

    /// 命令の結果の1行に書く説明。
    nonisolated static func summary(title: String, looked: [Int], selection: AgentLookSelection,
                                    failed: [Int]) -> String {
        var text = "「\(title)」の\(describe(looked))の絵を、次の番に添付します"
        if !selection.outOfRange.isEmpty {
            text += "（\(selection.outOfRange.map(String.init).joined(separator: "・"))ページ目はノートにありません）"
        }
        if selection.skipped > 0 {
            text += "（上限を超えた\(selection.skipped)ページは見ていません。続きは次の返事で頼んでください）"
        }
        if !failed.isEmpty {
            text += "（\(describe(failed))は絵を作れませんでした）"
        }
        return text
    }
}

/// ページの絵を作る（アプリの本物。描くのは裏で行い、画面を止めない）。
@MainActor
enum AgentPageImages {
    /// アプリのノートの置き場所から、ページごとの JPEG を作る（作れなかったページは nil）。
    static func render(noteID: String, pages: [StudyPage]) async -> [Data?] {
        guard !pages.isEmpty, let store = AppServices.shared?.store else { return pages.map { _ -> Data? in nil } }
        let renderer = AIPageImageRenderer(
            imageDirectory: store.images.directory,
            pdfURL: store.pdfURL(noteID: noteID),
            pageMapURL: store.pageMapURL(noteID: noteID)
        )
        return await render(pages, with: renderer)
    }

    /// 裏のスレッドで描く（「ノートへの質問」と同じく、UIGraphicsImageRenderer は裏で使える）。
    nonisolated static func render(_ pages: [StudyPage], with renderer: AIPageImageRenderer) async -> [Data?] {
        await Task.detached(priority: .userInitiated) { () -> [Data?] in
            let all = renderer.jpegs(for: pages)
            if all.count == pages.count { return all.map { Optional($0) } }
            // 作れなかったページがあるときは、番号がずれないよう1枚ずつ作る（作った絵は覚えているので速い）。
            return pages.map { renderer.jpegs(for: [$0]).first }
        }.value
    }
}
