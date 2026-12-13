import Foundation

/// ノートごとに、最後に見ていたページを覚える（この端末だけ。今のアプリの `lastPage:{ノートの id}` と同じ考え方）。
/// 次に開いた時、そのページから始める（前のアプリにあったのに、作り直しで抜けていた）。
/// ページは番号ではなく id で覚える（前にページを足したり消したりしても、同じページへ行く）。
enum LastPageMemory {
    static func key(_ noteID: String) -> String { "notes.lastPage.\(noteID)" }

    static func pageID(for noteID: String, defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key(noteID))
    }

    /// 覚える。1ページ目（nil・先頭）なら消す（覚えておく値を増やさない）。
    static func save(noteID: String, pageID: String?, isFirstPage: Bool, defaults: UserDefaults = .standard) {
        if let pageID, !pageID.isEmpty, !isFirstPage {
            defaults.set(pageID, forKey: key(noteID))
        } else {
            defaults.removeObject(forKey: key(noteID))
        }
    }

    /// 開いた時に移るページの番号。覚えたページが無い・1ページ目なら nil（動かさない）。
    static func startIndex(pageIDs: [String], remembered: String?) -> Int? {
        guard let remembered, let index = pageIDs.firstIndex(of: remembered), index > 0 else { return nil }
        return index
    }
}
