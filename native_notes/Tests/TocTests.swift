import XCTest
@testable import PrintNoteNotes

/// 目次（自動の章・しおり・ページへ移動）。今のアプリの toc_rules.dart / toc_service.dart / toc_panel.dart と同じ規則。
final class TocTests: XCTestCase {
    private func document(pages count: Int) -> StudyDocument {
        var doc = StudyDocument.blank(title: "ノート", now: Date(timeIntervalSince1970: 0), id: "doc")
        doc.pages = (0..<count).map { StudyPage.blank(id: "p\($0)") }
        return doc
    }

    private func setText(_ doc: inout StudyDocument, _ index: Int, _ text: String) {
        doc.pages[index].extra["txt"] = .string(text)
    }

    // MARK: 規則

    func testHeadingPatterns() {
        XCTAssertEqual(TocRules.pattern(of: "第1章 力と運動")?.level, 1)
        XCTAssertEqual(TocRules.pattern(of: "第1章 力と運動")?.score, 100)
        XCTAssertEqual(TocRules.pattern(of: "第 二 節 摩擦")?.level, 2)
        XCTAssertEqual(TocRules.pattern(of: "第二節 摩擦")?.score, 90)
        XCTAssertEqual(TocRules.pattern(of: "Chapter 3 Cells")?.score, 95)
        XCTAssertEqual(TocRules.pattern(of: "UNIT iv review")?.level, 1)
        XCTAssertEqual(TocRules.pattern(of: "Section 2 Forces")?.level, 2)
        XCTAssertEqual(TocRules.pattern(of: "1-2 一次関数")?.score, 70)
        XCTAssertEqual(TocRules.pattern(of: "１．２ 一次関数")?.level, 2)
        XCTAssertEqual(TocRules.pattern(of: "Ⅱ 近代のヨーロッパ")?.score, 65)
        XCTAssertEqual(TocRules.pattern(of: "IV. Results")?.level, 1)
        XCTAssertEqual(TocRules.pattern(of: "1. はじめに")?.score, 55)
        XCTAssertEqual(TocRules.pattern(of: "(1) 例題")?.score, 45)
        XCTAssertEqual(TocRules.pattern(of: "（２）練習問題")?.level, 2)
        // 見出しでないもの。
        XCTAssertNil(TocRules.pattern(of: "123"))
        XCTAssertNil(TocRules.pattern(of: "2024/04/01"))
        XCTAssertNil(TocRules.pattern(of: "あ"))
        XCTAssertNil(TocRules.pattern(of: "今日はいい天気でした"))
        XCTAssertNil(TocRules.pattern(of: "1. これは番号つきの箇条書きの本文で、とても長い文になっているので見出しではありません。"))
        XCTAssertNil(TocRules.pattern(of: String(repeating: "あ", count: 61)))
        XCTAssertEqual(TocRules.levelOf("ただの題"), 1)
    }

    func testFromTextPicksHeadingLines() {
        let found = TocRules.fromText("第1章 数と式\n本文の行です\r\n(1) 展開\n")
        XCTAssertEqual(found.map(\.text), ["第1章 数と式", "(1) 展開"])
        XCTAssertEqual(found.map(\.level), [1, 2])
    }

    func testFromLinesAddsBigLinesNearTheTopAndKeepsThree() {
        let lines = [
            OcrTextLine(text: "光合成のしくみ", top: 0.05, height: 0.05),
            OcrTextLine(text: "植物は光を使って", top: 0.2, height: 0.02),
            OcrTextLine(text: "でんぷんを作る", top: 0.25, height: 0.02),
            OcrTextLine(text: "二酸化炭素と水から", top: 0.3, height: 0.02),
            OcrTextLine(text: "大きいけれど下の方", top: 0.8, height: 0.05),
        ]
        let found = TocRules.fromLines(lines)
        XCTAssertEqual(found.map(\.text), ["光合成のしくみ"])
        XCTAssertEqual(found.first?.score, 92) // 80 + (2.5 - 1.35) * 10 を四捨五入

        let many = TocRules.top([
            HeadingCandidate(text: "a", level: 1, score: 10),
            HeadingCandidate(text: "b", level: 1, score: 90),
            HeadingCandidate(text: "c", level: 1, score: 50),
            HeadingCandidate(text: "d", level: 1, score: 70),
        ])
        XCTAssertEqual(many.map(\.text), ["b", "c", "d"]) // 点数の高い3つを、ページの並びのまま
    }

    func testCandidatesOfPage() {
        var page = StudyPage.blank(id: "p")
        page.headings = ["保存した見出し"]
        page.extra["handwrittenText"] = .string("第2章 手書きの章\nメモ")
        page.textNotes = [
            TextNote(id: "t1", rect: CGRect(x: 0, y: 0, width: 100, height: 40), text: "大きな題\n本文", color: TextNote.defaultColor, fontSize: 48),
            TextNote(id: "t2", rect: CGRect(x: 0, y: 50, width: 100, height: 40), text: "小さな字", color: TextNote.defaultColor, fontSize: 20),
            TextNote(id: "t3", rect: CGRect(x: 0, y: 90, width: 100, height: 40), text: "小さな字2", color: TextNote.defaultColor, fontSize: 20),
        ]
        XCTAssertEqual(TocRules.candidates(of: page), ["保存した見出し", "第2章 手書きの章", "大きな題"])
        XCTAssertEqual(TocRules.pageText(page), "第2章 手書きの章\nメモ\n大きな題\n本文\n小さな字\n小さな字2")
    }

    func testCandidatesFromDeviceLayout() {
        var page = StudyPage.blank(id: "p")
        page.imageHeight = 1000
        let layout = PageTextLayout([
            TextLine(text: "ベクトルの内積", bounds: CGRect(x: 100, y: 40, width: 400, height: 60), chars: []),
            TextLine(text: "a・b = |a||b|cosθ", bounds: CGRect(x: 100, y: 200, width: 400, height: 20), chars: []),
            TextLine(text: "例題を解いてみよう", bounds: CGRect(x: 100, y: 240, width: 400, height: 20), chars: []),
        ])
        XCTAssertEqual(TocRules.candidates(of: page, layout: layout), ["ベクトルの内積"])
        XCTAssertTrue(TocRules.pageText(page, layout: layout).hasPrefix("ベクトルの内積"))
        // 保存された文字（txt）があれば、そちらが優先（配置の見出しは使わない）。
        page.extra["txt"] = .string("1. 保存された文字")
        XCTAssertEqual(TocRules.candidates(of: page, layout: layout), ["1. 保存された文字"])
    }

    func testNormalize() {
        XCTAssertEqual(TocRules.normalize(" Chapter  1\u{3000}A "), "chapter1a")
    }

    // MARK: 目次づくり

    func testFingerprintIsSha1Prefix() {
        XCTAssertEqual(TocBuilder.fingerprint("abc"), "a9993e3647")
    }

    func testRunningHeadersAreRemoved() {
        let inputs = (1...8).map { n in
            TocPageInput(pageID: "p\(n)", number: n, text: "x", candidates: n == 3 ? ["1. 物理基礎", "第3章 波"] : ["1. 物理基礎"])
        }
        let filtered = TocBuilder.withoutRunningHeaders(inputs)
        XCTAssertEqual(filtered[2].candidates, ["第3章 波"])
        XCTAssertTrue(filtered[0].candidates.isEmpty)
    }

    func testRuleEntriesGetStableIDs() {
        let inputs = [
            TocPageInput(pageID: "a", number: 1, text: "", candidates: ["第1章 数", "(1) 整数", "(2) 小数"]),
            TocPageInput(pageID: "b", number: 2, text: "", candidates: ["(2) 小数"]),
        ]
        let entries = TocBuilder.assignIDs(TocBuilder.ruleEntries(inputs))
        // 続けて同じ題・同じ水準の項目はまとめる。
        XCTAssertEqual(entries.map(\.title), ["第1章 数", "(1) 整数", "(2) 小数"])
        XCTAssertEqual(entries.map(\.id), ["toc-a:1:1", "toc-a:2:1", "toc-a:2:2"])
        XCTAssertEqual(entries.map(\.source), Array(repeating: TocEntry.sourceRule, count: 3))
    }

    func testParseAIReadsJSONInsideText() {
        let raw = """
        はい、目次です。
        ```json
        {"chapters":[{"title":"力と運動","level":1,"page":1,"summary":"ニュートンの法則"},
                     {"title":"摩擦","level":"2","page":"3"},
                     {"title":"範囲の外","level":1,"page":9},
                     {"title":"","level":1,"page":1}]}
        ```
        """
        let entries = TocBuilder.parseAI(raw, pageIDs: [1: "a", 3: "c"])
        XCTAssertEqual(entries?.map(\.title), ["力と運動", "摩擦"])
        XCTAssertEqual(entries?.map(\.level), [1, 2])
        XCTAssertEqual(entries?.map(\.pageID), ["a", "c"])
        XCTAssertEqual(entries?.first?.summary, "ニュートンの法則")
        XCTAssertNil(TocBuilder.parseAI("ごめんなさい", pageIDs: [1: "a"]))
        XCTAssertEqual(TocBuilder.parseAI("[{\"title\":\"A\",\"page\":1}]", pageIDs: [1: "a"])?.count, 1)
    }

    func testPromptListsPages() {
        let prompt = TocBuilder.buildPrompt([TocPageInput(pageID: "a", number: 4, text: "本文\n  の文字", candidates: ["第1章 数"])], title: "数学")
        XCTAssertTrue(prompt.contains("ノート「数学」"))
        XCTAssertTrue(prompt.contains("p.4 | 見出しの候補: 第1章 数 | 本文: 本文 の文字"))
    }

    func testMergeKeepsUserEntriesAndSkipsDismissed() {
        let doc = document(pages: 3)
        let existing = [
            TocEntry(id: "u1", title: "自分の章", pageID: "p0", source: TocEntry.sourceUser),
            TocEntry(id: "toc-p1:1:1", title: "古い章", pageID: "p1", source: TocEntry.sourceRule),
            TocEntry(id: "gone", title: "消えたページ", pageID: "x", source: TocEntry.sourceUser),
        ]
        let generated = [
            TocEntry(id: "toc-p0:1:1", title: "同じページ・同じ水準", pageID: "p0", source: TocEntry.sourceRule),
            TocEntry(id: "toc-p1:1:1", title: "新しい章", pageID: "p1", source: TocEntry.sourceRule),
            TocEntry(id: "toc-p2:1:1", title: "消した章", pageID: "p2", source: TocEntry.sourceRule),
        ]
        let merged = TocBuilder.merge(existing: existing, generated: generated, dismissed: ["toc-p2:1:1"], pages: doc.pages, regenerate: true)
        XCTAssertEqual(merged.map(\.title), ["自分の章", "新しい章"])

        // 増えた分を足すとき（作り直しでない）は、今の項目を残す。
        let added = TocBuilder.merge(existing: existing, generated: generated, dismissed: [], pages: doc.pages, regenerate: false)
        XCTAssertEqual(added.map(\.title), ["自分の章", "古い章", "消した章"])
    }

    func testBuildWithRulesWritesTocAndAddsOnlyNewPages() throws {
        var doc = document(pages: 3)
        setText(&doc, 0, "第1章 数と式\n本文")
        setText(&doc, 2, "第2章 関数\n本文")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let first = TocBuilder.buildWithRules(&doc, now: now)
        XCTAssertEqual(first.entries.map(\.title), ["第1章 数と式", "第2章 関数"])
        XCTAssertEqual(first.analyzedPages, 2)
        XCTAssertEqual(Set(doc.tocBasedOn.keys), ["p0", "p2"])
        XCTAssertNotNil(doc.tocMeta?["at"])

        // 調べるページが無ければ、変えない。
        let again = TocBuilder.buildWithRules(&doc)
        XCTAssertEqual(again.analyzedPages, 0)
        XCTAssertFalse(TocBuilder.hasNewPages(doc))

        // 本人が名前を変えた章は、作り直しでも残る。消した章は戻らない。
        let firstID = try XCTUnwrap(doc.toc.first?.id)
        doc.renameToc(id: firstID, to: "数と式")
        doc.removeToc(id: "toc-p2:1:1")
        setText(&doc, 1, "第1節 展開")
        XCTAssertTrue(TocBuilder.hasNewPages(doc))
        TocBuilder.buildWithRules(&doc, regenerate: true)
        XCTAssertEqual(TocNav.sorted(doc.toc, pages: doc.pages).map(\.title), ["数と式", "第1節 展開"])
    }

    func testBuildWithRulesUsesDeviceLayouts() {
        var doc = document(pages: 2)
        let layout = PageTextLayout([
            TextLine(text: "Unit 1 Greetings", bounds: CGRect(x: 0, y: 10, width: 300, height: 30), chars: []),
        ])
        TocBuilder.buildWithRules(&doc, layouts: ["p1": layout])
        XCTAssertEqual(doc.toc.map(\.title), ["Unit 1 Greetings"])
        XCTAssertEqual(doc.toc.first?.pageID, "p1")
    }

    func testEmptyNoteRecordsThatItWasBuilt() {
        var doc = document(pages: 2)
        XCTAssertNil(doc.tocMeta)
        TocBuilder.buildWithRules(&doc)
        XCTAssertNotNil(doc.tocMeta)
        XCTAssertTrue(doc.toc.isEmpty)
    }

    func testGenerateWithAIFallsBackToRules() async throws {
        var doc = document(pages: 2)
        setText(&doc, 0, "第1章 数")
        setText(&doc, 1, "第2章 式")
        let plan = try XCTUnwrap(TocBuilder.plan(for: doc, regenerate: false))
        struct Offline: Error {}
        let failed = await TocBuilder.generate(plan) { _ in throw Offline() }
        XCTAssertFalse(failed.usedAI)
        XCTAssertNotNil(failed.error)
        XCTAssertEqual(failed.entries.map(\.title), ["第1章 数", "第2章 式"])

        let ai = await TocBuilder.generate(plan) { _ in
            "{\"chapters\":[{\"title\":\"数と式\",\"level\":1,\"page\":1,\"summary\":\"まとめ\"}]}"
        }
        XCTAssertTrue(ai.usedAI)
        XCTAssertEqual(ai.entries.map(\.title), ["数と式"])
        XCTAssertEqual(ai.entries.first?.id, "toc-p0:1:1")
        TocBuilder.apply(ai, plan: plan, to: &doc)
        XCTAssertEqual(doc.toc.first?.summary, "まとめ")
    }

    // MARK: 読み出し

    func testCurrentChapterAndRanges() {
        var doc = document(pages: 6)
        doc.toc = [
            TocEntry(id: "c2", title: "第2章", level: 1, pageID: "p3"),
            TocEntry(id: "c1", title: "第1章", level: 1, pageID: "p0"),
            TocEntry(id: "s1", title: "第1節", level: 2, pageID: "p1"),
            TocEntry(id: "s2", title: "第2節", level: 2, pageID: "p2"),
        ]
        XCTAssertEqual(TocNav.sorted(doc.toc, pages: doc.pages).map(\.id), ["c1", "s1", "s2", "c2"])
        XCTAssertEqual(doc.currentToc(pageIndex: 0)?.id, "c1")
        XCTAssertEqual(doc.currentToc(pageIndex: 2)?.id, "s2")
        XCTAssertEqual(doc.currentToc(pageIndex: 5)?.id, "c2")
        let rows = TocRows.chapters(doc)
        XCTAssertEqual(rows.map(\.pageText), ["p.1–3", "p.2", "p.3", "p.4–6"])
        XCTAssertEqual(TocNav.range(of: doc.toc[2], toc: doc.toc, pages: doc.pages), TocRange(start: 1, end: 1))
    }

    func testRowsMixChaptersAndBookmarksInPageOrder() {
        var doc = document(pages: 3)
        doc.toc = [TocEntry(id: "c", title: "光合成", pageID: "p1", summary: "葉緑体")]
        doc.outline = [
            OutlineEntry(id: "b2", pageID: "p1", title: "大事"),
            OutlineEntry(id: "b0", pageID: "p0", title: "表紙"),
            OutlineEntry(id: "bx", pageID: "消えた", title: "x"),
        ]
        XCTAssertEqual(TocRows.all(doc).map(\.id), ["bookmark-b0", "toc-c", "bookmark-b2"])
        XCTAssertEqual(TocRows.bookmarks(doc).map(\.pageText), ["p.1", "p.2"])
        XCTAssertEqual(TocRows.filter(TocRows.all(doc), query: "葉緑").map(\.id), ["toc-c"])
        XCTAssertEqual(TocRows.filter(TocRows.all(doc), query: "  ").count, 3)
    }

    // MARK: 直す

    func testRenameRemoveRestoreSplitAndMerge() throws {
        var doc = document(pages: 4)
        doc.toc = [
            TocEntry(id: "a", title: "A", level: 1, pageID: "p0", source: TocEntry.sourceAI),
            TocEntry(id: "a1", title: "A-1", level: 2, pageID: "p1", source: TocEntry.sourceAI),
            TocEntry(id: "b", title: "B", level: 1, pageID: "p2", source: TocEntry.sourceRule),
        ]
        doc.renameToc(id: "a1", to: "  ")
        XCTAssertEqual(doc.toc[1].title, "A-1")
        doc.renameToc(id: "a1", to: " 節 ")
        XCTAssertEqual(doc.toc[1].title, "節")
        XCTAssertEqual(doc.toc[1].source, TocEntry.sourceUser)

        let removed = try XCTUnwrap(doc.removeToc(id: "b"))
        XCTAssertEqual(doc.tocDismissed, ["b"])
        doc.restoreToc(removed.entry, at: removed.index)
        XCTAssertEqual(doc.toc.map(\.id), ["a", "a1", "b"])
        XCTAssertTrue(doc.tocDismissed.isEmpty)

        let split = try XCTUnwrap(doc.splitToc(atPage: 3, title: ""))
        XCTAssertEqual(split.title, "新しい章")
        XCTAssertEqual(split.level, 1)
        XCTAssertEqual(split.pageID, "p3")
        XCTAssertEqual(split.source, TocEntry.sourceUser)

        // A と、同じ水準の次の章 B をまとめる（節は残る）。
        let merged = try XCTUnwrap(doc.mergeTocWithNext(id: "a"))
        XCTAssertEqual(merged.entry.id, "b")
        XCTAssertEqual(TocNav.sorted(doc.toc, pages: doc.pages).map(\.id), ["a", "a1", split.id])
        XCTAssertEqual(doc.toc.first { $0.id == "a" }?.source, TocEntry.sourceUser)
        XCTAssertEqual(TocRows.chapters(doc).first?.pageText, "p.1–3")
    }

    func testDismissedListIsCapped() {
        let long = (0..<StudyDocument.tocDismissedLimit).map { "x\($0)" }
        let out = StudyDocument.addingDismissed(long, id: "new")
        XCTAssertEqual(out.count, StudyDocument.tocDismissedLimit)
        XCTAssertEqual(out.last, "new")
        XCTAssertEqual(out.first, "x1")
    }

    func testBookmarksAddRemoveRestore() throws {
        var doc = document(pages: 3)
        doc.toggleBookmark(pageID: "p2")
        let added = try XCTUnwrap(doc.addBookmark(pageID: "p1", title: " 公式 "))
        XCTAssertEqual(doc.outline.map(\.title), ["公式", "ページ 3"])
        XCTAssertEqual(doc.addBookmark(pageID: "p0", title: "")?.title, "1ページ")
        XCTAssertNil(doc.addBookmark(pageID: "無い", title: "x"))
        let removed = try XCTUnwrap(doc.removeBookmark(id: added.id))
        XCTAssertEqual(removed.index, 1)
        XCTAssertEqual(doc.outline.count, 2)
        doc.restoreBookmark(removed.entry, at: removed.index)
        XCTAssertEqual(doc.outline.map(\.id)[1], added.id)
    }

    // MARK: 保存の形

    func testTocRoundTripsWithFlutterKeys() throws {
        var doc = document(pages: 1)
        doc.toc = [
            TocEntry(id: "t1", title: "章", level: 2, pageID: "p0", summary: "", source: TocEntry.sourceUser),
            TocEntry(id: "t2", title: "章2", level: 1, pageID: "p0", summary: "要約", source: TocEntry.sourceAI),
        ]
        doc.pages[0].headings = ["見出し"]
        let data = try NoteJSON.encoder().encode(doc)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let toc = try XCTUnwrap(json["toc"] as? [[String: Any]])
        XCTAssertEqual(toc[0]["lv"] as? Int, 2)
        XCTAssertEqual(toc[0]["page"] as? String, "p0")
        XCTAssertEqual(toc[0]["src"] as? String, "user")
        XCTAssertNil(toc[0]["sum"])
        XCTAssertEqual(toc[1]["sum"] as? String, "要約")
        let pages = try XCTUnwrap(json["pages"] as? [[String: Any]])
        XCTAssertEqual(pages[0]["hd"] as? [String], ["見出し"])

        let back = try NoteJSON.decoder().decode(StudyDocument.self, from: data)
        XCTAssertEqual(back.toc, doc.toc)
        XCTAssertEqual(back.pages[0].headings, ["見出し"])
    }

    func testReadsFlutterTocEntryDefaults() {
        let entry = TocEntry(json: .object(["id": .string("x"), "title": .string("T"), "page": .string("p"), "lv": .number(5)]))
        XCTAssertEqual(entry?.level, 2)
        XCTAssertEqual(entry?.source, TocEntry.sourceAI)
        XCTAssertNil(TocEntry(json: .string("x")))
    }

    // MARK: ページへ移動

    func testGoToPageTarget() {
        XCTAssertEqual(GoToPagePrompt.targetIndex(from: "3", pageCount: 10), 2)
        XCTAssertEqual(GoToPagePrompt.targetIndex(from: " ３ ", pageCount: 10), 2)
        XCTAssertEqual(GoToPagePrompt.targetIndex(from: "0", pageCount: 10), 0)
        XCTAssertEqual(GoToPagePrompt.targetIndex(from: "99", pageCount: 10), 9)
        XCTAssertEqual(GoToPagePrompt.targetIndex(from: "99999999999999999999999", pageCount: 10), 9)
        XCTAssertNil(GoToPagePrompt.targetIndex(from: "", pageCount: 10))
        XCTAssertNil(GoToPagePrompt.targetIndex(from: "3a", pageCount: 10))
        XCTAssertNil(GoToPagePrompt.targetIndex(from: "-1", pageCount: 10))
        XCTAssertNil(GoToPagePrompt.targetIndex(from: "1", pageCount: 0))
    }
}
