import Foundation

// 学習支援の問題の「解く・提出する」部分（今のアプリの assignment_service.dart の open・submit・submitTyped・
// markStarted・appendAnswers・showAnswersForSelfGrade と、typed_answer_screen.dart が使う題の分け方）。
// - 問題の行の書き換え・ファイルの置き場は家のサーバー（同期と同じ PocketBase・同じ合言葉）。
// - 採点はサーバーの grade_job.py。提出したらすぐ `POST /ai/grade` で頼む（届かなくても10分ごとの見回りで採点される）。
// 画面（ノートを作る・ページを絵にする）は Agenda/AssignmentNotes.swift。

// MARK: - キーボードで答える題

extension Assignment {
    /// 英文和訳（kind=translation）の題。番号と英文。
    var translationItems: [TypedAnswerItem] {
        guard kind == "translation" else { return [] }
        return (content["items"]?.arrayValue ?? []).compactMap { value -> TypedAnswerItem? in
            guard let item = value.objectValue, let en = item["en"]?.stringValue else { return nil }
            return TypedAnswerItem(no: Self.dartText(item["no"]), prompt: en)
        }
    }

    /// 英語の演習（kind=english）の題。型は free（自由英作文）/ ja2en（和文英訳）/ en2ja（英文和訳）。
    /// 採点のポイント・模範解答は、採点後まで画面に出さないので読まない。
    var englishItems: [TypedAnswerItem] {
        guard kind == "english" else { return [] }
        return (content["items"]?.arrayValue ?? []).compactMap { value -> TypedAnswerItem? in
            guard let item = value.objectValue, let prompt = item["prompt"]?.stringValue else { return nil }
            return TypedAnswerItem(
                no: Self.dartText(item["no"]), prompt: prompt, englishType: Self.dartText(item["type"]),
                words: item["words"]?.intValue, note: Self.dartText(item["note"])
            )
        }
    }

    /// キーボードで答える題。英文和訳は英文、英語の演習は問題文、文章の問題は「## 」の見出しごと
    /// （見出しが無ければ全体で1題）。キーボードに向かない問題（`keyboardSuited` でない）は空。
    var typedItems: [TypedAnswerItem] {
        let translation = translationItems
        if !translation.isEmpty { return translation }
        let english = englishItems
        if !english.isEmpty { return english }
        guard keyboardSuited else { return [] }
        return Self.splitProblems(problemsText, answers: answersText).items
    }

    /// 文章の問題で、最初の見出しより前の説明（題名・やり方など）。
    var typedIntro: String {
        if !translationItems.isEmpty || !englishItems.isEmpty { return "" }
        return Self.splitProblems(problemsText).intro
    }

    /// キーボードで答えるほうが便利な問題か。英語・国語・社会・情報などの文章の問題。
    /// 数学・理科（式や図を書く）、本の PDF の問題、自己採点の問題、数学・理科を含む復習ノートは手書きにする。
    var keyboardSuited: Bool {
        if !translationItems.isEmpty || !englishItems.isEmpty { return true }
        if !problemKey.isEmpty || problemsText.isEmpty || selfGrade { return false }
        let science = "数学|数Ⅰ|数Ⅱ|数Ⅲ|数A|数B|数C|算数|化学|物理|生物|地学|理科"
        if kind == "review" {
            // 復習ノートは見出しに元の教科が書いてある（「## 1.（数学・…」）。
            let heads = problemsText.components(separatedBy: "\n").filter { $0.hasPrefix("##") }
            return !heads.contains { $0.range(of: science, options: .regularExpression) != nil }
        }
        return "\(subject) \(title)".range(of: science, options: .regularExpression) == nil
    }

    /// キーボードで入力して提出した答え（題の番号 → 答え）。
    var typedAnswers: [String: String] {
        var out: [String: String] = [:]
        for value in content["typed_answers"]?.arrayValue ?? [] {
            guard let item = value.objectValue else { continue }
            out[Self.dartText(item["no"])] = Self.dartText(item["text"])
        }
        return out
    }

    /// 文字の項目を Dart の `'${v ?? ''}'` と同じ形で（無い・null は ""）。
    static func dartText(_ value: JSONValue?) -> String {
        guard let value, value != .null else { return "" }
        return value.plainText
    }

    /// 「## 」（「### 」は除く）の見出しの、行全体の範囲と見出しの文字。
    private static func headings(in markdown: String) -> [(range: NSRange, title: String)] {
        guard !markdown.isEmpty,
              let regex = try? NSRegularExpression(pattern: #"^##(?!#)\s*(.+)$"#, options: [.anchorsMatchLines]) else { return [] }
        let ns = markdown as NSString
        return regex.matches(in: markdown, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let group = match.range(at: 1)
            guard group.location != NSNotFound else { return nil }
            return (range: match.range, title: ns.substring(with: group))
        }
    }

    /// 「## 」の見出しで題に分ける（見出しが無ければ全体で1題）。`answers` があれば、
    /// 解答に無い見出し（長文の本文など）は題にせず、すぐ下の題の問題文の前に付ける。
    static func splitProblems(_ markdown: String, answers: String = "") -> (intro: String, items: [TypedAnswerItem]) {
        let heads = headings(in: markdown)
        guard let first = heads.first else {
            let plain = PlainMarkdown.plain(markdown)
            let items: [TypedAnswerItem] = markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? [] : [TypedAnswerItem(no: "答え", prompt: plain)]
            return (intro: "", items: items)
        }
        let answerKeys = Set(headings(in: answers).map { questionKey($0.title) })
        let ns = markdown as NSString
        var items: [TypedAnswerItem] = []
        var carry = ""
        for (index, head) in heads.enumerated() {
            let title = head.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let start = NSMaxRange(head.range)
            let end = index + 1 < heads.count ? heads[index + 1].range.location : ns.length
            let body = end > start ? PlainMarkdown.plain(ns.substring(with: NSRange(location: start, length: end - start))) : ""
            if !answerKeys.isEmpty, !answerKeys.contains(questionKey(title)) {
                carry = [carry, "【\(title)】", body].filter { !$0.isEmpty }.joined(separator: "\n\n")
                continue
            }
            items.append(TypedAnswerItem(no: title, prompt: [carry, body].filter { !$0.isEmpty }.joined(separator: "\n\n")))
            carry = ""
        }
        return (intro: PlainMarkdown.plain(ns.substring(to: first.range.location)), items: items)
    }

    /// 見出しの問題番号（「問12 【長文の空所】」→「問12」）。番号が無ければ見出しのまま。
    static func questionKey(_ head: String) -> String {
        let t = head.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = t.range(of: #"^問\s*[0-9]+"#, options: .regularExpression) else { return t }
        return t[range].replacingOccurrences(of: " ", with: "")
    }

    /// 開いたときにキーボードで答える画面を出すか（今のアプリの `TypedAnswerScreen.openIfTyped`）。
    var opensTyped: Bool { todo && !typedItems.isEmpty }
}

// MARK: - 提出の形（純粋な関数）

enum AssignmentSubmission {
    /// 提出したページ画像の blobs の key。提出し直しても上書きしないよう、時刻を入れる（今のアプリと同じ形）。
    static func pageKey(assignmentID: String, stamp: Int64, pageIndex: Int) -> String {
        "assignments/\(assignmentID)/submit-\(stamp)/p\(String(format: "%02d", pageIndex + 1)).png"
    }

    /// キーボードの答えを入れた content（ほかの項目はそのまま。題の順に {no, text}）。
    static func typedContent(_ assignment: Assignment, answers: [String: String]) -> JSONValue {
        var content = assignment.content
        content["typed_answers"] = .array(assignment.typedItems.map { item in
            .object([
                "no": .string(item.no),
                "text": .string((answers[item.no] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)),
            ])
        })
        return .object(content)
    }

    /// 手書きのページで提出する行の書き換え。
    static func pagesPatch(keys: [String], at date: Date) -> JSONObject {
        [
            "status": .string("submitted"),
            "answer_keys": .array(keys.map { .string($0) }),
            "submitted_at": .string(AgendaTime.utcISO(date)),
        ]
    }

    /// キーボードの答えで提出する行の書き換え（answer_keys は空にする）。
    static func typedPatch(_ assignment: Assignment, answers: [String: String], at date: Date) -> JSONObject {
        [
            "status": .string("submitted"),
            "answer_keys": .array([]),
            "content": typedContent(assignment, answers: answers),
            "submitted_at": .string(AgendaTime.utcISO(date)),
        ]
    }
}

// MARK: - サーバーの口

/// 問題の開く・提出に使う、家のサーバーの口（テストでは偽サーバーの上に作る）。
protocol AssignmentServer: Sendable {
    /// 書いた行の device（どの端末が書いたか）。
    var device: String { get }
    /// `assignments` の行を書き換え、書き換えた後の行を返す。
    func patchAssignment(recordID: String, _ data: JSONObject) async throws -> JSONValue
    /// ファイルを取る（無ければ nil）。
    func downloadBlob(_ key: String) async throws -> Data?
    /// ファイルを置く。
    func uploadBlob(_ key: String, _ data: Data) async throws
    /// すぐ採点してもらう（届かなくても失敗にしない）。
    func requestGrading() async
}

/// 同期と同じ PocketBase の上の口。採点の依頼は AI 中継（AI の設定のアドレスと合言葉）。
struct HomeSyncAssignmentServer: AssignmentServer {
    let api: HomeSyncAPI
    let device: String
    var aiSettings: @Sendable () -> AIServerSettings = { AISettingsStore.load() }
    var makeAITransport: @Sendable (AIServerSettings) -> any AITransport = {
        URLSessionAITransport.shared(rootCertificatePEM: $0.rootCertificatePEM)
    }

    static let collection = "assignments"

    func patchAssignment(recordID: String, _ data: JSONObject) async throws -> JSONValue {
        guard !recordID.isEmpty else { throw AgendaServerError("この問題はサーバーの行が分かりません。一覧を更新してください") }
        // 消された行を作り直さない（upsert は無い行を作るため、先に確かめる）。
        guard try await api.get(Self.collection, recordID) != nil else {
            throw AgendaServerError("問題がサーバーに見つかりませんでした")
        }
        try await api.upsert(Self.collection, recordID, data)
        guard let record = try await api.get(Self.collection, recordID) else {
            throw AgendaServerError("問題がサーバーに見つかりませんでした")
        }
        return .object(record)
    }

    func downloadBlob(_ key: String) async throws -> Data? {
        try await api.downloadBlob(key)
    }

    func uploadBlob(_ key: String, _ data: Data) async throws {
        try await api.uploadBlob(key, data)
    }

    func requestGrading() async {
        let settings = aiSettings()
        guard settings.hasAI else { return }
        let transport = makeAITransport(settings)
        let token = settings.token.trimmingCharacters(in: .whitespacesAndNewlines)
        for base in settings.bases(lastWorking: nil) {
            guard let url = URL(string: base + "/ai/grade") else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 30
            request.httpBody = Data("{}".utf8)
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if (try? await transport.send(request)) != nil { return }
        }
    }
}

// MARK: - 一覧の係の続き（開く・提出）

extension AssignmentService {
    /// 解答をノートに加えた問題の id（二重に入れないため。今のアプリと同じキー）。
    static let answersAddedKey = "assignmentAnswersAdded"
    /// 解答のページがノートの何ページ目（0から）から始まるか。
    static let answersAtKey = "assignmentAnswersAt"

    /// 問題を開く・提出できるか（家のサーバーにつないでいるか）。
    var canSubmit: Bool { remote.assignmentServer != nil }

    private func requireServer() throws -> any AssignmentServer {
        guard let server = remote.assignmentServer else { throw AgendaServerError.notConnected }
        return server
    }

    /// 行を書き換え、一覧も新しい行にする（device・edited を付ける。今のアプリの `_patch`）。
    @discardableResult
    func patch(_ assignment: Assignment, _ data: JSONObject) async throws -> Assignment {
        let server = try requireServer()
        var body = data
        body["device"] = .string(server.device)
        body["edited"] = .number(Double(now().millis))
        let record = try await server.patchAssignment(recordID: assignment.recordId, body)
        var updated = Assignment(record: record) ?? assignment
        // サーバーが返さなかった項目（古いサーバー）は、元の値を残す。
        if updated.recordId.isEmpty { updated.recordId = assignment.recordId }
        apply(updated)
        return updated
    }

    /// 問題を消す（サーバーの行に deleted を付けるだけ。行は残るので、サーバーで戻せる。ノートは消さない）。
    /// 消せた数を返す。つながっていない時は投げる。
    @discardableResult
    func softDelete(_ list: [Assignment]) async throws -> Int {
        let server = try requireServer()
        var removed: Set<String> = []
        for assignment in list where !assignment.recordId.isEmpty {
            let body: JSONObject = [
                "deleted": .bool(true),
                "device": .string(server.device),
                "edited": .number(Double(now().millis)),
            ]
            if (try? await server.patchAssignment(recordID: assignment.recordId, body)) != nil {
                removed.insert(assignment.assignmentId)
            }
        }
        removeLocally(ids: removed)
        return removed.count
    }

    /// 取り組み始めた（未着手なら取り組み中にする。失敗しても続ける）。
    func markStarted(_ assignment: Assignment) async {
        guard assignment.status == "new", canSubmit else { return }
        _ = try? await patch(assignment, ["status": .string("in_progress")])
    }

    /// 問題のノートができた（note_id を書き、未着手なら取り組み中にする）。
    @discardableResult
    func attachNote(_ assignment: Assignment, noteID: String) async throws -> Assignment {
        var data: JSONObject = ["note_id": .string(noteID)]
        if assignment.status == "new" { data["status"] = .string("in_progress") }
        return try await patch(assignment, data)
    }

    /// 問題・解答のファイル（PDF）を取る。
    func downloadFile(_ key: String) async throws -> Data {
        let server = try requireServer()
        guard let data = try await server.downloadBlob(key), !data.isEmpty else {
            throw AgendaServerError("ファイルがサーバーに見つかりませんでした")
        }
        return data
    }

    /// 手書きで解いたページ（問題と手書きを重ねた PNG）を置き、その key を answer_keys に書いて採点待ちにする。
    @discardableResult
    func submitPages(_ assignment: Assignment, pages: [Data], progress: ((Int, Int) -> Void)? = nil) async throws -> Assignment {
        let server = try requireServer()
        guard !pages.isEmpty else { throw AgendaServerError("提出するページがありません") }
        let stamp = now().millis
        var keys: [String] = []
        for (index, png) in pages.enumerated() {
            progress?(index + 1, pages.count)
            let key = AssignmentSubmission.pageKey(assignmentID: assignment.assignmentId, stamp: stamp, pageIndex: index)
            try await server.uploadBlob(key, png)
            keys.append(key)
        }
        let submitted = try await patch(assignment, AssignmentSubmission.pagesPatch(keys: keys, at: now()))
        afterSubmit(server, id: assignment.assignmentId)
        return submitted
    }

    /// キーボードで入力した答えで提出する（手書きのページの代わり。grade_job.py が content.typed_answers を読む）。
    @discardableResult
    func submitTyped(_ assignment: Assignment, answers: [String: String]) async throws -> Assignment {
        let server = try requireServer()
        let submitted = try await patch(assignment, AssignmentSubmission.typedPatch(assignment, answers: answers, at: now()))
        afterSubmit(server, id: assignment.assignmentId)
        return submitted
    }

    /// 自分で採点する問題: 解答を見たので「解答確認済み」にする。
    func markSelfGraded(_ assignment: Assignment) async throws {
        guard assignment.status != "graded" else { return }
        try await patch(assignment, ["status": .string("graded")])
    }

    /// 提出の後: すぐ採点を頼み、少しの間だけ一覧を読み直して結果を待つ（30秒ごとに最大8回）。
    private func afterSubmit(_ server: any AssignmentServer, id: String) {
        Task { await server.requestGrading() }
        Task { [weak self] in
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard let self else { return }
                await self.refresh()
                if self.assignment(id: id)?.status == "graded" { return }
            }
        }
    }

    // MARK: 解答をノートに加えた印

    func answersAdded(_ assignment: Assignment) -> Bool {
        (store.value(Self.answersAddedKey)?.arrayValue ?? []).contains(.string(assignment.assignmentId))
    }

    func answersStartPage(_ assignment: Assignment) -> Int? {
        store.value(Self.answersAtKey)?[assignment.assignmentId]?.intValue
    }

    /// 解答を `start` ページ目から加えた。
    func markAnswersAdded(_ assignment: Assignment, start: Int) {
        var added = store.value(Self.answersAddedKey)?.arrayValue ?? []
        if !added.contains(.string(assignment.assignmentId)) { added.append(.string(assignment.assignmentId)) }
        store.set(.array(added), for: Self.answersAddedKey)
        var at = store.value(Self.answersAtKey)?.objectValue ?? [:]
        at[assignment.assignmentId] = .number(Double(start))
        store.set(.object(at), for: Self.answersAtKey)
        NotificationCenter.default.post(name: .agendaDataChanged, object: nil)
    }
}
