import Foundation

/// ノート1冊の見出し（ショートカットの「ノート」の候補）。
struct ExternalNoteSummary: Equatable, Sendable {
    var id: String
    var title: String
    var subject: String
    var folder: String
    var updated: Date
    var pageCount: Int
}

/// 検索の1件。
struct ExternalSearchHit: Equatable, Sendable {
    var noteID: String
    var title: String
    /// 1から数えたページ番号（題だけに当たったときは nil）。
    var page: Int?
    var snippet: String
}

/// ショートカット・Siri が読むための、ノートの一覧・検索・本文（読むだけ）。
/// ゴミ箱のノートは出さない。ロックしたノートは題だけ（中身は読まない）。
enum ExternalNoteCatalog {
    // MARK: 純粋な関数

    nonisolated static func isTrashed(_ d: StudyDocument) -> Bool {
        if case .string(let s)? = d.extra["trashed"], !s.isEmpty { return true }
        return false
    }

    nonisolated static func summary(_ d: StudyDocument) -> ExternalNoteSummary {
        ExternalNoteSummary(id: d.id, title: d.title, subject: d.subject, folder: d.group,
                            updated: d.updatedAt, pageCount: d.pages.count)
    }

    /// 題・教科・フォルダに語を含むノート（新しい順）。語が空ならすべて。
    nonisolated static func matching(_ query: String, in notes: [StudyDocument], limit: Int = 50) -> [ExternalNoteSummary] {
        let q = SearchText.normalize(query.trimmingCharacters(in: .whitespacesAndNewlines))
        return notes
            .filter { !isTrashed($0) }
            .filter { d in
                q.isEmpty || [d.title, d.subject, d.group].contains { SearchText.normalize($0).contains(q) }
            }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(limit)
            .map { summary($0) }
    }

    /// 中身まで探す。ロックしたノートは題だけで探す。
    nonisolated static func search(_ query: String, in notes: [StudyDocument], locked: Set<String>,
                                   limit: Int = 20) -> [ExternalSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = SearchText.normalize(trimmed)
        guard !q.isEmpty else { return [] }
        var hits: [ExternalSearchHit] = []
        for d in notes.filter({ !isTrashed($0) }).sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let titleHit = SearchText.normalize(d.title).contains(q)
            var pageHits: [NoteSearchHit] = []
            if !locked.contains(d.id) {
                pageHits = NoteSearch.search(trimmed, pages: d.pages, layouts: [:])
            }
            if pageHits.isEmpty {
                if titleHit { hits.append(ExternalSearchHit(noteID: d.id, title: d.title, page: nil, snippet: d.title)) }
            } else {
                for h in pageHits.prefix(3) {
                    hits.append(ExternalSearchHit(noteID: d.id, title: d.title, page: h.pageIndex + 1, snippet: h.snippet))
                }
            }
            if hits.count >= limit { break }
        }
        return Array(hits.prefix(limit))
    }

    /// 検索結果を、ショートカットに返す文にする。
    nonisolated static func format(_ hits: [ExternalSearchHit], query: String) -> String {
        guard !hits.isEmpty else { return "「\(query)」は見つかりませんでした" }
        var lines = ["「\(query)」: \(hits.count) 件"]
        for h in hits {
            let place = h.page.map { "\(h.title) p.\($0)" } ?? h.title
            lines.append("・\(place) — \(h.snippet)")
        }
        return lines.joined(separator: "\n")
    }

    /// ノートの文字（ページごとに、テキストボックス・手書きの読み取り・抽出した文字）。
    /// - Parameter page: 1から数えたページ番号。nil ならすべて。
    nonisolated static func text(of d: StudyDocument, page: Int? = nil, maxChars: Int = 20_000) -> String {
        var parts: [String] = []
        for (i, p) in d.pages.enumerated() {
            if let page, page != i + 1 { continue }
            let body = NoteSearch.pageText(p, layout: nil).trimmingCharacters(in: .whitespacesAndNewlines)
            if body.isEmpty { continue }
            parts.append(d.pages.count > 1 ? "— \(i + 1) ページ —\n\(body)" : body)
        }
        var out = parts.isEmpty ? "" : "\(d.title)\n\n" + parts.joined(separator: "\n\n")
        if out.count > maxChars { out = String(out.prefix(maxChars)) + "…" }
        return out
    }

    // MARK: アプリの中身から

    @MainActor
    static func summaries(ids: [String]) -> [ExternalNoteSummary] {
        let repo = ExternalAccess.repository()
        return ids.compactMap { id in
            guard let d = repo.note(id: id), !isTrashed(d) else { return nil }
            return summary(d)
        }
    }

    @MainActor
    static func matching(_ query: String) -> [ExternalNoteSummary] {
        matching(query, in: ExternalAccess.repository().allNotes())
    }

    @MainActor
    static func recent() -> [ExternalNoteSummary] {
        matching("", in: ExternalAccess.repository().allNotes(), limit: 30)
    }

    /// ロックしたノートの id（ロックの有無だけ。解除したかは問わない）。
    @MainActor
    static func lockedIDs(in notes: [StudyDocument]) -> Set<String> {
        Set(notes.map(\.id).filter { NoteLock.shared.isLocked($0) })
    }
}
