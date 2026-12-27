import Foundation

// 英語の長文の「わからない」の印。単語や表現に色を付け、わからない理由を書いておく。
//
// 置き場は、長文と同じ行（assignments の content）の `reading_marks`。1つの印が1つの項目で、
// Claude は長文を読む時に、印の付いた語・その文・理由を一緒に読める。
// 端末ごとに足し引きしても消し合わないよう、印ごとに新しいほうを採り、消した印は `deleted` の項目として残す。

struct ReadingMark: Equatable, Sendable, Identifiable {
    /// content の中の名前。
    static let contentKey = "reading_marks"
    /// 理由の選択肢（選ばなくてもよい）。
    static let kinds = ["単語の意味", "熟語・言い回し", "文のつくり", "話のつながり"]

    var id: String
    /// どの本文か（題の番号「(1) 長文」）。
    var no: String
    /// 本文（題名を除く）の中の場所。UTF-16 の数。
    var start: Int
    var length: Int
    /// 印を付けた語・表現と、それが入っている文。
    var text: String
    var sentence: String
    var kind = ""
    var comment = ""
    /// 付けた時刻（ISO、UTC）と、最後に変えた時刻（ミリ秒）。
    var at: String
    var edited: Int64
    var deleted = false

    var range: NSRange { NSRange(location: start, length: length) }
    var hasReason: Bool { !kind.isEmpty || !comment.isEmpty }
    /// 一覧に出す理由（「熟語・言い回し: take care とは違う？」）。
    var reasonLine: String { [kind, comment].filter { !$0.isEmpty }.joined(separator: ": ") }

    init(id: String = NoteID.make(), no: String, range: NSRange, body: String, now: Date) {
        self.id = id
        self.no = no
        start = range.location
        length = range.length
        text = (body as NSString).substring(with: range)
        sentence = ReadingMarkText.sentence(around: range, in: body)
        at = AgendaTime.utcISO(now)
        edited = now.millis
    }

    init?(json: JSONValue) {
        guard let o = json.objectValue, let id = o["id"]?.stringValue, !id.isEmpty else { return nil }
        self.id = id
        no = o["no"]?.str ?? ""
        start = o["start"]?.int ?? 0
        length = o["length"]?.int ?? 0
        text = o["text"]?.str ?? ""
        sentence = o["sentence"]?.str ?? ""
        kind = o["kind"]?.str ?? ""
        comment = o["comment"]?.str ?? ""
        at = o["at"]?.str ?? ""
        edited = Int64(o["edited"]?.int ?? 0)
        deleted = o["deleted"]?.boolValue == true
    }

    var json: JSONValue {
        var o: [String: JSONValue] = ["id": .string(id), "no": .string(no), "edited": .number(Double(edited))]
        if deleted {
            // 消した印は、中身を残さない。
            o["deleted"] = .bool(true)
            return .object(o)
        }
        o["start"] = .number(Double(start))
        o["length"] = .number(Double(length))
        o["text"] = .string(text)
        o["sentence"] = .string(sentence)
        o["kind"] = .string(kind)
        o["comment"] = .string(comment)
        o["at"] = .string(at)
        return .object(o)
    }

    static func list(_ value: JSONValue?) -> [ReadingMark] {
        merge((value?.arrayValue ?? []).compactMap { ReadingMark(json: $0) }, [])
    }

    static func json(_ marks: [ReadingMark]) -> JSONValue { .array(marks.map(\.json)) }

    /// 同じ印は新しいほうを採る。時刻が同じ時も、どの端末でも同じ結果になるように決める。
    static func merge(_ a: [ReadingMark], _ b: [ReadingMark]) -> [ReadingMark] {
        var byID: [String: ReadingMark] = [:]
        for mark in a + b {
            // 消した印は、読み書きしても同じ形になるよう、番号と時刻だけにそろえる。
            let next = mark.deleted ? ReadingMark(json: mark.json) ?? mark : mark
            if let old = byID[mark.id], !next.wins(over: old) { continue }
            byID[mark.id] = next
        }
        return byID.values.sorted { ($0.no, $0.start, $0.id) < ($1.no, $1.start, $1.id) }
    }

    private func wins(over other: ReadingMark) -> Bool {
        if edited != other.edited { return edited > other.edited }
        if deleted != other.deleted { return deleted }
        return (comment, kind, start, length) > (other.comment, other.kind, other.start, other.length)
    }

    /// 本文の中の今の場所。本文が差し替わっていたら語を探し直し、無ければ nil（一覧にだけ出す）。
    func range(in body: String) -> NSRange? {
        let ns = body as NSString
        guard length > 0, !text.isEmpty else { return nil }
        if start >= 0, start + length <= ns.length, ns.substring(with: range) == text { return range }
        let found = ns.range(of: text)
        return found.location == NSNotFound ? nil : found
    }
}

/// なぞった所を語の区切りに合わせる・その文を取り出す。
enum ReadingMarkText {
    private static func isLetter(_ s: NSString, _ i: Int) -> Bool {
        guard i >= 0, i < s.length, let scalar = Unicode.Scalar(s.character(at: i)) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    /// 語の中の文字か。アポストロフィとハイフンは、文字に挟まれている時だけ語の一部（don't・well-known）。
    private static func isWord(_ s: NSString, _ i: Int) -> Bool {
        guard i >= 0, i < s.length else { return false }
        if isLetter(s, i) { return true }
        return "'’-‐‑".utf16.contains(s.character(at: i)) && isLetter(s, i - 1) && isLetter(s, i + 1)
    }

    private static func paragraph(_ s: NSString, _ i: Int) -> NSRange {
        var lo = i, hi = i
        while lo > 0, s.character(at: lo - 1) != 10 { lo -= 1 }
        while hi < s.length, s.character(at: hi) != 10 { hi += 1 }
        return NSRange(location: lo, length: hi - lo)
    }

    /// なぞり始めと終わりの文字の場所から、語ごとの範囲を作る。段落はまたがない。語が無ければ nil。
    static func snap(from a: Int, to b: Int, in body: String) -> NSRange? {
        let s = body as NSString
        guard s.length > 0 else { return nil }
        let first = min(max(a, 0), s.length - 1)
        let p = paragraph(s, first)
        guard p.length > 0 else { return nil }
        let last = min(max(b, p.location), NSMaxRange(p) - 1)
        var lo = min(first, last), hi = max(first, last)
        while lo <= hi, !isWord(s, lo) { lo += 1 }
        while hi >= lo, !isWord(s, hi) { hi -= 1 }
        guard lo <= hi else { return nil }
        while isWord(s, lo - 1) { lo -= 1 }
        while isWord(s, hi + 1) { hi += 1 }
        return NSRange(location: lo, length: hi - lo + 1)
    }

    /// 1つの語をタップした時。空白や句読点の上なら、すぐ隣の語にする。
    static func word(at i: Int, in body: String) -> NSRange? {
        snap(from: i, to: i, in: body) ?? snap(from: i - 1, to: i - 1, in: body) ?? snap(from: i + 1, to: i + 1, in: body)
    }

    nonisolated(unsafe) private static let sentenceEnd = try? NSRegularExpression(pattern: #"[.!?]["”’')\]]*\s+(?=["“‘'(\[]?[A-Z0-9])"#)
    private static let titles: Set<String> = ["Mr", "Mrs", "Ms", "Dr", "St", "Prof", "Jr", "Sr", "vs", "No"]

    /// その範囲が入っている文（2つの文にまたがる時は両方）。
    static func sentence(around range: NSRange, in body: String) -> String {
        let s = body as NSString
        guard range.location >= 0, NSMaxRange(range) <= s.length, s.length > 0 else { return "" }
        let p = paragraph(s, min(range.location, s.length - 1))
        var lo = p.location, hi = NSMaxRange(p)
        for match in sentenceEnd?.matches(in: body, range: p) ?? [] {
            // 「Mr. Smith」「J. K. Rowling」の点は、文の終わりにしない。
            var w = match.range.location
            while w > p.location, isLetter(s, w - 1) { w -= 1 }
            let before = s.substring(with: NSRange(location: w, length: match.range.location - w))
            if s.character(at: match.range.location) == 46, titles.contains(before) || (before.count == 1 && before != "I") { continue }
            let end = NSMaxRange(match.range)
            if end <= range.location { lo = end } else if end >= NSMaxRange(range) { hi = end; break }
        }
        return s.substring(with: NSRange(location: lo, length: hi - lo)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
