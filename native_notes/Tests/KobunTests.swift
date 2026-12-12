import UIKit
import XCTest
@testable import PrintNoteNotes

/// 古典文法・漢文の句形の辞典（読み込み・検索・活用の引き方・貼る形）と、学習ガイドの読み書き。
@MainActor
final class KobunGrammarTests: XCTestCase {
    private var kobun: KobunDictionary { KobunDictionary.load(.kobun) }
    private var kanbun: KobunDictionary { KobunDictionary.load(.kanbun) }

    func testBundledDictionariesLoad() {
        XCTAssertEqual(kobun.categories, ["助動詞", "敬語", "識別", "助詞"])
        XCTAssertEqual(kobun.entries.count, 41)
        XCTAssertEqual(kobun.entries.filter { $0.category == "助動詞" }.count, 28)
        XCTAssertEqual(kanbun.categories.count, 8)
        XCTAssertEqual(kanbun.entries.count, 54)
        // 並び順が id に入る。
        XCTAssertEqual(kobun.entries.map(\.id), Array(0..<41))
        XCTAssertEqual(KobunDictionary.shared(.kobun).entries.count, 41)
    }

    func testConjugationTableOfAuxiliary() throws {
        let entry = try XCTUnwrap(kobun.entry(named: "る"))
        let table = try XCTUnwrap(entry.tables.first)
        XCTAssertTrue(table.isConjugationTable)
        XCTAssertEqual(table.header.count, 9)
        XCTAssertEqual(table.rows, [["る", "未然形(四段・ナ変・ラ変)", "れ", "れ", "る", "るる", "るれ", "れよ", "下二段型"]])
        XCTAssertEqual(entry.tables[1].caption, "意味と見分け方")
        XCTAssertEqual(entry.tables[1].rows.count, 4)
        XCTAssertEqual(entry.keywords.first, "助動詞")
    }

    func testFindVerbConjugation() throws {
        let zu = try XCTUnwrap(kobun.conjugation(of: "ず"))
        XCTAssertEqual(zu.connection, "未然形")
        XCTAssertEqual(zu.kind, "特殊型")
        XCTAssertEqual(zu.forms, ["○", "ず", "ず", "ぬ", "ね", "○"])
        XCTAssertEqual(zu.form("連体形"), "ぬ")
        XCTAssertNil(zu.form("未然形"), "○ は無い形")
        XCTAssertEqual(zu.extraRows, [KobunConjugation.Row(label: "(補助活用)", forms: ["ざら", "ざり", "○", "ざる", "ざれ", "ざれ"])])

        // 「む(ん)」は「む」でも「ん」でも引ける。
        let mu = try XCTUnwrap(kobun.conjugation(of: "む"))
        XCTAssertEqual(mu.word, "む(ん)")
        XCTAssertEqual(mu.kind, "四段型")
        XCTAssertEqual(mu.form("已然形"), "め")
        XCTAssertEqual(kobun.conjugation(of: "ん")?.word, "む(ん)")
        // カタカナでも引ける。
        XCTAssertEqual(kobun.conjugation(of: "ヌ")?.form("連体形"), "ぬる")

        // 識別の「なり」ではなく、活用表のある助動詞の「なり」。
        XCTAssertEqual(kobun.conjugation(of: "なり")?.word, "なり(推定・伝聞)")
        XCTAssertNil(kobun.conjugation(of: "敬語の種類と敬意の方向"))
        XCTAssertNil(kobun.conjugation(of: "存在しない語"))
    }

    func testFormsMatchingFindsWhichAuxiliary() {
        let nuru = kobun.formsMatching("ぬる")
        XCTAssertTrue(nuru.contains { $0.entry.title == "ぬ" && $0.formName == "連体形" })
        let zari = kobun.formsMatching("ざり")
        XCTAssertTrue(zari.contains { $0.entry.title == "ず" && $0.formName == "連用形" })
        XCTAssertTrue(kobun.formsMatching("○").isEmpty)
    }

    func testSearchRanksTitleFirst() {
        XCTAssertEqual(kobun.search("む").first?.title, "む(ん)")
        XCTAssertEqual(kobun.search("ム").first?.title, "む(ん)", "カタカナとひらがなを同じに見る")
        XCTAssertEqual(kobun.search("ぬ").prefix(2).map(\.title), ["ぬ", "ぬ・ね"])
        XCTAssertEqual(kobun.search("ぬ 識別").prefix(2).map(\.title), ["ぬ・ね", "ぬ"])
        XCTAssertEqual(kobun.search("ぬ\u{3000}識別").first?.title, "ぬ・ね", "全角の空白でも区切る")
        XCTAssertEqual(Set(kobun.search("たり").prefix(2).map(\.title)), ["たり(完了)", "たり(断定)"])
        XCTAssertTrue(kobun.search("推量").allSatisfy { KobunSearch.normalize($0.haystack).contains("推量") })
        XCTAssertTrue(kobun.search("みつからないことば").isEmpty)
    }

    func testSearchWithCategoryAndEmptyQuery() {
        XCTAssertEqual(kobun.search("").count, 41)
        XCTAssertEqual(kobun.search("", category: "敬語").count, 6)
        XCTAssertTrue(kobun.search("む", category: "敬語").isEmpty)
    }

    func testKanbunSearch() {
        XCTAssertEqual(kanbun.search("いまだ").map(\.title), ["未", "再読文字のまとめ"])
        XCTAssertEqual(kanbun.search("未").first?.title, "未")
        XCTAssertEqual(kanbun.search("反語").first?.title, "反語の形")
        let mada = kanbun.entry(named: "未")
        XCTAssertEqual(mada?.previewTable, 0)
        XCTAssertEqual(mada?.tables.map(\.caption), ["句形と読み", "例文"])
    }

    func testPreviewAndPasteText() throws {
        let ru = try XCTUnwrap(kobun.entry(named: "る"))
        // 最後の表（意味と見分け方）の1列目。
        XCTAssertEqual(ru.preview, "自発・可能・受身・尊敬")
        let text = ru.pasteText
        XCTAssertTrue(text.hasPrefix("【る】\n活用表\n基本形　接続　未然形"))
        XCTAssertTrue(text.contains("\nる　未然形(四段・ナ変・ラ変)　れ　れ　る　るる　るれ　れよ　下二段型"))
        let zu = try XCTUnwrap(kobun.entry(named: "ず"))
        XCTAssertTrue(zu.pasteText.hasSuffix("\n「ぬ」「ね」の直前が連用形なら完了「ぬ」。→ 識別「ぬ・ね」"))
    }

    func testNormalize() {
        XCTAssertEqual(KobunSearch.normalize("タリ (完了)\n"), "たり(完了)")
        XCTAssertEqual(KobunSearch.normalize("ABC　d"), "abcd")
    }

    func testDecodeFromJSONText() throws {
        let json = """
        {"categories": ["x"], "entries": [
          {"category": "x", "title": "あ", "keywords": ["い"], "tables": [{"caption": "c", "header": ["h"], "rows": [["r"]]}]}
        ]}
        """
        let dict = try KobunDictionary.decode(Data(json.utf8), kind: .kobun)
        XCTAssertEqual(dict.entries.first?.notes, [])
        XCTAssertEqual(dict.entries.first?.previewTable, -1)
        XCTAssertEqual(dict.search("い").count, 1)
    }

    func testIsClassicalNote() {
        XCTAssertTrue(isClassicalNote(title: "古文単語", group: ""))
        XCTAssertTrue(isClassicalNote(title: "第3回", group: "国語/古典/単語"))
        XCTAssertFalse(isClassicalNote(title: "化学", group: "理科/化学"))
    }

    func testTableLayoutFitsWidth() throws {
        let entry = try XCTUnwrap(kobun.entry(named: "ず"))
        let layout = KobunTableLayout.make(entry.tables[0], width: 600, style: .paper)
        XCTAssertEqual(layout.columnWidths.count, 9)
        XCTAssertEqual(layout.columnWidths.reduce(0, +), 600, accuracy: 0.5)
        XCTAssertEqual(layout.rowHeights.count, 3, "見出しと2行")
        XCTAssertGreaterThan(layout.height, 0)
    }

    func testRenderedImageSize() throws {
        let entry = try XCTUnwrap(kobun.entry(named: "む"))
        let image = KobunTableImage.render(entry, layoutWidth: 760, scale: 2)
        XCTAssertEqual(image.size.width, 760, accuracy: 0.5)
        XCTAssertEqual(image.scale, 2)
        XCTAssertGreaterThan(image.size.height, 100)
        XCTAssertNotNil(image.pngData())
    }

    func testPasteGeometry() {
        let page = CGSize(width: 1240, height: 1754)
        let r = KobunPaste.imageRect(aspect: 2, center: CGPoint(x: 1200, y: 10), pageSize: page)
        XCTAssertEqual(r.width, 868, accuracy: 0.5)
        XCTAssertEqual(r.height, 434, accuracy: 0.5)
        XCTAssertEqual(r.maxX, 1240, accuracy: 0.5, "ページの中に寄せる")
        XCTAssertEqual(r.minY, 0, accuracy: 0.5)
        let tall = KobunPaste.imageRect(aspect: 0.25, center: CGPoint(x: 620, y: 877), pageSize: page)
        XCTAssertEqual(tall.height, 1754 * 0.6, accuracy: 0.5, "高さはページの60%まで")

        let note = KobunPaste.textNote(text: "【る】\n活用表", center: CGPoint(x: 620, y: 1700), pageSize: page, fontSize: 36)
        XCTAssertEqual(note.rect.width, 744, accuracy: 0.5)
        XCTAssertLessThanOrEqual(note.rect.maxY, 1754.5)
        XCTAssertGreaterThan(note.rect.height, 36)
    }
}

@MainActor
final class StudyGuideTests: XCTestCase {
    private func document(guides: FlutterJSON) -> StudyDocument {
        var doc = StudyDocument.blank(title: "古文")
        doc.extra[StudyGuide.extraKey] = guides
        return doc
    }

    func testReadGuidesFromNoteJSON() throws {
        let doc = document(guides: .array([
            .object(["id": .string("g1"), "content": .string("# 助動詞のまとめ\n本文"), "created": .string("2026-11-04T10:20:30.123456"), "scope": .string("document")]),
            .object(["id": .string("g2"), "content": .string("- a"), "created": .string("2026-11-05T08:00:00.000"), "scope": .string("page"), "pageIndex": .number(2)]),
            .object(["content": .string("id が無いものは読まない")]),
        ]))
        let guides = StudyGuide.list(in: doc)
        XCTAssertEqual(guides.map(\.id), ["g1", "g2"])
        XCTAssertEqual(guides[0].scopeLabel, "全ページ")
        XCTAssertEqual(guides[0].headline, "助動詞のまとめ")
        XCTAssertEqual(guides[1].scopeLabel, "3ページ目")
        XCTAssertEqual(guides[1].scope, .page)
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: guides[0].createdAt)
        XCTAssertEqual([comps.year, comps.month, comps.day, comps.hour, comps.minute], [2026, 11, 4, 10, 20])
    }

    func testRemoveAndAddKeepOthers() throws {
        let other: FlutterJSON = .object(["id": .string("keep"), "content": .string("x"), "created": .string("2026-01-01T00:00:00.000"), "scope": .string("document"), "unknown": .bool(true)])
        let doc = document(guides: .array([
            .object(["id": .string("drop"), "content": .string("y"), "created": .string("2026-01-01T00:00:00.000"), "scope": .string("document")]),
            other,
        ]))
        let removed = StudyGuide.removing("drop", from: doc)
        XCTAssertEqual(removed.extra[StudyGuide.extraKey], .array([other]), "ほかの学習ガイドは読んだまま残す")

        let added = StudyGuide.adding(StudyGuide(id: "new", content: "z", createdAt: Date(), scope: .page, pageIndex: 0), to: removed)
        let list = StudyGuide.list(in: added)
        XCTAssertEqual(list.map(\.id), ["keep", "new"])
        XCTAssertEqual(list[1].pageIndex, 0)
    }

    func testDateRoundTrip() throws {
        let date = Date(timeIntervalSince1970: 1_790_000_000.25)
        let text = StudyGuide.formatDate(date)
        XCTAssertEqual(text.count, "2026-09-21T12:00:00.250000".count)
        let back = try XCTUnwrap(StudyGuide.parseDate(text))
        XCTAssertEqual(back.timeIntervalSince1970, date.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertNotNil(StudyGuide.parseDate("2026-11-04T10:20:30Z"))
    }

    func testMarkdownLineHelpers() {
        XCTAssertEqual(StudyGuideMarkdown.headingLevel("## 見出し"), 2)
        XCTAssertNil(StudyGuideMarkdown.headingLevel("#ハッシュタグ"))
        XCTAssertEqual(StudyGuideMarkdown.bulletText("- 項目"), "項目")
        XCTAssertEqual(StudyGuideMarkdown.bulletText("- [x] 済み"), "☑ 済み")
        XCTAssertNil(StudyGuideMarkdown.bulletText("-5度"))
        XCTAssertEqual(StudyGuideMarkdown.numberedText("12. 十二")?.number, 12)
        XCTAssertEqual(StudyGuideMarkdown.numberedText("3) 三")?.text, "三")
        XCTAssertNil(StudyGuideMarkdown.numberedText("2026年"))
    }

    func testMarkdownRendersBoldAndHeadings() {
        let text = StudyGuideMarkdown.render("# 題\n本文の**大事**なところ\n- 箇条\n```\ncode\n```")
        XCTAssertTrue(text.string.contains("題\n"))
        XCTAssertTrue(text.string.contains("本文の大事なところ"))
        XCTAssertFalse(text.string.contains("**"))
        XCTAssertTrue(text.string.contains("•  箇条"))
        XCTAssertTrue(text.string.contains("code\n"))
        let range = (text.string as NSString).range(of: "大事")
        let font = text.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
        XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains(.traitBold) ?? false)
    }
}
