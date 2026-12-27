import UIKit
import XCTest
@testable import PrintNoteNotes

/// 通信の偽物（ネットにはつながない）。送った依頼を覚え、決めた答えを返す。
final class FakeAITransport: AITransport, @unchecked Sendable {
    enum Reply {
        case json(Int, [String: Any])
        case lines([String])
        case failure(URLError)
    }

    private let lock = NSLock()
    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []
    /// 先の確かめ（answers）に答えないホスト。
    let silentHosts: Set<String>

    init(_ replies: [Reply], silentHosts: Set<String> = []) {
        self.replies = replies
        self.silentHosts = silentHosts
    }

    func answers(_ base: String) async -> Bool {
        !silentHosts.contains(URL(string: base)?.host ?? "")
    }

    var sentBodies: [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return requests.compactMap { request in
            request.httpBody.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        }
    }

    private func next(_ request: URLRequest) -> Reply {
        lock.lock(); defer { lock.unlock() }
        requests.append(request)
        return replies.isEmpty ? .json(500, ["error": "no reply"]) : replies.removeFirst()
    }

    func send(_ request: URLRequest) async throws -> AIHTTPResponse {
        switch next(request) {
        case .json(let status, let object):
            return AIHTTPResponse(statusCode: status, contentType: "application/json",
                                  body: try JSONSerialization.data(withJSONObject: object))
        case .lines:
            return AIHTTPResponse(statusCode: 200, contentType: "text/event-stream", body: Data())
        case .failure(let error):
            throw error
        }
    }

    func stream(_ request: URLRequest, onLine: @Sendable (String) -> Void) async throws -> AIHTTPResponse {
        switch next(request) {
        case .json(let status, let object):
            return AIHTTPResponse(statusCode: status, contentType: "application/json",
                                  body: try JSONSerialization.data(withJSONObject: object))
        case .lines(let lines):
            for line in lines { onLine(line) }
            return AIHTTPResponse(statusCode: 200, contentType: "text/event-stream", body: Data())
        case .failure(let error):
            throw error
        }
    }
}

/// 秘密の置き場の偽物（キーチェーンを使わない）。
final class MemorySecretStore: AISecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    func string(for account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[account]
    }

    func set(_ value: String?, for account: String) {
        lock.lock(); defer { lock.unlock() }
        values[account] = value
    }
}

/// 受け取った途中の答えを集める。
final class PartialCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func add(_ value: String) { lock.lock(); stored.append(value); lock.unlock() }
    var values: [String] { lock.lock(); defer { lock.unlock() }; return stored }
}

final class NoteAITests: XCTestCase {
    private let settings = AIServerSettings(baseURL: "https://home.example/", alternateURL: "", token: " secret-word ", rootCertificatePEM: "")

    private func line(_ text: String, x: CGFloat = 100, y: CGFloat) -> TextLine {
        let chars = text.enumerated().map { i, _ in CGRect(x: x + CGFloat(i) * 20, y: y, width: 20, height: 30) }
        return TextLine(text: text, bounds: chars.reduce(CGRect.null) { $0.union($1) }, chars: chars)
    }

    private func document(pages: Int) -> StudyDocument {
        var doc = StudyDocument.blank(title: "世界史")
        doc.subject = "歴史"
        doc.pages = (0..<pages).map { StudyPage.blank(id: "p\($0 + 1)") }
        return doc
    }

    private func tempRenderer() -> AIPageImageRenderer {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return AIPageImageRenderer(imageDirectory: dir, pdfURL: dir.appendingPathComponent("x.pdf"), pageMapURL: dir.appendingPathComponent("x.json"))
    }

    // MARK: 設定

    func testSettingsAreEmptyByDefaultAndTokenGoesToTheSecretStore() {
        let defaults = UserDefaults(suiteName: "ai-test-\(UUID().uuidString)")!
        let secrets = MemorySecretStore()
        // 組み込みの値（HomeServerDefaults.plist）がある Mac でも同じ結果になるよう、組み込みの値は空にする。
        let empty = AISettingsStore.load(defaults: defaults, secrets: secrets, builtIn: .empty)
        XCTAssertEqual(empty, AIServerSettings())
        XCTAssertFalse(empty.hasAI)

        AISettingsStore.save(AIServerSettings(baseURL: "https://a.example/ ", alternateURL: "", token: "word", rootCertificatePEM: ""), defaults: defaults, secrets: secrets)
        XCTAssertEqual(secrets.string(for: AISettingsStore.tokenAccount), "word")
        XCTAssertNil(defaults.string(forKey: "notes.ai.token"))
        let loaded = AISettingsStore.load(defaults: defaults, secrets: secrets, builtIn: .empty)
        XCTAssertEqual(loaded.baseURL, "https://a.example")
        XCTAssertTrue(loaded.hasAI)
    }

    func testBasesPutTheLastWorkingAddressFirst() {
        let s = AIServerSettings(baseURL: "https://lan.example/", alternateURL: "https://vpn.example", token: "t", rootCertificatePEM: "")
        XCTAssertEqual(s.bases(lastWorking: nil), ["https://lan.example", "https://vpn.example"])
        XCTAssertEqual(s.bases(lastWorking: "https://vpn.example"), ["https://vpn.example", "https://lan.example"])
    }

    // MARK: 依頼の形

    func testGenerateSendsBearerTokenAndReadsText() async throws {
        let fake = FakeAITransport([.json(200, ["text": "  訳文  "])])
        let client = AIClient(settings: settings, transport: fake)
        let text = try await AITranslationService(client: client).translate(text: "Hello", to: "日本語")
        XCTAssertEqual(text, "訳文")
        let request = try XCTUnwrap(fake.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://home.example/ai/generate")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret-word")
        let body = try XCTUnwrap(fake.sentBodies.first)
        XCTAssertEqual(body["model"] as? String, "haiku")
        XCTAssertEqual(body["timeout"] as? Int, 180)
        XCTAssertEqual((body["images"] as? [Any])?.count, 0)
        XCTAssertTrue((body["prompt"] as? String ?? "").hasPrefix("次の文章を日本語に翻訳してください。"))
        XCTAssertTrue((body["prompt"] as? String ?? "").hasSuffix("\n\nHello"))
        XCTAssertNil(body["stream"])
        XCTAssertNil(body["history"])
    }

    func testServerErrorsBecomeJapaneseMessages() async {
        let fake = FakeAITransport([.json(401, ["error": "unauthorized"])])
        let client = AIClient(settings: settings, transport: fake)
        do {
            _ = try await client.generate(AIGenerateRequest(prompt: "x"))
            XCTFail("401 なのに成功した")
        } catch {
            XCTAssertEqual(error as? AIError, .server(status: 401, message: "unauthorized"))
            XCTAssertEqual(error.localizedDescription, HomeServerProblem.wrongPassphrase(.aiToken).currentMessage)
            XCTAssertTrue(error.localizedDescription.contains("AIの合言葉が違います"))
        }
    }

    func testNotConfiguredClientDoesNotSend() async {
        let fake = FakeAITransport([])
        let client = AIClient(settings: AIServerSettings(), transport: fake)
        do {
            _ = try await client.generate(AIGenerateRequest(prompt: "x"))
            XCTFail()
        } catch {
            XCTAssertEqual(error as? AIError, .notConfigured)
        }
        XCTAssertTrue(fake.requests.isEmpty)
    }

    func testUnreachableAddressFallsBackToTheAlternate() async throws {
        let two = AIServerSettings(baseURL: "https://lan-test.example", alternateURL: "https://vpn-test.example", token: "t", rootCertificatePEM: "")
        let fake = FakeAITransport([.failure(URLError(.cannotConnectToHost)), .json(200, ["text": "ok"])])
        let text = try await AIClient(settings: two, transport: fake).generate(AIGenerateRequest(prompt: "x"))
        XCTAssertEqual(text, "ok")
        XCTAssertEqual(fake.requests.map { $0.url?.host }, ["lan-test.example", "vpn-test.example"])
    }

    func testCertificateFailureFallsBackToTheAlternate() async throws {
        let two = AIServerSettings(baseURL: "https://lan-cert.example", alternateURL: "https://vpn-cert.example", token: "t", rootCertificatePEM: "")
        for code in [URLError.Code.serverCertificateUntrusted, .cancelled] {
            HomeServerAddresses.lastWorking.value = nil
            let fake = FakeAITransport([.failure(URLError(code)), .json(200, ["text": "ok"])])
            let text = try await AIClient(settings: two, transport: fake).generate(AIGenerateRequest(prompt: "x"))
            XCTAssertEqual(text, "ok")
            XCTAssertEqual(fake.requests.map { $0.url?.host }, ["lan-cert.example", "vpn-cert.example"])
        }
        HomeServerAddresses.lastWorking.value = nil
    }

    func testCertificateFailureIsReportedWhenEveryAddressFails() async {
        let two = AIServerSettings(baseURL: "https://lan-cert.example", alternateURL: "https://vpn-cert.example", token: "t", rootCertificatePEM: "")
        for second in [URLError.Code.serverCertificateUntrusted, .cannotConnectToHost] {
            let fake = FakeAITransport([.failure(URLError(.serverCertificateUntrusted)), .failure(URLError(second))])
            do {
                _ = try await AIClient(settings: two, transport: fake).generate(AIGenerateRequest(prompt: "x"))
                XCTFail("失敗するはず")
            } catch {
                XCTAssertEqual(error as? AIError, .certificate)
            }
            XCTAssertEqual(fake.requests.count, 2)
        }
    }

    func testTheAddressThatAnswersGetsTheRequest() async throws {
        // 外で、家の LAN のアドレスに何も答えないとき。時間切れを待たずに VPN へ1回だけ送る。
        let two = AIServerSettings(baseURL: "https://lan-silent.example", alternateURL: "https://vpn-silent.example", token: "t", rootCertificatePEM: "")
        HomeServerAddresses.lastWorking.value = "https://lan-silent.example"
        let fake = FakeAITransport([.json(200, ["text": "ok"])], silentHosts: ["lan-silent.example"])
        let text = try await AIClient(settings: two, transport: fake).generate(AIGenerateRequest(prompt: "x"))
        XCTAssertEqual(text, "ok")
        XCTAssertEqual(fake.requests.map { $0.url?.host }, ["vpn-silent.example"])
        XCTAssertEqual(HomeServerAddresses.lastWorking.value, "https://vpn-silent.example")

        // どれも答えなければ、前と同じ順でそのまま送る。
        HomeServerAddresses.lastWorking.value = nil
        let none = FakeAITransport([.json(200, ["text": "ok"])], silentHosts: ["lan-silent.example", "vpn-silent.example"])
        _ = try await AIClient(settings: two, transport: none).generate(AIGenerateRequest(prompt: "x"))
        XCTAssertEqual(none.requests.map { $0.url?.host }, ["lan-silent.example"])
        HomeServerAddresses.lastWorking.value = nil
    }

    func testATimeoutIsNotSentTwice() async {
        let two = AIServerSettings(baseURL: "https://lan-slow.example", alternateURL: "https://vpn-slow.example", token: "t", rootCertificatePEM: "")
        let fake = FakeAITransport([.failure(URLError(.timedOut)), .json(200, ["text": "ok"])])
        do {
            _ = try await AIClient(settings: two, transport: fake).generate(AIGenerateRequest(prompt: "x"))
            XCTFail("失敗するはず")
        } catch {
            XCTAssertEqual(error as? AIError, .timeout)
        }
        XCTAssertEqual(fake.requests.count, 1, "AI が動き始めているかもしれないので、二重に送らない")
    }

    func testRequestJSONHasOnlyTheKeysThatAreSet() {
        var request = AIGenerateRequest(prompt: "p", images: [Data([1, 2, 3])])
        request.json = true
        request.schema = "{}"
        request.model = .sonnet
        let body = request.jsonObject()
        XCTAssertEqual(body["json"] as? Bool, true)
        XCTAssertEqual(body["schema"] as? String, "{}")
        XCTAssertEqual(body["model"] as? String, "sonnet")
        let image = (body["images"] as? [[String: String]])?.first
        XCTAssertEqual(image?["mediaType"], "image/jpeg")
        XCTAssertEqual(image?["data"], Data([1, 2, 3]).base64EncodedString())
        for key in ["stream", "followup", "session", "lean", "fresh", "history"] {
            XCTAssertNil(body[key], key)
        }
    }

    // MARK: ストリーム

    func testStreamEventParsing() {
        XCTAssertEqual(AIStreamEvent.parse(line: "data: {\"delta\":\"こん\"}"), AIStreamEvent(delta: "こん"))
        XCTAssertEqual(AIStreamEvent.parse(line: "data:{\"done\":true,\"text\":\"全文\"}"), AIStreamEvent(done: true, text: "全文"))
        XCTAssertEqual(AIStreamEvent.parse(line: "data: {\"error\":\"失敗\"}")?.error, "失敗")
        XCTAssertNil(AIStreamEvent.parse(line: "event: ping"))
        XCTAssertNil(AIStreamEvent.parse(line: "data: {\"delta\":\"切れ"))
    }

    func testStreamCollectsDeltasAndPrefersTheFinalText() async throws {
        let fake = FakeAITransport([.lines([
            "data: {\"delta\":\"答え\"}",
            ": keep-alive",
            "data: {\"delta\":\"です\"}",
            "data: {\"done\":true,\"text\":\"答えです(1ページ目より)\"}",
        ])])
        let partials = PartialCollector()
        let text = try await AIClient(settings: settings, transport: fake)
            .generateStream(AIGenerateRequest(prompt: "q")) { partials.add($0) }
        XCTAssertEqual(text, "答えです(1ページ目より)")
        XCTAssertEqual(partials.values, ["答え", "答えです"])
        XCTAssertEqual(fake.requests.first?.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(fake.sentBodies.first?["stream"] as? Bool, true)
    }

    func testStreamErrorEventThrows() async {
        let fake = FakeAITransport([.lines(["data: {\"error\":\"Claudeが止まりました\"}"])])
        do {
            _ = try await AIClient(settings: settings, transport: fake).generateStream(AIGenerateRequest(prompt: "q")) { _ in }
            XCTFail()
        } catch {
            XCTAssertEqual(error.localizedDescription, "Claudeが止まりました")
        }
    }

    // MARK: ノートへの質問

    func testFollowUpQuestionSendsNoImagesAndRetriesWithImagesOn409() async throws {
        let fake = FakeAITransport([
            .json(409, ["error": "no session"]),
            .lines(["data: {\"delta\":\"ルイ14世です(2ページ目より)\"}"]),
        ])
        let client = AIClient(settings: settings, transport: fake)
        let service = NoteAIChatService(client: client, renderer: tempRenderer())
        let doc = document(pages: 2)
        let history = [AIChatMessage(role: "user", text: "前の質問"), AIChatMessage(role: "model", text: "前の答え")]
        let answer = try await service.ask(document: doc, history: history, question: "太陽王は？", onPartial: { _ in })
        XCTAssertEqual(answer, "ルイ14世です(2ページ目より)")

        let bodies = fake.sentBodies
        XCTAssertEqual(bodies.count, 2)
        // 1回目: 続きとして（画像なし・履歴なし）。
        XCTAssertEqual((bodies[0]["images"] as? [Any])?.count, 0)
        XCTAssertNil(bodies[0]["history"])
        XCTAssertNil(bodies[0]["fresh"])
        XCTAssertEqual(bodies[0]["lean"] as? Bool, true)
        XCTAssertEqual(bodies[0]["session"] as? String, NoteAIChatService.sessionKey(doc))
        XCTAssertTrue((bodies[0]["prompt"] as? String ?? "").contains("暗記プリント「世界史」"))
        XCTAssertTrue((bodies[0]["prompt"] as? String ?? "").hasSuffix("質問: 太陽王は？"))
        XCTAssertTrue((bodies[0]["followup"] as? String ?? "").hasPrefix("太陽王は？\n\n(前と同じプリントについて。"))
        XCTAssertEqual(bodies[0]["timeout"] as? Int, 300)
        // 2回目: 会話を新しく始め、全ページの画像と履歴をつける。
        XCTAssertEqual(bodies[1]["fresh"] as? Bool, true)
        XCTAssertEqual((bodies[1]["images"] as? [Any])?.count, 2)
        XCTAssertEqual((bodies[1]["history"] as? [[String: String]])?.map { $0["role"] ?? "" }, ["user", "model"])
    }

    func testEditRedirectMarker() {
        XCTAssertTrue(NoteAIChatService.isEditRedirect("  [[EDIT]]"))
        XCTAssertFalse(NoteAIChatService.isEditRedirect("答え"))
        XCTAssertFalse(NoteAIChatService.shouldShowPartial("[[ED"))
        XCTAssertTrue(NoteAIChatService.shouldShowPartial("ルイ"))
    }

    func testSessionKeyIsStableAndShort() {
        let doc = document(pages: 3)
        XCTAssertEqual(NoteAIChatService.sessionKey(doc), NoteAIChatService.sessionKey(doc))
        XCTAssertTrue(NoteAIChatService.sessionKey(doc).hasPrefix("doc:\(doc.id):"))
        XCTAssertEqual(AIClient.sha1Short("abc"), "a9993e364706")
    }

    func testChatHistoryRoundTripsInTheNoteJSON() throws {
        var doc = document(pages: 1)
        let date = Date(timeIntervalSince1970: 1_765_000_000)
        doc.chatHistory = [AIChatMessage(role: "user", text: "質問", createdAt: date), AIChatMessage(role: "model", text: "答え", createdAt: date)]
        let data = try NoteJSON.encoder().encode(doc)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let chat = try XCTUnwrap(object["chat"] as? [[String: String]])
        XCTAssertEqual(chat.map { $0["role"] ?? "" }, ["user", "model"])
        XCTAssertNotNil(chat[0]["created"])
        let back = try NoteJSON.decoder().decode(StudyDocument.self, from: data)
        XCTAssertEqual(back.chatHistory.map(\.text), ["質問", "答え"])
        XCTAssertEqual(back.chatHistory[0].createdAt.timeIntervalSince1970, date.timeIntervalSince1970, accuracy: 0.01)
    }

    // MARK: 翻訳

    func testTranslationTargetAndPagePrompt() {
        XCTAssertEqual(AITranslationService.target(for: "これは日本語の文章です"), "英語")
        XCTAssertEqual(AITranslationService.target(for: "This is English."), "日本語")
        let request = AITranslationService.pageRequest(image: Data([9]), to: "英語", ocrText: "読み取り")
        XCTAssertEqual(request.images.count, 1)
        XCTAssertEqual(request.model, .haiku)
        XCTAssertTrue(request.prompt.contains("参考: 端末で読み取った文字(誤りを含むことがあります)\n読み取り"))
        XCTAssertFalse(AITranslationService.pageRequest(image: Data(), to: "英語", ocrText: "").prompt.contains("参考"))
    }

    // MARK: 編集の答えを読む

    func testParseProposalKeepsValidOpsAndReplacesDenials() {
        let output = """
        はい、次のとおりです。
        ```json
        {"reply":"それはできません","ops":[
          {"op":"add_text","page":1,"text":"要点"},
          {"op":"add_text","page":9,"text":"範囲外"},
          {"op":"unknown","page":1},
          {"op":"move_page","page":2,"to":2},
          {"op":"rename_note","title":"新しい名前"}
        ]}
        ```
        """
        let proposal = NoteEditProposal.parse(output, pageCount: 2)
        XCTAssertEqual(proposal.ops.map(\.op), ["add_text", "rename_note"])
        XCTAssertEqual(proposal.reply, NoteEditProposal.fallbackReply)
    }

    func testParseCapsCardsAndFallsBackToPlainText() {
        let cards = (0..<40).map { "{\"front\":\"Q\($0)\",\"answer\":\"A\($0)\"}" }.joined(separator: ",")
        let output = "{\"reply\":\"カードを作りました\",\"ops\":[{\"op\":\"add_cards\",\"cards\":[\(cards)]},{\"op\":\"add_cards\",\"cards\":[{\"front\":\"x\",\"back\":\"y\"}]}]}"
        let proposal = NoteEditProposal.parse(output, pageCount: 1)
        XCTAssertEqual(proposal.reply, "カードを作りました")
        XCTAssertEqual(proposal.ops.count, 1)
        XCTAssertEqual(proposal.ops[0].cards.count, NoteEditProposal.maxCards)
        XCTAssertEqual(proposal.ops[0].cards[0], AIChatCardDraft(front: "Q0", back: "A0"))

        let plain = NoteEditProposal.parse("  ただの答えです  ", pageCount: 1)
        XCTAssertEqual(plain.reply, "ただの答えです")
        XCTAssertTrue(plain.ops.isEmpty)
    }

    func testCardDraftKinds() {
        let choice = AIChatCardDraft(json: .object([
            "front": .string("首都は"), "back": .string("パリ"), "choices": .array([.string("パリ"), .string("ローマ"), .string(" ")]),
        ]))
        XCTAssertEqual(choice?.kind, "choice")
        XCTAssertEqual(choice?.choices, ["パリ", "ローマ"])
        XCTAssertNil(AIChatCardDraft(json: .object(["front": .string("表だけ")])))
        XCTAssertEqual(AIChatProblemDraft(json: .object(["question": .string("問"), "answer": .string("答")]))?.q, "問")
    }

    func testDenialDetection() {
        XCTAssertTrue(NoteEditProposal.isDenial("その機能はありません"))
        XCTAssertTrue(NoteEditProposal.isDenial("手動で追加してください"))
        XCTAssertTrue(NoteEditProposal.isDenial("コピー&ペーストしてください"))
        XCTAssertFalse(NoteEditProposal.isDenial("5ページからカードを20枚作りました"))
    }

    // MARK: ノートの中身

    private func sampleDocument() -> (StudyDocument, [String: PageTextLayout]) {
        var doc = document(pages: 6)
        doc.pages[0].textNotes = [TextNote(id: "note-a", rect: CGRect(x: 100, y: 95, width: 400, height: 40), text: "メモ", color: TextNote.defaultColor, fontSize: 30)]
        var sticker = MarkerSticker.band(points: [CGPoint(x: 100, y: 150), CGPoint(x: 200, y: 150)], width: 20, color: MarkerPalette.defaultColor, id: "st-1")
        sticker.extra["label"] = .string("絶対王政")
        doc.pages[0].stickers = [sticker]
        doc.pages[5].extra["txt"] = .string("遠いページの見出し\n2行目\n3行目")
        let layout = PageTextLayout([line("フランス革命", y: 100), line("ルイ16世が処刑された", y: 150)])
        return (doc, ["p1": layout])
    }

    func testContextListsNearPagesFullyAndFarPagesByTitle() {
        let (doc, layouts) = sampleDocument()
        let context = NoteAIContext.build(document: doc, layouts: layouts, current: 0)
        XCTAssertTrue(context.text.hasPrefix("## 1ページ目(いま開いている)\nL0: フランス革命\nL1: ルイ16世が処刑された\n"))
        XCTAssertTrue(context.text.contains("T1: テキストボックス「メモ」(L0付近)"))
        XCTAssertTrue(context.text.contains("S1: 暗記マーカー「絶対王政」(L1付近)"))
        XCTAssertTrue(context.text.contains("## 6ページ目\n遠いページの見出し\n(以下略・3行)"))
        XCTAssertEqual(context.texts["T1"], NoteAIContext.Target(pageID: "p1", itemID: "note-a"))
        XCTAssertEqual(context.label(of: "S1"), "暗記マーカー「絶対王政」")
        XCTAssertEqual(context.label(of: "T9"), "T9")
        XCTAssertTrue(context.editPrompt("要点を足して").contains("## 生徒の依頼\n要点を足して"))
    }

    func testEditRequestDropsDenialsAndShortensHistory() {
        let (doc, layouts) = sampleDocument()
        let context = NoteAIContext.build(document: doc, layouts: layouts, current: 0)
        let long = String(repeating: "あ", count: 600)
        let history = [
            AIChatMessage(role: "user", text: "前の依頼"),
            AIChatMessage(role: "model", text: "それはできません"),
            AIChatMessage(role: "model", text: long),
        ]
        let request = NoteAIEditor.request(context: context, history: history, question: "まとめて")
        XCTAssertEqual(request.model, .sonnet)
        XCTAssertTrue(request.stream && request.fresh && request.lean)
        XCTAssertTrue(request.images.isEmpty)
        XCTAssertEqual(request.history.map(\.role), ["user", "model"])
        XCTAssertEqual(request.history[1].text.count, NoteAIEditor.historyChars + 1)
        let body = request.jsonObject()
        XCTAssertEqual((body["images"] as? [Any])?.count, 0)
    }

    // MARK: 適用

    func testApplyContentOps() {
        let (doc, layouts) = sampleDocument()
        let context = NoteAIContext.build(document: doc, layouts: layouts, current: 0)
        let output = """
        {"reply":"直しました","ops":[
          {"op":"edit_text","id":"T1","text":"新しいメモ"},
          {"op":"add_text","page":1,"after":"L1","side":"below","text":"1793年"},
          {"op":"marker","page":1,"line":"L1","text":"ルイ16世"},
          {"op":"sticker","page":1,"text":"革命"},
          {"op":"delete","id":"S1"},
          {"op":"outline","page":2,"title":"第2章"}
        ]}
        """
        let proposal = NoteEditProposal.parse(output, pageCount: doc.pages.count)
        XCTAssertEqual(proposal.ops.count, 6)
        var changed = doc
        let outcome = NoteEditApplier.apply(proposal.ops, context: context, to: &changed)
        XCTAssertEqual(outcome.count, 6)
        XCTAssertTrue(outcome.skipped.isEmpty)

        let page = changed.pages[0]
        XCTAssertEqual(page.textNotes.first?.text, "新しいメモ")
        XCTAssertEqual(page.textNotes.first?.id, "note-a")
        let added = page.textNotes.last
        XCTAssertEqual(added?.text, "1793年")
        // 目印の行（y 150〜180）の下に置く。
        XCTAssertEqual(Double(added?.rect.minX ?? 0), 100, accuracy: 0.01)
        XCTAssertGreaterThan(added?.rect.minY ?? 0, 180)
        XCTAssertEqual(added?.fontSize ?? 0, 1240 * 0.028, accuracy: 0.01)

        // 元の付箋は消え、2枚の付箋（marker と sticker）が増える。
        XCTAssertEqual(page.stickers.count, 2)
        XCTAssertFalse(page.stickers.contains { $0.id == "st-1" })
        let marker = page.stickers[0]
        XCTAssertNil(marker.mask)
        XCTAssertEqual(marker.extra["label"], .string("ルイ16世"))
        // 「ルイ16世」は行の 0〜4 文字目（x 100〜200）。高さの 8% 広げる。
        XCTAssertEqual(Double(marker.rect.minX), 100 - 30 * 0.08, accuracy: 0.01)
        XCTAssertEqual(Double(marker.rect.width), 100 + 30 * 0.16, accuracy: 0.01)
        XCTAssertEqual(page.stickers[1].extra["label"], .string("革命"))
        XCTAssertEqual(changed.outline.map(\.title), ["第2章"])
        XCTAssertEqual(changed.outline.first?.pageID, "p2")
    }

    func testStructuralOpsUseTheOriginalPageNumbers() {
        let doc = document(pages: 3)
        let context = NoteAIContext.build(document: doc, layouts: [:], current: 0)
        let output = """
        {"reply":"","ops":[
          {"op":"insert_page","after":0,"title":"まとめ","text":"## 要点\\n- **重要**"},
          {"op":"delete_page","page":2},
          {"op":"move_page","page":3,"to":1},
          {"op":"duplicate_page","page":1},
          {"op":"rename_note","title":"世界史まとめ"},
          {"op":"add_problems","problems":[{"q":"問1","answer":"答1"}]}
        ]}
        """
        let proposal = NoteEditProposal.parse(output, pageCount: 3)
        XCTAssertEqual(proposal.ops.count, 6)
        var changed = doc
        let outcome = NoteEditApplier.apply(proposal.ops, context: context, to: &changed)
        XCTAssertEqual(outcome.count, 6)
        XCTAssertEqual(outcome.renamedTitle, "世界史まとめ")
        XCTAssertEqual(changed.title, "世界史", "題名は呼ぶ側で変える")
        XCTAssertEqual(outcome.problemSets, [AIChatProblemSet(title: "世界史の問題", subject: "歴史", problems: [AIChatProblemDraft(q: "問1", answer: "答1")])])

        // 先頭に文字のページ → p2 を消す → p3 を p1 の位置へ → p1 を複製。
        let ids = changed.pages.map(\.id)
        XCTAssertEqual(ids.count, 4)
        XCTAssertFalse(ids.contains("p2"))
        let p1 = ids.firstIndex(of: "p1")!, p3 = ids.firstIndex(of: "p3")!
        XCTAssertLessThan(p3, p1)
        XCTAssertEqual(outcome.duplicatedPages.values.first, "p1")
        XCTAssertEqual(ids[p1 + 1], outcome.duplicatedPages.keys.first)
        let inserted = changed.pages.first { !["p1", "p3"].contains($0.id) && outcome.duplicatedPages[$0.id] == nil }
        XCTAssertEqual(inserted?.textNotes.map(\.text), ["まとめ", "要点\n・重要"])
        XCTAssertEqual(inserted?.textNotes.first?.bold, true)
    }

    func testInsertTemplatePageAsksForTheBackgroundImage() {
        let doc = document(pages: 1)
        let context = NoteAIContext.build(document: doc, layouts: [:], current: 0)
        let op = NoteEditOp(raw: ["op": .string("insert_page"), "after": .number(1), "template": .string("grid")])
        var changed = doc
        var asked: PageTemplateStyle?
        let outcome = NoteEditApplier.apply([op], context: context, to: &changed) { template, _, _ in
            asked = template.style
            return "grid.png"
        }
        XCTAssertEqual(outcome.count, 1)
        XCTAssertEqual(asked, .grid)
        XCTAssertEqual(changed.pages.count, 2)
        XCTAssertEqual(changed.pages[1].imageKey, "grid.png")
        XCTAssertEqual(changed.pages[1].templateStyle, .grid)
    }

    func testDeletingTheLastPageIsSkipped() {
        let doc = document(pages: 1)
        let context = NoteAIContext.build(document: doc, layouts: [:], current: 0)
        var changed = doc
        let outcome = NoteEditApplier.apply([NoteEditOp(raw: ["op": .string("delete_page"), "page": .number(1)])], context: context, to: &changed)
        XCTAssertEqual(outcome.count, 0)
        XCTAssertEqual(outcome.skipped, ["1ページ目を削除"])
        XCTAssertEqual(changed.pages.count, 1)
    }

    func testDescriptionsMatchTheFlutterWording() {
        let (doc, layouts) = sampleDocument()
        let context = NoteAIContext.build(document: doc, layouts: layouts, current: 0)
        func op(_ raw: [String: FlutterJSON]) -> NoteEditOp { NoteEditOp(raw: raw) }
        XCTAssertEqual(op(["op": .string("edit_text"), "id": .string("T1"), "text": .string("新")]).describe(context), "テキスト「メモ」を書き換える 「新」")
        XCTAssertEqual(op(["op": .string("insert_page"), "after": .number(0)]).describe(context), "先頭にページを入れる 白紙")
        XCTAssertEqual(op(["op": .string("move_page"), "page": .number(3), "to": .number(1)]).describe(context), "3ページ目を1ページ目の位置へ移す")
        XCTAssertEqual(op(["op": .string("edit_text"), "id": .string("T1"), "text": .string("新")]).beforeText(context), "メモ")
    }

    // MARK: 差分・Markdown

    func testDiffMarksRemovedAndInsertedCharacters() {
        let diff = AITextDiff.segments(before: "ルイ14世", after: "ルイ16世")
        XCTAssertEqual(diff.before, [.init(text: "ルイ1", kind: .same), .init(text: "4", kind: .removed), .init(text: "世", kind: .same)])
        XCTAssertEqual(diff.after, [.init(text: "ルイ1", kind: .same), .init(text: "6", kind: .inserted), .init(text: "世", kind: .same)])
    }

    func testMarkdownStripsHeadingsAndBullets() {
        let text = AIMarkdown.attributed("# 見出し\n- **太字**の項目").string
        XCTAssertEqual(text, "見出し\n• 太字の項目")
        XCTAssertEqual(NoteEditApplier.plainText(fromMarkdown: "## 題\n* `a` と **b**"), "題\n・a と b")
    }

    // MARK: 手書き

    func testHandwritingConversionReplacesStrokesWithATextBox() {
        var page = StudyPage.blank(id: "p")
        page.strokes = [
            Stroke(id: "a", color: 0xFF1E_63D6, width: 4, isMarker: false, points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 160)]),
            Stroke(id: "b", color: 0xFF00_0000, width: 4, isMarker: false, points: [CGPoint(x: 500, y: 500), CGPoint(x: 520, y: 520)]),
        ]
        let note = HandwritingConversion.apply(to: &page, strokeIDs: ["a"], text: " 文字 \n")
        XCTAssertEqual(page.strokes.map(\.id), ["b"])
        XCTAssertEqual(page.textNotes.count, 1)
        XCTAssertEqual(note?.text, "文字")
        XCTAssertEqual(note?.color, 0xFF1E_63D6)
        // 枠は線の範囲（太さの半分を含む）。文字の大きさは 高さ/行数/1.4 を、基準の0.6〜2.5倍に収める。
        XCTAssertEqual(Double(note?.rect.minX ?? 0), 98, accuracy: 0.01)
        XCTAssertEqual(Double(note?.rect.height ?? 0), 64, accuracy: 0.01)
        XCTAssertEqual(note?.fontSize ?? 0, 64 / 1.4, accuracy: 0.01)
        XCTAssertNil(HandwritingConversion.apply(to: &page, strokeIDs: ["b"], text: "  "))
        XCTAssertEqual(page.strokes.count, 1)
    }

    func testParseJSONObjectIgnoresSurroundingText() throws {
        let object = try AIClient.parseJSONObject("前置き {\"found\": false} 後書き")
        XCTAssertEqual(object["found"] as? Bool, false)
        XCTAssertThrowsError(try AIClient.parseJSONObject("JSON なし"))
    }

    func testPEMWithoutCertificatesGivesNothing() {
        XCTAssertTrue(URLSessionAITransport.certificates(fromPEM: "").isEmpty)
        XCTAssertTrue(URLSessionAITransport.certificates(fromPEM: "-----BEGIN CERTIFICATE-----\n!!\n-----END CERTIFICATE-----").isEmpty)
    }
}
