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

/// ノートを最後に開いた時刻（この端末だけ）。ホームの「最近開いたノート」（Library/HomeLayout.swift の HomeRecent）に使う。
/// 値は `{ノートの id: 1970年からの秒}`。増えすぎないよう、新しい方から maxEntries 件だけ残す。
enum NoteOpenedMemory {
    static let defaultsKey = "notes.openedAt"
    static let maxEntries = 60

    static func all(defaults: UserDefaults = .standard) -> [String: Date] {
        guard let raw = defaults.dictionary(forKey: defaultsKey) else { return [:] }
        var out: [String: Date] = [:]
        for (id, value) in raw {
            if let seconds = (value as? NSNumber)?.doubleValue {
                out[id] = Date(timeIntervalSince1970: seconds)
            }
        }
        return out
    }

    /// 開いたことを覚える（本棚がノートの画面を出した時）。
    static func record(noteID: String, at date: Date = Date(), defaults: UserDefaults = .standard) {
        guard !noteID.isEmpty else { return }
        var raw: [String: Double] = [:]
        for (id, value) in all(defaults: defaults) { raw[id] = value.timeIntervalSince1970 }
        raw[noteID] = date.timeIntervalSince1970
        if raw.count > maxEntries {
            let kept = raw.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(maxEntries)
            raw = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        defaults.set(raw, forKey: defaultsKey)
        // 開いた1回ずつの記録（授業の時間に開いたノートを覚える。Library/ClassTimetableStore.swift）。
        NoteOpenLog.record(noteID: noteID, at: date, defaults: defaults)
    }

    /// 記録を消す（ノートを完全に消した時など）。
    static func forget(noteID: String, defaults: UserDefaults = .standard) {
        NoteOpenLog.forget(noteID: noteID, defaults: defaults)
        guard var raw = defaults.dictionary(forKey: defaultsKey), raw[noteID] != nil else { return }
        raw.removeValue(forKey: noteID)
        defaults.set(raw, forKey: defaultsKey)
    }
}

/// ノートごとの拡大率（この端末だけ）。閉じて開き直すと、前の大きさに戻す。
/// （覚えていなかったので、縮めて書いていたノートを開き直すと、いつも画面の幅に合わせた大きさ＝大きく見えていた。）
enum NoteZoomMemory {
    static func key(_ noteID: String) -> String { "notes.zoom.\(noteID)" }

    static func zoom(for noteID: String, defaults: UserDefaults = .standard) -> CGFloat? {
        let value = defaults.double(forKey: key(noteID))
        return value > 0 ? CGFloat(value) : nil
    }

    /// 覚える。ほぼ等倍なら消す（覚えておく値を増やさない）。
    static func save(noteID: String, zoom: CGFloat, defaults: UserDefaults = .standard) {
        if abs(zoom - 1) < 0.01 {
            defaults.removeObject(forKey: key(noteID))
        } else {
            defaults.set(Double(zoom), forKey: key(noteID))
        }
    }
}
