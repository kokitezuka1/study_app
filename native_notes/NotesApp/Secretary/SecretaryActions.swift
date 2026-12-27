import CoreGraphics
import Foundation

// 秘書がアプリの中を操作するための「命令の口」（今のアプリの secretary_actions.dart と同じ決まり）。
//
// 命令は「定義」（名前・説明・引数の型・読むだけか・端末の指定が要るか）と「実行のしかた」（handler）に分けてある。
// 定義は一覧（`secretary:appActions`）として秘書に渡る。通り道や置き場所を替えても、定義はそのまま使える。
// データを変える命令は、設定「確認なしで実行」が入なら控えを取ってすぐ動き、切なら秘書の画面のカードで本人が「実行」を押してから動く
// （決まりは SecretaryAutoRun.swift）。

/// 命令を実行できなかった理由（日本語1行）。
struct SecretaryActionError: Error, Equatable, LocalizedError {
    var message: String
    /// 途中まで変えてから止まったとき（まとめて実行の途中の失敗など）、戻すための控えの token。
    var snapshotToken: String?
    /// 失敗の結果に添える中身（どの手順で止まったかなど）。
    var data: SecretaryObject?
    init(_ message: String, snapshotToken: String? = nil, data: SecretaryObject? = nil) {
        self.message = message
        self.snapshotToken = snapshotToken
        self.data = data
    }
    var errorDescription: String? { message }
}

/// 命令の結果（`summary` は日本語1行、`data` は読んだ中身や作ったものの id）。
struct SecretaryActionOutcome: Sendable, Equatable {
    var summary: String
    var data: SecretaryObject?
    /// 命令が自分で控えを書いたとき（まとめて実行）の token。受け口はこれを「戻す命令」にする。
    var snapshotToken: String?

    init(_ summary: String, data: SecretaryObject? = nil, snapshotToken: String? = nil) {
        self.summary = summary
        self.data = data
        self.snapshotToken = snapshotToken
    }
}

/// 命令の下ごしらえ。引数を確かめ、触るものの控えの対象（capture）と、確認のカードの説明を決める。
/// 実行（run）は、本人が確かめて控えを取ったあとに呼ばれる。
struct SecretaryActionPlan {
    /// 触るものの記述（`["t": "doc", "id": ...]` など）。実行前の中身を控えに取る。
    var capture: [SecretaryObject]
    /// 確認のカードに出す、何が変わるかの説明（日本語）。
    var detail: String
    /// 控えの当て方（nil は書いた順。"reverse" は逆順＝手順を後ろから戻す、"forward" は書いた順と明示）。
    var snapshotOrder: String?
    var run: @MainActor () async throws -> SecretaryActionOutcome

    init(capture: [SecretaryObject] = [], detail: String = "", snapshotOrder: String? = nil,
         run: @escaping @MainActor () async throws -> SecretaryActionOutcome) {
        self.capture = capture
        self.detail = detail
        self.snapshotOrder = snapshotOrder
        self.run = run
    }

    /// 読むだけの命令。
    static func read(_ outcome: SecretaryActionOutcome) -> SecretaryActionPlan {
        SecretaryActionPlan { outcome }
    }
}

/// 引数1つの型。
struct SecretaryArgSpec: Equatable, Sendable {
    /// string / integer / number / boolean / array / object / any
    var type: String
    var description: String
    var required = false
    var values: [String]?

    static func string(_ d: String, required: Bool = false, values: [String]? = nil) -> SecretaryArgSpec {
        SecretaryArgSpec(type: "string", description: d, required: required, values: values)
    }
    static func integer(_ d: String, required: Bool = false) -> SecretaryArgSpec {
        SecretaryArgSpec(type: "integer", description: d, required: required)
    }
    static func number(_ d: String, required: Bool = false) -> SecretaryArgSpec {
        SecretaryArgSpec(type: "number", description: d, required: required)
    }
    static func boolean(_ d: String, required: Bool = false) -> SecretaryArgSpec {
        SecretaryArgSpec(type: "boolean", description: d, required: required)
    }
    static func any(_ d: String, required: Bool = false) -> SecretaryArgSpec {
        SecretaryArgSpec(type: "any", description: d, required: required)
    }
    static func array(_ d: String, required: Bool = false) -> SecretaryArgSpec {
        SecretaryArgSpec(type: "array", description: d, required: required)
    }
    static func object(_ d: String, required: Bool = false) -> SecretaryArgSpec {
        SecretaryArgSpec(type: "object", description: d, required: required)
    }

    var json: SecretaryJSON {
        var o: SecretaryObject = ["type": .string(type), "description": .string(description)]
        if required { o["required"] = .bool(true) }
        if let values { o["enum"] = .array(values.map { .string($0) }) }
        return .object(o)
    }
}

/// 命令の定義（宣言だけ。実行のしかたは別の表）。
struct SecretaryActionDefinition: Sendable {
    var name: String
    /// 日本語1行の説明（秘書の頭脳に渡る）。
    var description: String
    var args: [String: SecretaryArgSpec]
    /// 読むだけ（控えなし・データを変えない・確認なしで動く）。
    var readOnly = false
    /// 端末ごとのもの（画面を開くなど）。`device` の指定が要る。
    var needsDevice = false
    /// 確認のカードの題（日本語。「ノートの題を変える」など）。省略なら description。
    var confirmTitle: String?
    /// 消す・ゴミ箱へ入れるなど、取り消しに気をつけたい命令（カードを出す時は「実行」を赤くし、もう一度たずねる）。
    var destructive = false
    /// 出されてからこの秒数を過ぎたら動かさない（その場で見るためのもの。後でアプリを開いた時に急に動き出さないように）。
    var staleAfter: TimeInterval?

    /// 本人の確認が要るか（データを変える命令はすべて）。
    var needsConfirmation: Bool { !readOnly }

    var catalogJSON: SecretaryJSON {
        .object([
            "name": .string(name),
            "description": .string(description),
            "args": .object(args.mapValues(\.json)),
            "readOnly": .bool(readOnly),
            "needsDevice": .bool(needsDevice),
            "destructive": .bool(destructive),
        ])
    }

    /// 引数の型・必須・選択肢を確かめる（だめなら理由の例外）。
    func validate(_ args: SecretaryObject) throws {
        try Self.validate(schema: self.args, args)
    }

    static func validate(schema: [String: SecretaryArgSpec], _ args: SecretaryObject) throws {
        for (name, spec) in schema.sorted(by: { $0.key < $1.key }) {
            guard let v = args[name], !v.isNull else {
                if spec.required { throw SecretaryActionError("引数「\(name)」が必要です") }
                continue
            }
            let ok: Bool
            switch spec.type {
            case "string": ok = v.string != nil && (!spec.required || !(v.string ?? "").isEmpty)
            case "integer": ok = v.integer != nil
            case "number": ok = v.number != nil
            case "boolean": ok = v.bool != nil
            case "array": ok = v.array != nil
            case "object": ok = v.object != nil
            default: ok = true
            }
            if !ok {
                let got = v.string?.isEmpty == true ? "空です" : "受け取った型: \(v.typeName)"
                throw SecretaryActionError("引数「\(name)」の型が違います（\(spec.type) が必要。\(got)）")
            }
            if let values = spec.values, let s = v.string, !values.contains(s) {
                throw SecretaryActionError("引数「\(name)」は \(values.joined(separator: " / ")) のどれかにしてください")
            }
        }
    }
}

/// 命令1回の実行の文脈。
@MainActor
final class SecretaryActionContext {
    let repo: SecretaryNoteRepository
    let cmdID: String
    let now: Date
    let center: SecretaryActionCenter?
    /// ノートのほかに触るもの（フォルダ・単語カード・予定・画像の置き場所など）。
    let resources: SecretaryResources
    /// 途中の知らせの宛先（命令の id。まとめて実行の手順も、もとの命令の知らせにする）。
    let progressKey: String
    /// 途中の知らせを受ける口（受け口が center でないとき。エージェントなど）。
    var onProgress: (@MainActor (String, Int?, Int?) -> Void)?
    private var serial = 0

    init(repo: SecretaryNoteRepository, cmdID: String, now: Date, center: SecretaryActionCenter?,
         resources: SecretaryResources? = nil, progressKey: String? = nil) {
        self.repo = repo
        self.cmdID = cmdID
        self.now = now
        self.center = center
        self.resources = resources ?? center?.resources ?? SecretaryResources.current
        self.progressKey = progressKey ?? cmdID
    }

    /// 長い命令の途中の知らせ（「PDFを読んでいます 12/300」など）。秘書の画面の上と、結果の running に出る。
    func progress(_ message: String, done: Int? = nil, total: Int? = nil) {
        onProgress?(message, done, total)
        center?.reportProgress(progressKey, message: message, done: done, total: total)
    }

    /// 新しく作るものの id（`<命令id>-<連番>`）。同じ命令を2回実行しても同じ id になる。
    func newID() -> String {
        serial += 1
        return "\(cmdID)-\(serial)"
    }

    /// ノート（無ければ「見つかりません」）。
    func doc(_ id: String?) throws -> StudyDocument {
        guard let id, !id.isEmpty else { throw SecretaryActionError("ノートの id が必要です") }
        guard let d = repo.note(id: id) else { throw SecretaryActionError("ノートが見つかりません: \(id)") }
        return d
    }

    /// ノートを書き換えて保存する（今のアプリの editDocument と同じく更新日を進める）。
    func edit(_ id: String, _ change: (inout StudyDocument) throws -> Void) throws {
        var d = try doc(id)
        try change(&d)
        d.updatedAt = now
        try repo.save(d)
    }
}

typealias SecretaryActionHandler = @MainActor (SecretaryActionContext, SecretaryObject) async throws -> SecretaryActionPlan

/// 命令の表（定義と実行のしかた）。定義だけ・実行だけを差し替えられる。
struct SecretaryActionRegistry {
    var definitions: [SecretaryActionDefinition]
    var handlers: [String: SecretaryActionHandler]

    func definition(_ name: String) -> SecretaryActionDefinition? {
        definitions.first { $0.name == name }
    }

    /// 一覧（`secretary:appActions` の中身）。`version` は一覧の指紋。
    func catalog(now: Date) -> SecretaryJSON {
        let list = SecretaryJSON.array(definitions.map(\.catalogJSON))
        return .object([
            "version": .string(list.fingerprint),
            "updated": .string(SecretaryTime.jstISO(now)),
            "actions": list,
        ])
    }

    /// このアプリで動く命令の表。
    @MainActor
    static func standard() -> SecretaryActionRegistry {
        var registry = SecretaryActionRegistry(definitions: SecretaryStandardActions.definitions,
                                               handlers: SecretaryStandardActions.handlers())
        registry.add(SecretaryReadActions.definitions, SecretaryReadActions.handlers())
        registry.add(SecretaryMoreActions.definitions, SecretaryMoreActions.handlers())
        registry.add(SecretaryCardActions.definitions, SecretaryCardActions.handlers())
        registry.add(SecretaryAgendaActions.definitions, SecretaryAgendaActions.handlers())
        registry.add(SecretaryPDFTocActions.definitions, SecretaryPDFTocActions.handlers())
        registry.add(SecretaryPageImageActions.definitions, SecretaryPageImageActions.handlers(.app))
        registry.add(SecretaryExplainActions.definitions, SecretaryExplainActions.handlers(.app))
        SecretarySyncAction.install(into: &registry)
        SecretaryLookupActions.install(into: &registry)
        // まとめて実行は、ほかの命令がそろってから足す（中で使う表を持つため）。
        SecretaryBatchAction.install(into: &registry)
        return registry
    }

    /// 命令を足す（同じ名前があれば置き換える）。
    mutating func add(_ defs: [SecretaryActionDefinition], _ table: [String: SecretaryActionHandler]) {
        for def in defs {
            definitions.removeAll { $0.name == def.name }
            definitions.append(def)
        }
        for (name, handler) in table { handlers[name] = handler }
    }
}

// MARK: - 引数の読み取り

extension Dictionary where Key == String, Value == SecretaryJSON {
    func secString(_ k: String) -> String? { self[k]?.string }
    func secInt(_ k: String) -> Int? { self[k]?.number.map { Int($0) } }
    func secNumber(_ k: String) -> Double? { self[k]?.number }
    func secBool(_ k: String) -> Bool? { self[k]?.bool }
}
