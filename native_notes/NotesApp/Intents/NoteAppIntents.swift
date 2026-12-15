import AppIntents
import Foundation

// ショートカット・Siri・Apple Intelligence から、このアプリのノートを読んだり書いたりする口（App Intents）。
// 書く命令は ExternalActionRunner を通るので、設定「外からの書き込み」と「外からの変更」の記録・元に戻すが効く。

// MARK: - ノート（AppEntity）

struct NoteEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { TypeDisplayRepresentation(name: "ノート") }
    static var defaultQuery: NoteEntityQuery { NoteEntityQuery() }

    var id: String

    @Property(title: "題")
    var title: String

    @Property(title: "教科")
    var subject: String

    @Property(title: "フォルダ")
    var folder: String

    @Property(title: "更新日")
    var updated: Date

    init(id: String, title: String, subject: String, folder: String, updated: Date) {
        self.id = id
        self.title = title
        self.subject = subject
        self.folder = folder
        self.updated = updated
    }

    init(summary: ExternalNoteSummary) {
        self.init(id: summary.id, title: summary.title, subject: summary.subject, folder: summary.folder,
                  updated: summary.updated)
    }

    var displayRepresentation: DisplayRepresentation {
        let place = [subject, folder].filter { !$0.isEmpty }.joined(separator: "・")
        if place.isEmpty { return DisplayRepresentation(title: "\(title)") }
        return DisplayRepresentation(title: "\(title)", subtitle: "\(place)")
    }
}

/// ノートを id・題で探す（ショートカットの「ノート」の選び方）。ゴミ箱のノートは出さない。
struct NoteEntityQuery: EntityStringQuery {
    init() {}

    func entities(for identifiers: [String]) async throws -> [NoteEntity] {
        let rows = await ExternalNoteCatalog.summaries(ids: identifiers)
        return rows.map { NoteEntity(summary: $0) }
    }

    func entities(matching string: String) async throws -> [NoteEntity] {
        let rows = await ExternalNoteCatalog.matching(string)
        return rows.map { NoteEntity(summary: $0) }
    }

    func suggestedEntities() async throws -> [NoteEntity] {
        let rows = await ExternalNoteCatalog.recent()
        return rows.map { NoteEntity(summary: $0) }
    }
}

// MARK: - 共通の道具

/// ショートカットに見せるエラー（日本語1行）。
struct ExternalIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: message) }
}

@MainActor
enum ExternalIntentSupport {
    nonisolated static func dialog(_ text: String) -> IntentDialog { "\(text)" }

    nonisolated static func message(_ error: Error) -> String {
        if let e = error as? ExternalIntentError { return e.message }
        if let e = error as? LocalizedError, let d = e.errorDescription { return d }
        return "\(error)"
    }

    /// 命令を1つ動かす（要るなら Siri・ショートカットの確認を出す）。
    /// - Parameter prompt: 確認の文を差し替えるとき（いくつかの命令をまとめて確かめるときなど）。
    static func perform<I: AppIntent>(_ intent: I, name: String, args: SecretaryObject,
                                      prompt: String? = nil) async throws -> ExternalActionResult {
        let runner = ExternalActionRunner.shared
        let prepared: ExternalPreparedAction
        do {
            prepared = try await runner.prepare(name: name, args: args, source: .shortcuts)
        } catch {
            throw ExternalIntentError(message(error))
        }
        if let request = prepared.confirmation {
            // やめたときは、App Intents の取り消しのまま投げ直す（ショートカットは止まる）。
            try await intent.requestConfirmation(result: .result(dialog: dialog(prompt ?? request.prompt)))
        }
        do {
            return try await runner.commit(prepared)
        } catch {
            throw ExternalIntentError(message(error))
        }
    }

    /// 候補の名前のうち、命令の表にある最初のもの。
    static func firstAvailable(_ names: [String]) -> SecretaryActionDefinition? {
        let runner = ExternalActionRunner.shared
        for name in names {
            if let def = runner.definition(name) { return def }
        }
        return nil
    }

    /// 命令の引数の名前のうち、候補にある最初のもの（別の担当が足した命令の引数名に合わせるため）。
    nonisolated static func argName(_ def: SecretaryActionDefinition, _ candidates: [String]) -> String? {
        candidates.first { def.args[$0] != nil }
    }

    /// ロックしていない、ゴミ箱でないノート。
    static func readableNote(_ id: String) throws -> StudyDocument {
        let repo = ExternalAccess.repository()
        guard let doc = repo.note(id: id), !ExternalNoteCatalog.isTrashed(doc) else {
            throw ExternalIntentError("ノートが見つかりません")
        }
        if NoteLock.shared.isLocked(id) { throw ExternalIntentError("ロックしたノートは、外から読めません") }
        return doc
    }
}

// MARK: - 命令をそのまま（エージェント・ショートカット向け）

struct RunNoteActionIntent: AppIntent {
    static var title: LocalizedStringResource { "ノートの命令を実行" }
    static var description: IntentDescription {
        IntentDescription("秘書と同じ命令（notes_list・note_read・note_create・text_add など）を名前と JSON の引数で動かします。結果の1行目は説明、2行目からは JSON です。命令の一覧は「ノートの命令の一覧」で読めます。")
    }

    @Parameter(title: "命令の名前")
    var action: String

    @Parameter(title: "引数（JSON）", description: "例: {\"note\":\"ノートの id\",\"text\":\"足す文字\"}")
    var arguments: String?

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let args: SecretaryObject
        do {
            args = try ExternalActionRunner.parseArgs(arguments)
        } catch {
            throw ExternalIntentError(ExternalIntentSupport.message(error))
        }
        let result = try await ExternalIntentSupport.perform(self, name: action, args: args)
        return .result(value: result.text, dialog: ExternalIntentSupport.dialog(result.summary))
    }
}

/// 命令の一覧（名前・説明・引数・読むだけか）を JSON で返す。
struct ListNoteActionsIntent: AppIntent {
    static var title: LocalizedStringResource { "ノートの命令の一覧" }
    static var description: IntentDescription {
        IntentDescription("「ノートの命令を実行」で使える命令の一覧を JSON で返します。")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let registry = ExternalActionRunner.shared.makeRegistry()
        let usable = registry.definitions.filter { !$0.needsDevice && !ExternalActionRunner.blockedNames.contains($0.name) }
        let json = SecretaryJSON.array(usable.map(\.catalogJSON))
        return .result(value: String(decoding: json.canonicalData, as: UTF8.self))
    }
}

// MARK: - よく使う口

struct OpenNoteIntent: AppIntent {
    static var title: LocalizedStringResource { "ノートを開く" }
    static var description: IntentDescription { IntentDescription("ノートをアプリで開きます（ページの番号を指定できます）。") }
    static var openAppWhenRun: Bool { true }

    @Parameter(title: "ノート")
    var note: NoteEntity

    @Parameter(title: "ページ", description: "1から数えたページ番号")
    var page: Int?

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        ExternalOpenRouter.shared.open(noteID: note.id, pageIndex: page.map { max($0 - 1, 0) })
        return .result()
    }
}

struct CreateNoteIntent: AppIntent {
    static var title: LocalizedStringResource { "ノートを作る" }
    static var description: IntentDescription { IntentDescription("白紙1ページのノートを作ります。文字を渡すと、1ページ目に書きます。") }

    @Parameter(title: "題")
    var noteTitle: String

    @Parameter(title: "文字", description: "1ページ目に書く文字（省略可）")
    var text: String?

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<NoteEntity> & ProvidesDialog {
        let body = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var prompt: String?
        if !body.isEmpty {
            prompt = "ノート「\(noteTitle)」を作り、1ページ目に「\(String(body.prefix(60)))」を書きます。実行しますか？"
        }
        let created = try await ExternalIntentSupport.perform(self, name: "note_create",
                                                              args: ["title": .string(noteTitle)], prompt: prompt)
        guard let id = created.data?["id"]?.string else { throw ExternalIntentError("作ったノートの id がわかりません") }
        var summary = created.summary
        if !body.isEmpty {
            // 確認はノートを作るときにまとめて済ませたので、ここでは聞き直さない。
            let runner = ExternalActionRunner.shared
            do {
                let prepared = try await runner.prepare(name: "text_add", args: ["note": .string(id), "text": .string(body)],
                                                        source: .shortcuts)
                let added = try await runner.commit(prepared)
                summary += "。" + added.summary
            } catch {
                summary += "。文字は書けませんでした（\(ExternalIntentSupport.message(error))）"
            }
        }
        let entity = ExternalNoteCatalog.summaries(ids: [id]).first.map { NoteEntity(summary: $0) }
            ?? NoteEntity(id: id, title: noteTitle, subject: "", folder: "", updated: Date())
        return .result(value: entity, dialog: ExternalIntentSupport.dialog(summary))
    }
}

struct AddTextToNoteIntent: AppIntent {
    static var title: LocalizedStringResource { "ノートに文字を足す" }
    static var description: IntentDescription { IntentDescription("ノートのページに、テキストボックスで文字を足します（ページを省略すると1ページ目）。") }

    @Parameter(title: "ノート")
    var note: NoteEntity

    @Parameter(title: "文字")
    var text: String

    @Parameter(title: "ページ", description: "1から数えたページ番号（省略は1ページ目）")
    var page: Int?

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: SecretaryObject = ["note": .string(note.id), "text": .string(text)]
        if let page { args["page"] = .number(Double(page)) }
        let result = try await ExternalIntentSupport.perform(self, name: "text_add", args: args)
        return .result(value: result.summary, dialog: ExternalIntentSupport.dialog(result.summary))
    }
}

struct SearchNotesIntent: AppIntent {
    static var title: LocalizedStringResource { "ノートを探す" }
    static var description: IntentDescription { IntentDescription("ノートの題と中身（テキスト・手書きの読み取り・抽出した文字）から探し、当たった所の前後を返します。") }

    @Parameter(title: "探す語")
    var query: String

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let notes = ExternalAccess.repository().allNotes()
        let hits = ExternalNoteCatalog.search(query, in: notes, locked: ExternalNoteCatalog.lockedIDs(in: notes))
        let text = ExternalNoteCatalog.format(hits, query: query)
        let spoken = hits.isEmpty ? text : "「\(query)」は \(hits.count) 件見つかりました"
        return .result(value: text, dialog: ExternalIntentSupport.dialog(spoken))
    }
}

struct GetNoteTextIntent: AppIntent {
    static var title: LocalizedStringResource { "ノートの文字を読む" }
    static var description: IntentDescription { IntentDescription("ノートの文字（テキストボックス・手書きの読み取り・抽出した文字）を返します。ロックしたノートは読めません。") }

    @Parameter(title: "ノート")
    var note: NoteEntity

    @Parameter(title: "ページ", description: "1から数えたページ番号（省略はすべて）")
    var page: Int?

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let doc = try ExternalIntentSupport.readableNote(note.id)
        let text = ExternalNoteCatalog.text(of: doc, page: page)
        return .result(value: text.isEmpty ? "（文字はありません）" : text)
    }
}

struct AddCardIntent: AppIntent {
    static var title: LocalizedStringResource { "単語カードを足す" }
    static var description: IntentDescription { IntentDescription("単語帳にカード（表・裏）を足します。") }

    @Parameter(title: "表")
    var front: String

    @Parameter(title: "裏")
    var back: String

    @Parameter(title: "束", description: "束の id か名前（省略可）")
    var deck: String?

    init() {}

    static let actionNames: [String] = ["card_add", "card_create", "cards_add", "flashcard_add"]

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let def = ExternalIntentSupport.firstAvailable(Self.actionNames) else {
            throw ExternalIntentError("このアプリでは、まだ外から単語カードを足せません")
        }
        var args: SecretaryObject = [:]
        args[ExternalIntentSupport.argName(def, ["front", "question", "q", "term"]) ?? "front"] = .string(front)
        args[ExternalIntentSupport.argName(def, ["back", "answer", "a", "meaning"]) ?? "back"] = .string(back)
        if let deck, !deck.trimmingCharacters(in: .whitespaces).isEmpty {
            args[ExternalIntentSupport.argName(def, ["deck", "deckId", "deck_id", "deckName"]) ?? "deck"] = .string(deck)
        }
        let result = try await ExternalIntentSupport.perform(self, name: def.name, args: args)
        return .result(value: result.summary, dialog: ExternalIntentSupport.dialog(result.summary))
    }
}

struct AddAgendaIntent: AppIntent {
    static var title: LocalizedStringResource { "予定を足す" }
    static var description: IntentDescription { IntentDescription("学習マネージャーの予定に、題と期限を足します。") }

    @Parameter(title: "題")
    var itemTitle: String

    @Parameter(title: "期限")
    var due: Date

    init() {}

    static let actionNames: [String] = ["agenda_add", "agenda_create", "agenda_item_add", "task_add", "todo_add"]

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let def = ExternalIntentSupport.firstAvailable(Self.actionNames) else {
            throw ExternalIntentError("このアプリでは、まだ外から予定を足せません")
        }
        var args: SecretaryObject = [:]
        args[ExternalIntentSupport.argName(def, ["title", "name", "text"]) ?? "title"] = .string(itemTitle)
        args[ExternalIntentSupport.argName(def, ["due", "date", "dueDate", "deadline", "day"]) ?? "due"] =
            .string(SecretaryTime.jstDate(due))
        let result = try await ExternalIntentSupport.perform(self, name: def.name, args: args)
        return .result(value: result.summary, dialog: ExternalIntentSupport.dialog(result.summary))
    }
}

// MARK: - 今日の復習

/// アプリを開いて、今日の復習をすぐ始める（ホームの「今日の復習を始める」と同じ。Cards/TodayReviewStart.swift）。
/// 読むだけで何も書き換えないので、外からの書き込みの確認は通さない。
struct StartTodayReviewIntent: AppIntent {
    static var title: LocalizedStringResource { "今日の復習を始める" }
    static var description: IntentDescription {
        IntentDescription("アプリを開いて、今日の復習（期限の来た暗記マーカーと単語帳のカード）をすぐ始めます。")
    }
    static var openAppWhenRun: Bool { true }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        TodayReviewLauncher.startWhenReady()
        return .result()
    }
}

// MARK: - Siri・Spotlight の言い方

struct PrintNoteShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CreateNoteIntent(), phrases: [
            "\(.applicationName)でノートを作る",
            "\(.applicationName)に新しいノート",
        ], shortTitle: "ノートを作る", systemImageName: "square.and.pencil")
        AppShortcut(intent: AddTextToNoteIntent(), phrases: [
            "\(.applicationName)の\(\.$note)に書く",
            "\(.applicationName)のノートに文字を足す",
        ], shortTitle: "ノートに文字を足す", systemImageName: "text.badge.plus")
        AppShortcut(intent: OpenNoteIntent(), phrases: [
            "\(.applicationName)で\(\.$note)を開く",
            "\(.applicationName)でノートを開く",
        ], shortTitle: "ノートを開く", systemImageName: "book")
        AppShortcut(intent: SearchNotesIntent(), phrases: [
            "\(.applicationName)でノートを探す",
            "\(.applicationName)で検索",
        ], shortTitle: "ノートを探す", systemImageName: "magnifyingglass")
        AppShortcut(intent: GetNoteTextIntent(), phrases: [
            "\(.applicationName)で\(\.$note)を読む",
            "\(.applicationName)のノートを読む",
        ], shortTitle: "ノートを読む", systemImageName: "doc.text")
        AppShortcut(intent: AddCardIntent(), phrases: [
            "\(.applicationName)に単語カードを足す",
        ], shortTitle: "単語カードを足す", systemImageName: "rectangle.on.rectangle")
        AppShortcut(intent: AddAgendaIntent(), phrases: [
            "\(.applicationName)に予定を足す",
        ], shortTitle: "予定を足す", systemImageName: "calendar.badge.plus")
        AppShortcut(intent: StartTodayReviewIntent(), phrases: [
            "\(.applicationName)で今日の復習を始める",
            "\(.applicationName)で復習する",
        ], shortTitle: "今日の復習を始める", systemImageName: "play.circle")
    }
}

extension ExternalAccess {
    /// 起動時に1回（AppServices.start から）。Siri の「（アプリ名）で〈ノート〉を開く」のノートの候補を新しくする。
    static func start() {
        PrintNoteShortcuts.updateAppShortcutParameters()
    }
}
