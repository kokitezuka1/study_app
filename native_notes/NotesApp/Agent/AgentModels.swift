import Foundation

// アプリの中で実際に操作をする「エージェント」の、データの形と決まり（画面・通信を含まない部分）。
//
// エージェントは、秘書の命令の表（SecretaryActionRegistry）をそのまま道具として使う。
// 命令の一覧は表から毎回読み直すので、表に命令が増えれば、エージェントもそのまま使えるようになる。

// MARK: - 権限のモード

/// エージェントにどこまで任せるか（設定に保存）。
enum AgentPermissionMode: String, CaseIterable, Sendable {
    /// 読むだけ（データは変えない）。
    case readOnly
    /// 変える命令は1つずつ確認する（既定）。
    case confirmEach
    /// 消す系でない変更は自動で。消す系・戻せない変更は確認する。
    case auto
    /// すべて自動で。消す系・戻せない変更は、依頼ごとに1回だけ警告する。
    case full

    var label: String {
        switch self {
        case .readOnly: "読むだけ"
        case .confirmEach: "1つずつ確認"
        case .auto: "任せる"
        case .full: "全部任せる"
        }
    }

    var symbolName: String {
        switch self {
        case .readOnly: "eye"
        case .confirmEach: "hand.raised"
        case .auto: "wand.and.stars"
        case .full: "bolt"
        }
    }

    /// 設定の画面に出す説明。
    var explanation: String {
        switch self {
        case .readOnly:
            "ノートを読んで答えるだけで、何も変えません。"
        case .confirmEach:
            "ノートを変える操作は、1つずつ「実行」を押してから動きます。"
        case .auto:
            "ノートを変える操作は自動で進めます。消す操作と、元に戻せない操作だけは確認します。"
        case .full:
            "消す操作も含めて、すべて自動で進めます。消す操作が入るときは、依頼ごとに1回だけ警告します。"
        }
    }
}

/// エージェントの設定（UserDefaults）。
enum AgentSettings {
    static let modeKey = "notes.agent.permissionMode"
    static let defaultMode: AgentPermissionMode = .confirmEach

    static func mode(defaults: UserDefaults = .standard) -> AgentPermissionMode {
        defaults.string(forKey: modeKey).flatMap(AgentPermissionMode.init(rawValue:)) ?? defaultMode
    }

    static func setMode(_ mode: AgentPermissionMode, defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: modeKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static let didChange = Notification.Name("AgentSettingsDidChange")
}

// MARK: - 実行してよいかの判断

/// データを変える命令1つについての判断。
enum AgentDecision: Equatable, Sendable {
    /// そのまま実行する。
    case run
    /// 本人に「実行 / やめる」を聞く。
    case confirm
    /// この依頼で初めての消す系（全部任せる）。1回だけ警告して、了解なら以後は聞かない。
    case warnOnce
    /// 実行しない（理由）。
    case refuse(String)
}

enum AgentPolicy {
    /// 命令1つを、今のモードでどう扱うか。
    /// - Parameters:
    ///   - undoable: 実行前の控えを取れる（履歴から戻せる）か。
    ///   - warnedThisRun: この依頼の中で、全部任せるの警告をもう了解したか。
    nonisolated static func decide(mode: AgentPermissionMode, readOnly: Bool, destructive: Bool,
                                   undoable: Bool, warnedThisRun: Bool) -> AgentDecision {
        if readOnly { return .run }
        let risky = destructive || !undoable
        switch mode {
        case .readOnly:
            return .refuse("「読むだけ」のモードなので、ノートは変えません")
        case .confirmEach:
            return .confirm
        case .auto:
            return risky ? .confirm : .run
        case .full:
            return risky && !warnedThisRun ? .warnOnce : .run
        }
    }
}

// MARK: - AI の返事

/// AI が使いたい命令1つ。
struct AgentActionCall: Equatable, Sendable {
    var name: String
    var args: SecretaryObject
}

/// AI の返事1回分（`{"say":…, "actions":[…], "done":…}`）。
struct AgentReply: Equatable, Sendable {
    /// 本人に見せる文。
    var say: String
    var actions: [AgentActionCall]
    /// これで終わりか（false なら、命令の結果を見てもう一度考える）。
    var done: Bool
    /// 返事の中に JSON が見つかったか（見つからなければ、文をそのまま say にする）。
    var structured: Bool
}

// MARK: - 会話の記録（AI に渡す分）

/// AI に渡す会話の1行。
struct AgentTurn: Equatable, Sendable {
    enum Role: String, Sendable {
        case user
        case assistant
        case results
    }

    var role: Role
    var text: String
}

// MARK: - 画面に出す行

/// 確認の行の状態。
enum AgentConfirmState: Equatable, Sendable {
    case waiting
    case approved
    case declined
}

/// 実行した命令1つ（画面の小さな行）。
struct AgentStepInfo: Equatable, Sendable {
    var name: String
    var title: String
    /// 何が変わったか（計画の説明）。
    var detail: String
    /// 結果の1行。
    var result: String
    var ok: Bool
    var readOnly: Bool
    var destructive: Bool
    /// 履歴の id（戻せる変更のとき）。
    var historyID: String?
}

/// 確認を待っている命令（画面の「実行 / やめる」の行）。
struct AgentConfirmInfo: Equatable, Sendable {
    var name: String
    var title: String
    var detail: String
    var destructive: Bool
    var undoable: Bool
    /// 全部任せるの、1回だけの警告か。
    var isWarning: Bool
    var state: AgentConfirmState
}

/// 画面の会話の1行。
struct AgentItem: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case user(String)
        case assistant(String)
        case step(AgentStepInfo)
        case confirm(AgentConfirmInfo)
        case notice(String, isError: Bool)
    }

    var id: String
    var kind: Kind
}

// MARK: - 命令の見た目

enum AgentSymbols {
    /// 命令の名前と印から、行に出す SF Symbol を決める（命令の表が増えても、名前の頭で大まかに選ぶ）。
    nonisolated static func symbol(for name: String, readOnly: Bool, destructive: Bool) -> String {
        if destructive { return "trash" }
        let n = name.lowercased()
        let table: [(String, String)] = [
            ("outline", "list.bullet.indent"),
            ("toc", "list.bullet.indent"),
            ("text", "character.textbox"),
            ("sticker", "note.text"),
            ("page", "doc.on.doc"),
            ("card", "rectangle.on.rectangle.angled"),
            ("deck", "rectangle.on.rectangle.angled"),
            ("agenda", "calendar"),
            ("event", "calendar"),
            ("assignment", "checklist"),
            ("task", "checklist"),
            ("todo", "checklist"),
            ("goal", "flag"),
            ("folder", "folder"),
            ("search", "magnifyingglass"),
            ("note", "doc.text"),
        ]
        if readOnly {
            if n.contains("search") || n.contains("find") { return "magnifyingglass" }
            return "eye"
        }
        for (key, symbol) in table where n.contains(key) { return symbol }
        return "gearshape"
    }
}
