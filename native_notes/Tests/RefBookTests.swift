import CoreGraphics
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 参考書: ページ番号の読み取り・対応表づくり・本のページの場所・保存の形（今のアプリの ref_book.dart と同じ動き）。
@MainActor
final class RefBookTests: XCTestCase {
    func testParsePageNumber() {
        XCTAssertEqual(RefBookPageNumbers.parse("12"), 12)
        XCTAssertEqual(RefBookPageNumbers.parse("- 12 -"), 12)
        XCTAssertEqual(RefBookPageNumbers.parse("１２３"), 123)
        XCTAssertEqual(RefBookPageNumbers.parse(" ・7・ "), 7)
        XCTAssertNil(RefBookPageNumbers.parse("0"))
        XCTAssertNil(RefBookPageNumbers.parse("12345"))
        XCTAssertNil(RefBookPageNumbers.parse("第12回"))
        XCTAssertNil(RefBookPageNumbers.parse(""))
    }

    func testDetectPageNumbersNearEdges() {
        let boxes = [
            RefBookOCRBox(text: "本文の行 3", left: 0.1, top: 0.5, width: 0.3, height: 0.02),
            RefBookOCRBox(text: "34", left: 0.1, top: 0.95, width: 0.03, height: 0.02),
            RefBookOCRBox(text: "35", left: 0.85, top: 0.96, width: 0.03, height: 0.02),
            RefBookOCRBox(text: "99", left: 0.5, top: 0.4, width: 0.03, height: 0.02), // 真ん中の数字は拾わない
        ]
        XCTAssertEqual(RefBookPageNumbers.detect(boxes, spread: true), RefBookPrintedNumbers(left: 34, right: 35))
        XCTAssertEqual(RefBookPageNumbers.detect([boxes[1], boxes[3]], spread: false), RefBookPrintedNumbers(whole: 34))
        XCTAssertEqual(RefBookPageNumbers.detect(boxes, spread: true, split: 0.05), RefBookPrintedNumbers(left: nil, right: 35))
    }

    func testHalfSequence() {
        let spreads = [false, true, true]
        XCTAssertEqual(refBookHalfSequence(spreads), [
            RefBookLocation(1, 0), RefBookLocation(2, 1), RefBookLocation(2, 2), RefBookLocation(3, 1), RefBookLocation(3, 2),
        ])
        XCTAssertEqual(refBookHalfSequence(spreads, rtl: true).prefix(3), [RefBookLocation(1, 0), RefBookLocation(2, 2), RefBookLocation(2, 1)])
        XCTAssertTrue(refBookPageIsSpread(width: 2000, height: 1400))
        XCTAssertFalse(refBookPageIsSpread(width: 1240, height: 1754))
    }

    func testBuildTableEstimatesUnreadPages() {
        let reads = [
            RefBookPageRead(pdfPage: 1, spread: false, numbers: RefBookPrintedNumbers()),          // 表紙（前から数えて推定できない）
            RefBookPageRead(pdfPage: 2, spread: true, numbers: RefBookPrintedNumbers(left: 2, right: 3)),
            RefBookPageRead(pdfPage: 3, spread: true, numbers: RefBookPrintedNumbers(left: nil, right: 5)),
            RefBookPageRead(pdfPage: 4, spread: true, numbers: RefBookPrintedNumbers()),
            RefBookPageRead(pdfPage: 5, spread: true, numbers: RefBookPrintedNumbers(left: 8, right: nil)),
        ]
        let built = RefBookTable.build(reads)
        XCTAssertFalse(built.rtl)
        let table = Dictionary(uniqueKeysWithValues: built.entries.map { ($0.bookPage, $0) })
        // 表紙の前に番号が無いので、次の「2」から1つ戻して1ページ。
        XCTAssertEqual(table[1]?.location, RefBookLocation(1, 0))
        XCTAssertEqual(table[1]?.estimated, true)
        XCTAssertEqual(table[4]?.location, RefBookLocation(3, 1))
        XCTAssertEqual(table[4]?.estimated, true)
        XCTAssertEqual(table[6]?.location, RefBookLocation(4, 1))
        XCTAssertEqual(table[7]?.location, RefBookLocation(4, 2))
        XCTAssertEqual(table[8]?.estimated, false)
        XCTAssertEqual(table[9]?.location, RefBookLocation(5, 2), "最後は前から数える")
    }

    func testBuildTableLeavesGapsAndDetectsRightToLeft() {
        let gap = RefBookTable.build([
            RefBookPageRead(pdfPage: 1, spread: false, numbers: RefBookPrintedNumbers(whole: 10)),
            RefBookPageRead(pdfPage: 2, spread: false, numbers: RefBookPrintedNumbers()),
            RefBookPageRead(pdfPage: 3, spread: false, numbers: RefBookPrintedNumbers(whole: 11)),
        ])
        XCTAssertEqual(gap.entries.map(\.bookPage), [10, 11], "番号が足りないところは推定しない")

        let rtl = RefBookTable.build([
            RefBookPageRead(pdfPage: 1, spread: true, numbers: RefBookPrintedNumbers(left: 3, right: 2)),
            RefBookPageRead(pdfPage: 2, spread: true, numbers: RefBookPrintedNumbers(left: 5, right: 4)),
        ])
        XCTAssertTrue(rtl.rtl)
        XCTAssertEqual(rtl.entries.map(\.bookPage), [2, 3, 4, 5])
        XCTAssertEqual(rtl.entries.first?.location, RefBookLocation(1, RefBookLocation.right))
    }

    func testLocateUsesManualThenTableThenAnchors() {
        let spreads = [false, true, true, true]
        var book = RefBook(id: "b", name: "古文単語", noteId: "n", entries: [
            RefBookEntry(10, 2, 1), RefBookEntry(11, 2, 2), RefBookEntry(13, 3, 2),
        ])
        XCTAssertEqual(book.locate(11, spreads: spreads), RefBookLocation(2, 2))
        XCTAssertNil(book.locate(12, spreads: spreads), "表の範囲の中の抜け")
        XCTAssertTrue(book.isGap(12, spreads: spreads))
        XCTAssertNil(book.locate(20, spreads: spreads), "予備の対応も無い")

        book.entries = book.withManual(12, at: RefBookLocation(3, 1))
        XCTAssertEqual(book.locate(12, spreads: spreads), RefBookLocation(3, 1))
        XCTAssertFalse(book.isGap(12, spreads: spreads))
        XCTAssertEqual(book.entries.map(\.bookPage), [10, 11, 12, 13])
        // 手で直した行は置き換わる（増えない）。
        book.entries = book.withManual(12, at: RefBookLocation(4, 1))
        XCTAssertEqual(book.entries.filter(\.manual).count, 1)
        XCTAssertEqual(book.tableRows.first { $0.bookPage == 12 }?.location, RefBookLocation(4, 1))

        // 予備の対応（表の外）。本の20ページ = PDF 3ページ目の右。21は4ページ目の左。
        book.anchors = [RefBookAnchor(20, 3, 2)]
        XCTAssertEqual(book.locate(20, spreads: spreads), RefBookLocation(3, 2))
        XCTAssertEqual(book.locate(21, spreads: spreads), RefBookLocation(4, 1))
        XCTAssertNil(book.locate(30, spreads: spreads), "PDF の外")
        // PDF のページ数より後ろを指す行は使わない。
        XCTAssertNil(RefBook(id: "x", name: "", noteId: "", entries: [RefBookEntry(1, 9, 0)]).locate(1, spreads: spreads))
    }

    func testShifted() {
        let book = RefBook(id: "b", name: "", noteId: "n")
        let spreads = [false, true]
        XCTAssertEqual(book.shifted(RefBookLocation(1, 0), by: 1, spreads: spreads), RefBookLocation(2, 1))
        XCTAssertEqual(book.shifted(RefBookLocation(2, 1), by: 1, spreads: spreads), RefBookLocation(2, 2))
        XCTAssertNil(book.shifted(RefBookLocation(2, 2), by: 1, spreads: spreads))
        XCTAssertNil(book.shifted(RefBookLocation(1, 0), by: -1, spreads: spreads))
    }

    func testMapRoundTripMatchesFlutterShape() throws {
        let book = RefBook(id: "abc", name: "古典文法", noteId: "note1", splitPercent: 48, rtl: true,
                           entries: [RefBookEntry(1, 1, 0, estimated: true), RefBookEntry(2, 2, 1, manual: true)],
                           anchors: [RefBookAnchor(5, 3, 0), RefBookAnchor(9, 4, 2)])
        let map = book.map
        XCTAssertEqual(map["rtl"] as? Bool, true)
        XCTAssertEqual((map["entries"] as? [[Any]])?.map { $0.compactMap { $0 as? Int } }, [[1, 1, 0, 1], [2, 2, 1, 2]])
        let anchors = map["anchors"] as? [[String: Any]]
        XCTAssertNil(anchors?[0]["side"], "側が0なら書かない")
        XCTAssertEqual(anchors?[1]["side"] as? Int, 2)

        // JSON を通しても同じ本に戻る（数は Double で届いても読める）。
        let data = try JSONSerialization.data(withJSONObject: map)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(RefBook(map: decoded), book)
        let fromDouble = RefBook(map: ["id": "d", "split": 55.0, "entries": [[3.0, 4.0, 1.0]]])
        XCTAssertEqual(fromDouble.entries, [RefBookEntry(3, 4, 1)])
        XCTAssertEqual(fromDouble.splitPercent, 55)
        XCTAssertFalse(fromDouble.rtl)
    }

    func testCropHalf() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(ctx.makeImage())
        XCTAssertEqual(RefBookImage.cropHalf(image, side: RefBookLocation.left, split: 0.4)?.width, 80)
        XCTAssertEqual(RefBookImage.cropHalf(image, side: RefBookLocation.right, split: 0.4)?.width, 120)
        XCTAssertEqual(RefBookImage.cropHalf(image, side: RefBookLocation.whole)?.width, 200)
    }

    func testStoreUpsertRemoveAndKvMerge() throws {
        let suite = "RefBookTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RefBookStore(defaults: defaults)
        XCTAssertTrue(store.books.isEmpty)

        store.upsert(RefBook(id: "a", name: "A", noteId: "n1"))
        store.upsert(RefBook(id: "b", name: "B", noteId: "n2"))
        store.upsert(RefBook(id: "a", name: "A2", noteId: "n1"))
        XCTAssertEqual(store.books.map(\.name), ["A2", "B"])
        let updated = try XCTUnwrap(store.kvValue?["updated"] as? String)
        XCTAssertTrue(updated.hasSuffix("Z"))

        // 古い値は使わない。新しい値は使う。
        store.applyKv(["books": [RefBook(id: "old", name: "old", noteId: "x").map], "updated": "2000-01-01T00:00:00.000000Z"])
        XCTAssertEqual(store.books.map(\.id), ["a", "b"])
        store.applyKv(["books": [RefBook(id: "new", name: "new", noteId: "x").map], "updated": "2999-01-01T00:00:00.000000Z"])
        XCTAssertEqual(store.books.map(\.id), ["new"])

        store.remove(id: "new")
        XCTAssertTrue(store.books.isEmpty)

        store.lastUsedId = "b"
        XCTAssertEqual(store.lastUsedId, "b")
        store.lastUsedId = nil
        XCTAssertNil(store.lastUsedId)
    }

    func testBuildTableWithFakeOCR() async throws {
        let suite = "RefBookTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RefBookStore(defaults: defaults)
        var doc = StudyDocument.blank(title: "参考書")
        doc.pages = (1...3).map { i in StudyPage(id: "p\(i)", imageKey: "", imageWidth: 1240, imageHeight: 1754) }
        let book = RefBook(id: "bk", name: "本", noteId: doc.id, entries: [RefBookEntry(50, 3, 0, manual: true)])
        store.upsert(book)

        store.buildTable(book, document: doc, pageSource: FakePages(), ocr: FakeOCR(), lowPower: { false }, gapNanoseconds: 0)
        XCTAssertNotNil(store.progress["bk"])
        for _ in 0..<200 where store.progress["bk"] != nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(store.progress["bk"])
        let saved = try XCTUnwrap(store.book(id: "bk"))
        // 1ページ目は読めない → 次の「21」から戻して20。手で直した行は残る。
        XCTAssertEqual(saved.entries.map(\.bookPage), [20, 21, 22, 50])
        XCTAssertEqual(saved.entries.first?.estimated, true)
        XCTAssertEqual(saved.entries.last?.manual, true)
    }

    // MARK: 今のアプリが家のサーバーに置いた値を、そのまま読む

    /// 今のアプリ（Dart）が送った kv `refBooks` の形（数は JSON の Double で届く・null の項目・印の無い行）。
    private func flutterKv(updated: String) -> JSONValue {
        .object([
            "books": .array([
                .object([
                    "id": .string("lz8k2"),
                    "name": .string("古典文法書"),
                    "noteId": .string("note-1"),
                    "split": .number(48),
                    "rtl": .bool(true),
                    "entries": .array([
                        .array([.number(1), .number(2), .number(1), .number(0)]),
                        .array([.number(2), .number(2), .number(2), .number(1)]),
                        .array([.number(3), .number(3), .number(1), .number(2)]),
                        .array([.number(4), .number(3), .number(2)]),          // 印の無い行
                        .array([.number(5), .null, .number(1), .number(0)]),  // 読めない行は飛ばす
                    ]),
                    "anchors": .array([.object(["book": .number(10), "pdf": .number(6)]),
                                       .object(["book": .number(20), "pdf": .number(11), "side": .number(2)])]),
                ]),
                .object([
                    "id": .string("b2"),
                    "name": .string("単語帳"),
                    "noteId": .string("note-2"),
                    "rtl": .number(1),       // true ではないので右開きにしない（Dart の == true と同じ）
                    "memo": .null,           // UserDefaults に置けない null が入っていても落ちない
                ]),
                .string("本ではない値"),       // Map でないものは飛ばす
            ]),
            "updated": .string(updated),
        ])
    }

    func testApplyKvReadsFlutterValueUnchanged() throws {
        let suite = "RefBookTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RefBookStore(defaults: defaults)

        store.applyKv(json: flutterKv(updated: "2026-12-01T10:00:00.123456Z"))
        let books = store.books
        XCTAssertEqual(books.map(\.id), ["lz8k2", "b2"])
        let a = books[0]
        XCTAssertEqual(a.name, "古典文法書")
        XCTAssertEqual(a.noteId, "note-1")
        XCTAssertEqual(a.splitPercent, 48)
        XCTAssertTrue(a.rtl)
        XCTAssertEqual(a.entries, [
            RefBookEntry(1, 2, 1), RefBookEntry(2, 2, 2, estimated: true),
            RefBookEntry(3, 3, 1, manual: true), RefBookEntry(4, 3, 2),
        ])
        XCTAssertEqual(a.anchors, [RefBookAnchor(10, 6, 0), RefBookAnchor(20, 11, 2)])
        XCTAssertFalse(books[1].rtl)
        XCTAssertEqual(books[1].splitPercent, 50)
        XCTAssertEqual(store.kvValue?["updated"] as? String, "2026-12-01T10:00:00.123456Z")
        XCTAssertFalse(store.hasUnsentKv, "届いた値は送り返さない")

        // 書き戻すと、今のアプリと同じ形（行は [本, PDF, 側, 印]）。
        let sent = RefBookJSON.json(try XCTUnwrap(store.kvValue))
        let firstBook = try XCTUnwrap(SyncJSON.maps(sent["books"]).first)
        XCTAssertEqual(firstBook["entries"], .array([
            .array([.number(1), .number(2), .number(1), .number(0)]),
            .array([.number(2), .number(2), .number(2), .number(1)]),
            .array([.number(3), .number(3), .number(1), .number(2)]),
            .array([.number(4), .number(3), .number(2), .number(0)]),
        ]))
        XCTAssertEqual(firstBook["rtl"], .bool(true))
        XCTAssertEqual(firstBook["anchors"], .array([.object(["book": .number(10), "pdf": .number(6)]),
                                                     .object(["book": .number(20), "pdf": .number(11), "side": .number(2)])]))

        // 古い値・同じ時刻は使わない。消された（nil・オブジェクトでない）なら空にする。
        store.applyKv(json: .object(["books": .array([]), "updated": .string("2026-11-30T00:00:00.000000Z")]))
        XCTAssertEqual(store.books.count, 2)
        store.applyKv(json: nil)
        XCTAssertTrue(store.books.isEmpty)
    }

    func testLocalSaveMarksUnsentAndTakesJSON() throws {
        let suite = "RefBookTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RefBookStore(defaults: defaults)
        // 閉じた変数を書き換えると Swift 6 で Sendable の誤りになるので、数は箱に入れる。
        let saves = SaveCounter()
        store.onLocalSave = { saves.count += 1 }

        XCTAssertNil(store.takeUnsentKv())
        store.upsert(RefBook(id: "a", name: "A", noteId: "n", splitPercent: 52.5, rtl: false,
                             entries: [RefBookEntry(3, 1, 0, manual: true)]))
        XCTAssertEqual(saves.count, 1)
        XCTAssertTrue(store.hasUnsentKv)
        let value = try XCTUnwrap(store.takeUnsentKv())
        XCTAssertFalse(store.hasUnsentKv)
        XCTAssertNil(store.takeUnsentKv(), "1度だけ送る")
        let book = try XCTUnwrap(SyncJSON.maps(value["books"]).first)
        XCTAssertEqual(book["split"], .number(52.5))
        XCTAssertNil(book["rtl"], "右開きでなければ書かない（今のアプリと同じ）")
        XCTAssertEqual(book["entries"], .array([.array([.number(3), .number(1), .number(0), .number(2)])]))
        XCTAssertNotNil(SyncJSON.string(value["updated"]))

        // 送った値を別の端末が受け取ると、同じ本になる。
        let otherSuite = "RefBookTests-\(UUID().uuidString)"
        let otherDefaults = try XCTUnwrap(UserDefaults(suiteName: otherSuite))
        defer { otherDefaults.removePersistentDomain(forName: otherSuite) }
        let other = RefBookStore(defaults: otherDefaults)
        other.applyKv(json: value)
        XCTAssertEqual(other.books, store.books)
    }

    func testJSONBridgeKeepsBoolsAndNumbersApart() {
        XCTAssertEqual(RefBookJSON.json(true), .bool(true))
        XCTAssertEqual(RefBookJSON.json(1), .number(1))
        XCTAssertEqual(RefBookJSON.json(2.5), .number(2.5))
        XCTAssertEqual(RefBookJSON.json(["a": [1, "x"] as [Any]] as [String: Any]), .object(["a": .array([.number(1), .string("x")])]))
        XCTAssertEqual(RefBookJSON.foundation(.number(3)) as? Int, 3)
        XCTAssertEqual(RefBookJSON.foundation(.number(3.5)) as? Double, 3.5)
        XCTAssertTrue(RefBookJSON.foundation(.null) is NSNull)
        XCTAssertTrue(RefBookJSON.isTrue(true))
        XCTAssertFalse(RefBookJSON.isTrue(1))
        XCTAssertFalse(RefBookJSON.isTrue("true"))
        XCTAssertFalse(RefBookJSON.isTrue(nil))
    }

    func testSyncBridgeOnlyTakesExactKey() throws {
        let suite = "RefBookTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RefBookStore(defaults: defaults)
        let bridge = RefBookSyncBridge(store: store)
        XCTAssertEqual(RefBookSyncBridge.key, "refBooks")
        bridge.receive(key: "Extra", value: flutterKv(updated: "2026-12-01T00:00:00.000000Z"))
        XCTAssertTrue(store.books.isEmpty, "refBooksXxx は別のキー")
        bridge.receive(key: "", value: flutterKv(updated: "2026-12-01T00:00:00.000000Z"))
        XCTAssertEqual(store.books.count, 2)
        XCTAssertFalse(bridge.hasPending)
    }

    // MARK: 文法の項目 ↔ 文法書のページ

    func testLinkStoreRemembersPerEntry() throws {
        let suite = "RefBookTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let links = RefBookLinkStore(defaults: defaults)

        XCTAssertNil(links.link(kind: .kobun, title: "む(ん)"))
        links.setLink(RefBookLink(bookID: "lz8k2", page: 42), kind: .kobun, title: "む(ん)")
        links.setLink(RefBookLink(bookID: "kb", page: 7), kind: .kanbun, title: "む(ん)")
        XCTAssertEqual(links.link(kind: .kobun, title: "む(ん)"), RefBookLink(bookID: "lz8k2", page: 42))
        XCTAssertEqual(links.link(kind: .kanbun, title: "む(ん)")?.page, 7, "辞典が違えば別の項目")
        XCTAssertNil(links.link(kind: .kobun, title: "べし"))

        // 保存は小さな JSON（{"kobun|む(ん)": {"book": …, "page": …}}）。
        let data = try XCTUnwrap(defaults.data(forKey: RefBookLinkStore.key))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        XCTAssertEqual(json["kobun|む(ん)"]?["book"] as? String, "lz8k2")
        XCTAssertEqual(json["kobun|む(ん)"]?["page"] as? Int, 42)

        // 変える・外す。0ページ以下や本の無い結びつきは外すのと同じ。
        links.setLink(RefBookLink(bookID: "lz8k2", page: 43), kind: .kobun, title: "む(ん)")
        XCTAssertEqual(links.link(kind: .kobun, title: "む(ん)")?.page, 43)
        links.setLink(RefBookLink(bookID: "lz8k2", page: 0), kind: .kobun, title: "む(ん)")
        XCTAssertNil(links.link(kind: .kobun, title: "む(ん)"))
        links.setLink(nil, kind: .kanbun, title: "む(ん)")
        XCTAssertTrue(links.all.isEmpty)
        XCTAssertNil(defaults.data(forKey: RefBookLinkStore.key))

        // 参考書の登録（kv refBooks）には触らない。
        XCTAssertNil(defaults.object(forKey: RefBookStore.key))
    }

    func testPasteHandlersShowToolbarForRefBookOnly() {
        XCTAssertFalse(KobunPasteHandlers().hasToolbar)
        let refOnly = KobunPasteHandlers(refBookSheet: { _ in UIViewController() })
        XCTAssertTrue(refOnly.hasToolbar)
        XCTAssertFalse(refOnly.canPaste, "貼るボタン（表・文字）は出さない")
        let request = RefBookSheetRequest(initialBookID: "b", initialPage: 42)
        XCTAssertEqual(request.initialPage, 42)
        XCTAssertNil(request.onPasted)
    }

    func testLinkLabel() {
        let link = RefBookLink(bookID: "b", page: 42)
        XCTAssertEqual(link.label(bookName: "古典文法書"), "文法書 p.42（古典文法書）")
        XCTAssertEqual(link.label(bookName: nil), "文法書 p.42（登録が消えた本）")
        XCTAssertEqual(RefBookLinkStore.entryKey(kind: .kanbun, title: "未"), "kanbun|未")
    }
}

/// 保存の知らせの数（onLocalSave から数える）。
@MainActor
private final class SaveCounter {
    var count = 0
}

/// ページの id の数字を、そのまま画像の幅にして返す（文字認識の偽物が読む）。
private struct FakePages: RefBookPageImageLoading {
    func image(of page: StudyPage, maxPixel: Int) -> CGImage? {
        let n = Int(page.id.dropFirst()) ?? 1
        let ctx = CGContext(data: nil, width: n, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        return ctx?.makeImage()
    }
}

/// 1ページ目は何も読めず、2ページ目以降は下の端に「19 + ページ」を読む。
private struct FakeOCR: RefBookTextRecognizing {
    func recognize(_ image: CGImage) -> [RefBookOCRBox]? {
        guard image.width > 1 else { return [] }
        return [RefBookOCRBox(text: "\(19 + image.width)", left: 0.45, top: 0.95, width: 0.05, height: 0.02)]
    }
}
