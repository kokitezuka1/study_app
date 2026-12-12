import Foundation

// 秘書の画面に出すものの形（今のアプリの secretary_service.dart と同じキー・同じ読み方）。
// 形が壊れているものは nil にして出さない。

private func opt(_ raw: SecretaryObject, _ key: String) -> String {
    raw[key]?.trimmedString ?? ""
}

/// 秘書との会話の1通。
struct SecretaryMessage: Equatable, Sendable, Identifiable {
    var id: String
    var at: Date
    /// `user` / `voice` / `secretary` / `claude-code`。
    var from: String
    var text: String
    var device = ""
    /// 返事のとき、相手の id。
    var replyTo = ""
    var via = ""

    var isUser: Bool { from == "user" || from == "voice" }
    /// 声で話しかけた発言か。
    var isVoice: Bool { from == "voice" || via == "voice" }

    static let froms: Set<String> = ["user", "voice", "secretary", "claude-code"]

    init(id: String, at: Date, from: String, text: String, device: String = "", replyTo: String = "", via: String = "") {
        self.id = id
        self.at = at
        self.from = from
        self.text = text
        self.device = device
        self.replyTo = replyTo
        self.via = via
    }

    init?(json: SecretaryJSON) {
        guard let raw = json.object,
              let id = raw["id"]?.string, !id.isEmpty,
              let text = raw["text"]?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let from = raw["from"]?.string, Self.froms.contains(from),
              let at = SecretaryTime.parse(raw["at"]) else { return nil }
        func plain(_ k: String) -> String { raw[k]?.string ?? "" }
        self.init(id: id, at: at, from: from, text: text, device: plain("device"), replyTo: plain("replyTo"), via: plain("via"))
    }

    var json: SecretaryJSON {
        ["id": .string(id), "at": .string(SecretaryTime.jstISO(at)), "from": .string(from),
         "device": .string(device), "text": .string(text)]
    }
}

/// 秘書の声かけ（1件）。
struct SecretaryNote: Equatable, Sendable, Identifiable {
    var id: String
    var at: Date
    var kind = ""
    var title: String
    var body = ""
    /// info / warn / praise / alert。
    var level = "info"
    /// kind=did の声かけについている「秘書がやったこと」の id。
    var undoId = ""

    static let levels: Set<String> = ["info", "warn", "praise", "alert"]

    init(id: String, at: Date, kind: String = "", title: String, body: String = "", level: String = "info", undoId: String = "") {
        self.id = id
        self.at = at
        self.kind = kind
        self.title = title
        self.body = body
        self.level = level
        self.undoId = undoId
    }

    init?(json: SecretaryJSON) {
        guard let raw = json.object, let id = raw["id"]?.string, !id.isEmpty,
              let at = SecretaryTime.parse(raw["at"]) else { return nil }
        let title = opt(raw, "title"), body = opt(raw, "body")
        if title.isEmpty && body.isEmpty { return nil }
        let level = opt(raw, "level")
        self.init(id: id, at: at, kind: opt(raw, "kind"), title: title, body: body,
                  level: Self.levels.contains(level) ? level : "info", undoId: opt(raw, "undoId"))
    }

    var canUndo: Bool { kind == "did" && !undoId.isEmpty }
    var headline: String { title.isEmpty ? body : title }
}

/// 本人の OK が要る承認待ち（1件）。
struct SecretaryApproval: Equatable, Sendable, Identifiable {
    var id: String
    var at: Date
    var kind = ""
    var title: String
    var detail = ""
    var status = "pending"

    /// ログインの承認が有効な時間。
    static let loginWindow: TimeInterval = 5 * 60

    init(id: String, at: Date, kind: String = "", title: String, detail: String = "", status: String = "pending") {
        self.id = id
        self.at = at
        self.kind = kind
        self.title = title
        self.detail = detail
        self.status = status
    }

    init?(json: SecretaryJSON) {
        guard let raw = json.object, let id = raw["id"]?.string, !id.isEmpty,
              let at = SecretaryTime.parse(raw["at"]) else { return nil }
        let title = opt(raw, "title")
        if title.isEmpty { return nil }
        let status = opt(raw, "status")
        self.init(id: id, at: at, kind: opt(raw, "kind"), title: title, detail: opt(raw, "detail"),
                  status: status.isEmpty ? "pending" : status)
    }

    /// claude.ai から秘書の窓口へのログインの承認か。
    var isConnectorLogin: Bool { kind == "connector_login" }

    /// ログイン承認の確認コード（detail の中の4桁の数字。無ければ detail）。
    var confirmCode: String {
        let chars = Array(detail)
        var i = 0
        while i < chars.count {
            if chars[i].isASCII, chars[i].isNumber {
                var j = i
                while j < chars.count, chars[j].isASCII, chars[j].isNumber { j += 1 }
                if j - i == 4 { return String(chars[i..<j]) }
                i = j
            } else {
                i += 1
            }
        }
        return detail.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 自分が付けた OK / やめる / 元に戻す（kv `secretary:decisions`）。
struct SecretaryDecision: Equatable, Sendable {
    var id: String
    var at: Date
    /// `ok` / `no` / `undo`。
    var value: String

    init(id: String, at: Date, ok: Bool) {
        self.id = id
        self.at = at
        self.value = ok ? "ok" : "no"
    }

    static func undo(id: String, at: Date) -> SecretaryDecision {
        var d = SecretaryDecision(id: id, at: at, ok: true)
        d.value = "undo"
        return d
    }

    var ok: Bool { value == "ok" }
    var isUndo: Bool { value == "undo" }

    init?(json: SecretaryJSON) {
        guard let raw = json.object, let id = raw["id"]?.string, !id.isEmpty,
              let at = SecretaryTime.parse(raw["at"]), let decision = raw["decision"]?.string else { return nil }
        switch decision {
        case "undo": self = .undo(id: id, at: at)
        case "ok", "no": self.init(id: id, at: at, ok: decision == "ok")
        default: return nil
        }
    }

    var json: SecretaryJSON {
        ["id": .string(id), "at": .string(SecretaryTime.jstISO(at)), "decision": .string(value)]
    }
}

/// 秘書がやったこと（kv `secretary:undo`。秘書が書く、アプリは読むだけ）。
struct SecretaryUndoItem: Equatable, Sendable, Identifiable {
    var id: String
    var at: Date
    var title: String
    /// done（戻せる）/ undone / undo_failed / reverted。
    var status: String
    var kind = ""
    var day = ""
    var how = ""
    var note = ""

    var canUndo: Bool { status == "done" }

    init(id: String, at: Date, title: String, status: String, kind: String = "", day: String = "", how: String = "", note: String = "") {
        self.id = id
        self.at = at
        self.title = title
        self.status = status
        self.kind = kind
        self.day = day
        self.how = how
        self.note = note
    }

    init?(json: SecretaryJSON) {
        guard let raw = json.object, let id = raw["id"]?.string, !id.isEmpty,
              let at = SecretaryTime.parse(raw["at"]) else { return nil }
        let title = opt(raw, "title"), status = opt(raw, "status")
        if title.isEmpty || status.isEmpty { return nil }
        self.init(id: id, at: at, title: title, status: status, kind: opt(raw, "kind"),
                  day: opt(raw, "day"), how: opt(raw, "how"), note: opt(raw, "note"))
    }

    /// 種類の SF Symbol。
    var symbolName: String {
        switch kind {
        case "calendar_add": "calendar.badge.plus"
        case "calendar_edit": "calendar"
        case "calendar_remove": "calendar.badge.minus"
        case "agenda_rework": "list.bullet"
        case "card_add": "rectangle.stack"
        case "workboard_tidy": "square.grid.2x2"
        case "code_fix": "chevron.left.forwardslash.chevron.right"
        default: "sparkles"
        }
    }
}

/// 「やったこと」1件の、画面に出す状態。
enum SecretaryUndoState: Equatable, Sendable {
    /// 一覧にない（id だけ分かっている）。戻せるものとして扱う。
    case unknown, available, undoing, undone, failed, reverted, other
}

/// 送った1通の状態。
enum SecretaryDelivery: Equatable, Sendable {
    /// 端末にためていて、まだサーバーに届いていない。
    case unsent
    /// 届いた。秘書が考えている。
    case thinking
    /// 90秒たっても返事がない。
    case noReply
    case replied

    var label: String {
        switch self {
        case .unsent: "まだ届いていません（つながったら送ります）"
        case .thinking: "送信済み・考え中…"
        case .noReply: "秘書が返事をしていません（サーバーで止まっているかも）"
        case .replied: ""
        }
    }
}

/// 秘書の報告の1節。
struct SecretaryReportSection: Equatable, Sendable {
    var key: String
    var title: String
    /// `ok` / `warn` / `bad`。知らない値はそのまま。
    var level: String
    var lines: [String]

    static let titles: [String: String] = [
        "study": "勉強",
        "did": "秘書がやったことと承認待ち",
        "systems": "システムの具合",
        "claude": "Claudeの使い方",
        "tickets": "依頼票",
        "paused": "止めている・後回しにしているもの",
    ]

    var isBad: Bool { level == "bad" }
    var summary: String { lines.first ?? "" }

    init(key: String, title: String, level: String, lines: [String]) {
        self.key = key
        self.title = title
        self.level = level
        self.lines = lines
    }

    init?(json: SecretaryJSON) {
        guard let raw = json.object else { return nil }
        let key = raw["key"]?.string ?? ""
        var title = raw["title"]?.trimmedString ?? ""
        if title.isEmpty { title = Self.titles[key] ?? key }
        let rawLines = raw["lines"]?["items"] ?? raw["lines"]
        var lines: [String] = []
        for l in rawLines?.array ?? [] {
            let text: String
            switch l {
            case .string(let s): text = s
            case .number(let n): text = n == n.rounded() ? String(Int(n)) : String(n)
            case .bool(let b): text = b ? "true" : "false"
            default: continue
            }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lines.append(text) }
        }
        if title.isEmpty && lines.isEmpty { return nil }
        self.init(key: key, title: title, level: raw["level"]?.string ?? "ok", lines: lines)
    }
}

/// 秘書の報告（朝・夜）。
struct SecretaryReport: Equatable, Sendable {
    var date: String
    /// `morning` / `evening` / その他。
    var kind: String
    var at: Date?
    var sections: [SecretaryReportSection]
    var earlier: [SecretaryReport] = []

    var kindLabel: String {
        switch kind {
        case "morning": "朝"
        case "evening": "夜"
        default: ""
        }
    }

    var timeLabel: String { at.map(SecretaryTime.jstHM) ?? "" }

    /// 「夜の報告・19:27」。
    var heading: String {
        let base = kindLabel.isEmpty ? "報告" : "\(kindLabel)の報告"
        return timeLabel.isEmpty ? base : "\(base)・\(timeLabel)"
    }

    var badSections: [SecretaryReportSection] { sections.filter(\.isBad) }

    init(date: String, kind: String, at: Date?, sections: [SecretaryReportSection], earlier: [SecretaryReport] = []) {
        self.date = date
        self.kind = kind
        self.at = at
        self.sections = sections
        self.earlier = earlier
    }

    init?(json: SecretaryJSON, date: String = "", allowEarlier: Bool = true) {
        var doc = json
        if doc["sections"] == nil, let items = doc["items"], items.object != nil { doc = items }
        guard let raw = doc.object else { return nil }
        func list(_ v: SecretaryJSON?) -> [SecretaryJSON] {
            v?.array ?? v?["items"]?.array ?? []
        }
        let sections = list(raw["sections"]).compactMap(SecretaryReportSection.init(json:))
        if sections.isEmpty { return nil }
        let earlier = allowEarlier
            ? list(raw["earlier"]).compactMap { SecretaryReport(json: $0, date: date, allowEarlier: false) }
            : []
        self.init(date: raw["date"]?.string ?? date, kind: raw["kind"]?.string ?? "",
                  at: SecretaryTime.parse(raw["at"]), sections: sections, earlier: earlier)
    }
}

/// 秘書が起きているか（kv `secretary:status`）。
struct SecretaryStatus: Equatable, Sendable {
    var at: Date
    var alive = true

    init?(json: SecretaryJSON) {
        guard json.object != nil, let at = SecretaryTime.parse(json["at"]) else { return nil }
        self.at = at
        self.alive = json["alive"]?.bool != false
    }
}
