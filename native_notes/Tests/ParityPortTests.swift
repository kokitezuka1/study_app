import CoreGraphics
import MediaPlayer
import XCTest
@testable import PrintNoteNotes

/// 今のアプリから移した機能（学習ガイドを作る・目次の AI・ロック画面の再生操作・フォルダの AI 問題）の試験。
/// 通信は FakeAIStudyTransport（AIStudyTests.swift）で、ネットにはつながない。
@MainActor
final class ParityPortTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_765_500_000)

    private func document(id: String, title: String = "世界史プリント", group: String = "", weakPage: Bool) -> StudyDocument {
        var doc = StudyDocument.blank(title: title, now: now, id: id)
        doc.subject = "世界史"
        doc.group = group
        doc.pages = [StudyPage.blank(id: "\(id)-p1"), StudyPage.blank(id: "\(id)-p2"), StudyPage.blank(id: "\(id)-p3")]
        if weakPage {
            doc.pages[1].stickers = [MarkerSticker(id: "\(id)-s1", rect: CGRect(x: 10, y: 10, width: 100, height: 30),
                                                   color: MarkerPalette.defaultColor, extra: ["ng": .number(1)])]
        }
        return doc
    }

    // MARK: 学習ガイドを作る

    func testStudyGuidePromptMatchesFlutterText() {
        let page = StudyGuidePrompts.prompt(title: "世界史プリント", subject: "", scope: .page, pageIndex: 2, targetCount: 1)
        let lines = page.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "暗記プリント「世界史プリント」(教科未設定)の3ページ目だけの添付画像(印刷と手書きの書き込み)を読み取り、"
            + "学習者向けの学習ガイドをMarkdown形式で作成してください。")
        XCTAssertEqual(lines[3], "このページだけに書かれている内容を対象にしてください。")
        XCTAssertEqual(lines.last, "")

        let all = StudyGuidePrompts.prompt(title: "世界史プリント", subject: "世界史", scope: .document, pageIndex: 0, targetCount: 12)
        XCTAssertTrue(all.hasPrefix("暗記プリント「世界史プリント」(世界史)の全12ページの添付画像"))
        XCTAssertTrue(all.contains("ページをまたぐ関連事項をまとめ、必要に応じて参照ページ番号も示してください。"))
        XCTAssertTrue(all.contains("前置きや後書きの雑談は不要で、Markdown本文だけを返してください。"))
    }

    func testGenerateStudyGuideForPageAndDocument() async throws {
        let transport = FakeAIStudyTransport(answer: "\n# 要点\n- ローマ\n")
        let service = AIStudyService(transport: transport, imaging: FakeAIStudyImaging())
        let doc = document(id: "n1", weakPage: false)

        let page = try await service.generateStudyGuide(for: doc, scope: .page, pageIndex: 5, now: now)
        XCTAssertEqual(page.content, "# 要点\n- ローマ")
        XCTAssertEqual(page.scope, .page)
        XCTAssertEqual(page.pageIndex, 2, "範囲の外のページ番号は最後のページにする")
        XCTAssertEqual(page.scopeLabel, "3ページ目")
        XCTAssertEqual(page.createdAt, now)
        XCTAssertEqual(transport.requests.last?.images, [Data("n1-p3".utf8)])
        XCTAssertEqual(transport.requests.last?.model, .fast)
        XCTAssertEqual(transport.requests.last?.json, false)

        let whole = try await service.generateStudyGuide(for: doc, scope: .document, pageIndex: 0, now: now)
        XCTAssertNil(whole.pageIndex)
        XCTAssertEqual(whole.scopeLabel, "全ページ")
        XCTAssertEqual(transport.requests.last?.images.count, 3)

        // 保存はノートの studyGuides（今のアプリと同じキー）。
        let saved = StudyGuide.adding(page, to: doc)
        XCTAssertEqual(StudyGuide.list(in: saved).map(\.id), [page.id])
        XCTAssertEqual(StudyGuide.list(in: saved).first?.pageIndex, 2)
    }

    func testGenerateStudyGuideErrors() async {
        let doc = document(id: "n1", weakPage: false)
        let off = AIStudyService(transport: FakeAIStudyTransport(configured: false), imaging: FakeAIStudyImaging())
        do {
            _ = try await off.generateStudyGuide(for: doc, scope: .page, pageIndex: 0)
            XCTFail("設定が無いのに作れた")
        } catch {
            XCTAssertEqual(error as? AIStudyError, .notConfigured)
        }
        let empty = AIStudyService(transport: FakeAIStudyTransport(answer: "  \n"), imaging: FakeAIStudyImaging())
        do {
            _ = try await empty.generateStudyGuide(for: doc, scope: .document, pageIndex: 0)
            XCTFail("空の答えで作れた")
        } catch {
            XCTAssertEqual(error as? AIStudyError, .unreadableAnswer)
        }
    }

    // MARK: 目次の AI

    func testTocAIAskSendsJSONRequest() async throws {
        XCTAssertNil(TocAI.makeAsk(transport: FakeAIStudyTransport(configured: false)))
        let transport = FakeAIStudyTransport(answer: "{\"chapters\":[]}")
        let ask = try XCTUnwrap(TocAI.makeAsk(transport: transport))
        let answer = try await ask("目次を作って")
        XCTAssertEqual(answer, "{\"chapters\":[]}")
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.prompt, "目次を作って")
        XCTAssertTrue(request.json)
        XCTAssertEqual(request.schema, TocAI.schema)
        XCTAssertEqual(request.model, .fast)
        XCTAssertTrue(request.images.isEmpty)
    }

    // MARK: ロック画面の再生操作

    func testNowPlayingInfo() {
        let info = RecordingNowPlaying.info(title: "12/11 の録音", duration: 90, elapsed: 120, rate: 1.5)
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "12/11 の録音")
        XCTAssertEqual((info[MPMediaItemPropertyPlaybackDuration] as? NSNumber)?.doubleValue, 90)
        XCTAssertEqual((info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? NSNumber)?.doubleValue, 90, "長さを超えない")
        XCTAssertEqual((info[MPNowPlayingInfoPropertyPlaybackRate] as? NSNumber)?.doubleValue, 1.5)
        let paused = RecordingNowPlaying.info(title: "x", duration: 10, elapsed: -3, rate: 0)
        XCTAssertEqual((paused[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? NSNumber)?.doubleValue, 0)
        XCTAssertEqual((paused[MPNowPlayingInfoPropertyPlaybackRate] as? NSNumber)?.doubleValue, 0)
    }

    func testRemoteActionWithoutPlayerFails() {
        // 何も鳴らしていない時は、ロック画面の操作を受けない。
        if RecordingNowPlaying.shared.currentPlayer == nil {
            XCTAssertFalse(RecordingNowPlaying.shared.perform(.play))
            XCTAssertFalse(RecordingNowPlaying.shared.perform(.seek, position: 3))
        }
    }

    // MARK: フォルダの AI 問題

    private func temporaryStore() -> (GroupQuizStore, URL, UserDefaults) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("group-quizzes-\(UUID().uuidString).json")
        let suite = "ParityPortTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (GroupQuizStore(fileURL: url, defaults: defaults), url, defaults)
    }

    func testGroupQuizBatchJSONMatchesFlutter() throws {
        var batch = GroupQuizBatch(id: "b1", group: "英語/単語", createdAt: now,
                                   items: [AIQuizItem(id: "i1", question: "Q", choices: ["a", "b"], correctIndex: 1, createdAt: now)])
        XCTAssertTrue(batch.record(itemID: "i1", correct: false, now: now))
        XCTAssertFalse(batch.record(itemID: "nope", correct: true, now: now))
        let o = try XCTUnwrap(batch.json.objectValue)
        XCTAssertEqual(Set(o.keys), ["id", "group", "created", "items"])
        XCTAssertEqual(o["group"], .string("英語/単語"))
        let back = try XCTUnwrap(GroupQuizBatch(json: batch.json))
        XCTAssertEqual(back.items.first?.wrongCount, 1)
        XCTAssertEqual(back.items.first?.lastWrong, true)
        XCTAssertNil(GroupQuizBatch(json: .object(["group": .string("x")])))
        XCTAssertNil(GroupQuizBatch(json: nil))
    }

    func testGroupQuizStoreSavesSendsAndReceives() throws {
        let (store, url, defaults) = temporaryStore()
        let batch = GroupQuizBatch(id: "b1", group: "英語", createdAt: now,
                                   items: [AIQuizItem(id: "i1", question: "Q", choices: ["a", "b"], correctIndex: 0, createdAt: now)])
        var saves = 0
        store.onLocalSave = { saves += 1 }
        store.save(batch)
        store.save(GroupQuizBatch(id: "b2", group: "英語/単語", createdAt: now.addingTimeInterval(60), items: []))
        XCTAssertEqual(store.batches(group: "英語").map(\.id), ["b1"])
        XCTAssertEqual(store.batches(group: "英語", includingSubfolders: true).map(\.id), ["b2", "b1"])
        XCTAssertNotNil(store.recordAnswer(batchID: "b1", itemID: "i1", correct: true, now: now))
        XCTAssertEqual(store.batch(id: "b1")?.items.first?.correctCount, 1)
        XCTAssertEqual(saves, 3)

        // 送る分は kv `groupQuiz:{id}`。送り待ちはアプリを閉じても残る。
        XCTAssertEqual(store.pendingKv().map(\.key), ["groupQuiz:b1", "groupQuiz:b2"])
        XCTAssertEqual(GroupQuizStore(fileURL: url, defaults: defaults).pendingIDs, ["b1", "b2"])
        store.markSent()
        XCTAssertTrue(store.pendingKv().isEmpty)

        // 消すと削除の行（nil）。
        store.delete(id: "b2")
        XCTAssertEqual(store.pendingKv().count, 1)
        XCTAssertNil(store.pendingKv().first?.value ?? nil)
        store.markSent()

        // 開き直しても残る。
        let reopened = GroupQuizStore(fileURL: url, defaults: defaults)
        XCTAssertEqual(reopened.allBatches.map(\.id), ["b1"])

        // 届いた値は入れ替え、削除の行なら消す。届いた分は送り返さない。
        var remote = batch
        remote.items[0].wrongCount = 4
        reopened.applyKv(id: "b1", value: remote.json)
        XCTAssertEqual(reopened.batch(id: "b1")?.items.first?.wrongCount, 4)
        reopened.applyKv(id: "b3", value: GroupQuizBatch(id: "b3", group: "数学", createdAt: now, items: []).json)
        XCTAssertEqual(reopened.batches(group: "数学").count, 1)
        reopened.applyKv(id: "b3", value: nil)
        XCTAssertNil(reopened.batch(id: "b3"))
        XCTAssertTrue(reopened.pendingKv().isEmpty)

        // まだ送っていない手元の変更は、届いた値で上書きしない。
        reopened.recordAnswer(batchID: "b1", itemID: "i1", correct: true, now: now)
        reopened.applyKv(id: "b1", value: batch.json)
        XCTAssertEqual(reopened.batch(id: "b1")?.items.first?.wrongCount, 4)
        try? FileManager.default.removeItem(at: url)
    }

    func testGroupQuizGenerationUsesWeakPagesAcrossNotes() async throws {
        let docs = [
            document(id: "a", group: "世界史", weakPage: true),
            document(id: "b", group: "世界史/中世", weakPage: true),
            document(id: "c", group: "世界史", weakPage: false),
            document(id: "d", group: "世界史B", weakPage: true),
            document(id: "e", group: "", weakPage: true),
        ]
        let inside = GroupQuizGenerator.documents(in: "世界史", from: docs)
        XCTAssertEqual(inside.map(\.id), ["a", "b", "c"])

        let sources = GroupQuizGenerator.sources(for: inside) { _ in FakeAIStudyImaging() }
        XCTAssertEqual(sources.flatMap { $0.pages.map(\.id) }, ["a-p2", "b-p2"])

        var old = AIQuizItem(id: "o1", question: "前の問題", choices: ["x", "y"], correctIndex: 0, createdAt: now)
        old.wrongCount = 2
        let history = GroupQuizGenerator.history(
            docs: inside, previous: [GroupQuizBatch(id: "g0", group: "世界史", createdAt: now, items: [old])])
        XCTAssertEqual(history.map(\.id), ["o1"])

        let answer = "{\"quizzes\": [{\"question\": \"Q1\", \"choices\": [\"a\", \"b\", \"c\", \"d\"], \"correctIndex\": 2, \"explanation\": \"e\"}]}"
        let transport = FakeAIStudyTransport(answer: answer)
        let batch = try await GroupQuizGenerator.generate(group: "世界史", sources: sources, history: history,
                                                          transport: transport, now: now)
        XCTAssertEqual(batch.group, "世界史")
        XCTAssertEqual(batch.items.map(\.question), ["Q1"])
        XCTAssertEqual(batch.items.first?.correctIndex, 2)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertTrue(request.prompt.hasPrefix("グループ「世界史」に含まれる複数のプリントの内容を横断して、学習者向けの4択問題を8問作成してください。"))
        XCTAssertTrue(request.prompt.contains("前の問題"))
        XCTAssertEqual(request.images, [Data("a-p2".utf8), Data("b-p2".utf8)])
        XCTAssertTrue(request.json)
    }

    func testGroupQuizNothingToGenerate() async {
        do {
            _ = try await GroupQuizGenerator.generate(group: "数学", sources: [], history: [],
                                                      transport: FakeAIStudyTransport(), now: now)
            XCTFail("材料が無いのに作れた")
        } catch {
            XCTAssertEqual(error as? AIStudyError, .nothingToGenerate)
        }
    }
}
