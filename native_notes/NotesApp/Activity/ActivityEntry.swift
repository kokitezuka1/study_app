import Foundation

// アプリの動きの記録（いつ・どのノートの・何ページ目に・何をしたか）。
//
// - 書いた文字・カードの中身・検索した言葉などは残さない。残すのは、時刻・ノートとページの id と題・したことの種類と数だけ。
// - 記録はこの端末の中だけ（同期しない。サーバーにも送らない）。読む命令 activity_log を受けた時だけ、答えとして返る。
// - 同じページに続けてしたことは1行にまとめる（線1本ごとには残さない）。
// - 数えて書くのは裏のキュー。書いている画面では、変わる前と後の線の並びを渡すだけ（ActivityLog.swift）。

/// したことの種類。値は、種類ごとの数（view だけは秒）。
enum ActivityKind: String, CaseIterable, Sendable {
    /// ノートを開いた回数。
    case open
    /// そのページを見ていた秒数。
    case view
    /// ペンで書いた線の数。
    case write
    /// 蛍光ペンの線の数。
    case marker
    /// 消した線の数（「元に戻す」で消えた線も入る）。
    case erase
    /// 動かした・色や太さを変えた線の数。
    case move
    /// テキストボックスを足した・直した・消した回数。
    case text
    /// 暗記付箋を足した・直した・消した回数。
    case sticker
    /// 暗記付箋をめくった回数。
    case reveal
    /// 画像を足した・動かした・消した回数。
    case image
    /// ページを足した・消した・並べ替えたなどの回数。
    case page
    /// 答えた単語カードの枚数。
    case cards
    /// そのうち、間違えた枚数。
    case missed
    /// Duet・秘書の命令の回数。
    case command

    /// 「書いた 12」のような言い方。
    func label(_ value: Int) -> String {
        switch self {
        case .open: value > 1 ? "開いた\(value)回" : "開いた"
        case .view: "見た\(Self.duration(value))"
        case .write: "書いた\(value)本"
        case .marker: "蛍光ペン\(value)本"
        case .erase: "消した\(value)本"
        case .move: "動かした\(value)本"
        case .text: "文字の箱\(value)回"
        case .sticker: "付箋\(value)回"
        case .reveal: "付箋をめくった\(value)回"
        case .image: "画像\(value)回"
        case .page: "ページの操作\(value)回"
        case .cards: "カード\(value)枚"
        case .missed: "間違い\(value)枚"
        case .command: value > 1 ? "命令\(value)回" : "命令"
        }
    }

    static func duration(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds)秒" : "\((seconds + 30) / 60)分"
    }

    /// ページに書き込む種類（「書いたページ」に数える）。
    static let writing: Set<ActivityKind> = [.write, .marker]
}

/// 誰がしたか。
enum ActivityAuthor: String, CaseIterable, Sendable {
    /// 本人。
    case me
    /// Duet・秘書の命令、解説の書き込み。
    case duet
    /// アプリの中のAI（ノートへの質問からの書き込みなど）。
    case ai

    var name: String {
        switch self {
        case .me: "本人"
        case .duet: "Duet"
        case .ai: "アプリのAI"
        }
    }
}

/// 記録の1行。
struct ActivityEntry: Equatable, Sendable {
    var start: Date
    var end: Date
    var author: ActivityAuthor = .me
    /// ノートの id（単語カードは空）。
    var note: String = ""
    var title: String = ""
    /// ページの id（分からなければ空）。
    var page: String = ""
    /// 書いた時の、1から数えたページ番号（分からなければ 0）。読む時は、ページの id から今の番号に直す。
    var number: Int = 0
    var counts: [ActivityKind: Int] = [:]
    /// 命令の名前・単語カードの束の題（決まった言葉だけ。本人が書いた文は入れない）。
    var detail: String = ""

    /// 続けてまとめてよい相手か（同じ人・同じ所）。
    func sameSpot(as other: ActivityEntry) -> Bool {
        author == other.author && note == other.note && page == other.page && detail == other.detail
            && (!page.isEmpty || number == other.number)
    }

    mutating func absorb(_ other: ActivityEntry) {
        start = min(start, other.start)
        end = max(end, other.end)
        if !other.title.isEmpty { title = other.title }
        if other.number > 0 { number = other.number }
        for (kind, value) in other.counts { counts[kind, default: 0] += value }
    }

    /// 「書いた12本・蛍光ペン3本」（種類の決まった順）。
    func summary(_ kinds: Set<ActivityKind>? = nil) -> String {
        ActivityKind.allCases.compactMap { kind in
            guard let value = counts[kind], value > 0, kinds?.contains(kind) ?? true else { return nil }
            return kind.label(value)
        }.joined(separator: "・")
    }

    // MARK: 文字の1行（タブ区切り）

    /// 始まりと終わり（1970年からの秒）・時刻（人が読む用）・誰・したこと・ノート・ページ・番号・題・くわしく。
    var line: String {
        let done = ActivityKind.allCases.compactMap { kind in counts[kind].map { "\(kind.rawValue)=\($0)" } }.joined(separator: ",")
        return [
            String(Int(start.timeIntervalSince1970)), String(Int(end.timeIntervalSince1970)),
            SecretaryTime.jstHM(start), author.rawValue, done,
            Self.clean(note), Self.clean(page), String(number), Self.clean(title), Self.clean(detail),
        ].joined(separator: "\t")
    }

    init(start: Date, end: Date? = nil, author: ActivityAuthor = .me, note: String = "", title: String = "",
         page: String = "", number: Int = 0, counts: [ActivityKind: Int] = [:], detail: String = "") {
        self.start = start
        self.end = end ?? start
        self.author = author
        self.note = note
        self.title = title
        self.page = page
        self.number = number
        self.counts = counts
        self.detail = detail
    }

    /// 文字の1行から読む。読めない行・知らない種類は飛ばす（新しい版が書いた行を、古い版で開いた時など）。
    init?(line: Substring) {
        let f = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard f.count >= 10, let start = Int(f[0]), let end = Int(f[1]), let author = ActivityAuthor(rawValue: String(f[3])) else { return nil }
        var counts: [ActivityKind: Int] = [:]
        for pair in f[4].split(separator: ",") {
            let kv = pair.split(separator: "=")
            if kv.count == 2, let kind = ActivityKind(rawValue: String(kv[0])), let value = Int(kv[1]) { counts[kind] = value }
        }
        self.init(start: Date(timeIntervalSince1970: TimeInterval(start)), end: Date(timeIntervalSince1970: TimeInterval(max(start, end))),
                  author: author, note: String(f[5]), title: String(f[8]), page: String(f[6]), number: Int(f[7]) ?? 0,
                  counts: counts, detail: String(f[9]))
    }

    /// 1行に収める（タブ・改行を空白に、長すぎる題は切る）。
    private static func clean(_ text: String) -> String {
        String(text.map { $0.isNewline || $0 == "\t" ? " " : $0 }.prefix(80))
    }
}
