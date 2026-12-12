import XCTest
@testable import PrintNoteNotes

/// ノートの CRDT（今のアプリの doc_crdt.dart と同じ規則）: 版の付け方、混ぜ方（可換・結合的・冪等）、
/// 消した印（墓石）、並び（z）、古い端末のデータの取り込み。
final class DocCRDTTests: XCTestCase {
    private final class ManualTime: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int64
        init(_ ms: Int64) { value = ms }
        var ms: Int64 {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    private func obj(_ json: String) -> JSONObject {
        guard case .object(let o) = try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else {
            fatalError("not an object")
        }
        return o
    }

    private func clock(_ device: String, at ms: Int64) -> (HybridLogicalClock, ManualTime) {
        let time = ManualTime(ms)
        return (HybridLogicalClock(device: device, now: { time.ms }), time)
    }

    private let sample = """
    {"id":"n1","title":"化学","created":"2026-12-01T00:00:00.000Z","updated":"2026-12-01T00:00:00.000Z",
     "pages":[{"id":"p1","img":"","w":1000,"h":1400,
               "strokes":[{"id":"s1","color":1,"width":2,"pts":[0,0,1,1]},{"id":"s2","color":2,"width":2,"pts":[5,5]}]},
              {"id":"p2","img":"","w":1000,"h":1400,"strokes":[]}]}
    """

    private func pages(_ doc: JSONObject) -> [JSONObject] { SyncJSON.maps(doc["pages"]) }
    private func page(_ doc: JSONObject, _ id: String) -> JSONObject? { pages(doc).first { SyncJSON.string($0["id"]) == id } }
    private func strokes(_ doc: JSONObject, _ pageID: String) -> [JSONObject] { SyncJSON.maps(page(doc, pageID)?["strokes"]) }
    private func strokeIDs(_ doc: JSONObject, _ pageID: String) -> [String] { strokes(doc, pageID).compactMap { SyncJSON.string($0["id"]) } }
    private func stroke(_ doc: JSONObject, _ pageID: String, _ id: String) -> JSONObject? {
        strokes(doc, pageID).first { SyncJSON.string($0["id"]) == id }
    }

    /// ページ p のストロークの配列を書き換えたノート。
    private func withStrokes(_ doc: JSONObject, _ pageID: String, _ change: (inout [JSONObject]) -> Void) -> JSONObject {
        var out = doc
        out["pages"] = SyncJSON.list(pages(doc).map { p in
            guard SyncJSON.string(p["id"]) == pageID else { return p }
            var copy = p
            var list = SyncJSON.maps(p["strokes"])
            change(&list)
            copy["strokes"] = SyncJSON.list(list)
            return copy
        })
        return out
    }

    private func stamped(at ms: Int64 = 1_000, device: String = "a") -> JSONObject {
        let (c, _) = clock(device, at: ms)
        return DocCRDT.stamp(obj(sample), basis: nil, clock: c)
    }

    // MARK: 版を付ける

    func testStampWithoutBasisVersionsEverything() {
        let doc = stamped()
        let v = "0000000001000-0000-a"
        XCTAssertEqual(SyncJSON.string(page(doc, "p1")?["v"]), v)
        XCTAssertEqual(SyncJSON.number(page(doc, "p1")?["z"]), 0)
        XCTAssertEqual(SyncJSON.number(page(doc, "p2")?["z"]), 1)
        XCTAssertEqual(strokes(doc, "p1").map { SyncJSON.string($0["v"]) }, [v, v])
        XCTAssertEqual(strokes(doc, "p1").map { SyncJSON.number($0["z"]) }, [0, 1])
        let mv = SyncJSON.stringMap(doc["mv"])
        XCTAssertEqual(mv["title"], v)
        XCTAssertEqual(mv["id"], v)
        XCTAssertNil(mv["pages"])
        XCTAssertNil(mv["updated"])
        // 部品の一覧は5つとも持つ（今のアプリと同じ形）。
        for key in DocCRDT.elementKeys { XCTAssertNotNil(page(doc, "p1")?[key], key) }
        XCTAssertNil(doc["pagesGone"])
    }

    func testStampUnchangedKeepsEveryVersionAndDoesNotTick() {
        let (c, time) = clock("a", at: 1_000)
        let first = DocCRDT.stamp(obj(sample), basis: nil, clock: c)
        time.ms = 9_000
        let again = DocCRDT.stamp(first, basis: first, clock: c)
        XCTAssertEqual(again, first)
        XCTAssertEqual(c.current, "0000000001000-0000-a")
    }

    func testStampVersionsOnlyTheEditedStroke() {
        let base = stamped()
        let edited = withStrokes(base, "p1") { list in list[0]["pts"] = .array([.number(9), .number(9)]) }
        let (c, _) = clock("a", at: 2_000)
        let doc = DocCRDT.stamp(edited, basis: base, clock: c)
        XCTAssertEqual(SyncJSON.string(stroke(doc, "p1", "s1")?["v"]), "0000000002000-0000-a")
        XCTAssertEqual(SyncJSON.string(stroke(doc, "p1", "s2")?["v"]), "0000000001000-0000-a")
        // ページの設定は変わっていない。
        XCTAssertEqual(SyncJSON.string(page(doc, "p1")?["v"]), "0000000001000-0000-a")
    }

    func testStampRemovedStrokeLeavesATombstone() {
        let base = stamped()
        let edited = withStrokes(base, "p1") { list in _ = list.removeLast() }
        let (c, _) = clock("a", at: 3_000)
        let doc = DocCRDT.stamp(edited, basis: base, clock: c)
        XCTAssertEqual(strokeIDs(doc, "p1"), ["s1"])
        XCTAssertEqual(SyncJSON.stringMap(page(doc, "p1")?["gone"]), ["s2": "0000000003000-0000-a"])
    }

    func testStampRemovedPageLeavesPagesGone() {
        let base = stamped()
        var edited = base
        edited["pages"] = SyncJSON.list(pages(base).filter { SyncJSON.string($0["id"]) == "p1" })
        let (c, _) = clock("a", at: 3_000)
        let doc = DocCRDT.stamp(edited, basis: base, clock: c)
        XCTAssertEqual(SyncJSON.stringMap(doc["pagesGone"]), ["p2": "0000000003000-0000-a"])
    }

    func testStampMovesOnlyTheReorderedStroke() {
        var three = obj(sample)
        three = withStrokes(three, "p1") { list in list.append(["id": .string("s3"), "pts": .array([])]) }
        let (c, time) = clock("a", at: 1_000)
        let base = DocCRDT.stamp(three, basis: nil, clock: c)
        let moved = withStrokes(base, "p1") { list in let first = list.removeFirst(); list.append(first) } // s2, s3, s1
        time.ms = 4_000
        let doc = DocCRDT.stamp(moved, basis: base, clock: c)
        XCTAssertEqual(strokeIDs(doc, "p1"), ["s2", "s3", "s1"])
        XCTAssertEqual(SyncJSON.number(stroke(doc, "p1", "s1")?["z"]), 3)
        XCTAssertEqual(SyncJSON.string(stroke(doc, "p1", "s1")?["v"]), "0000000004000-0000-a")
        XCTAssertEqual(SyncJSON.string(stroke(doc, "p1", "s2")?["v"]), "0000000001000-0000-a")
        XCTAssertEqual(SyncJSON.number(stroke(doc, "p1", "s3")?["z"]), 2)
    }

    func testAssignZKeepsTheLongestIncreasingRunAndFillsGaps() {
        let r = DocCRDT.assignZ(["a", "x", "b"], ["a": 0, "b": 1])
        XCTAssertEqual(r.z, ["a": 0, "x": 0.5, "b": 1])
        XCTAssertTrue(r.moved.isEmpty)
        let r2 = DocCRDT.assignZ(["b", "c", "a"], ["a": 0, "b": 1, "c": 2])
        XCTAssertEqual(r2.z["a"], 3)
        XCTAssertEqual(r2.moved, ["a"])
        let r3 = DocCRDT.assignZ(["n", "a"], ["a": 5])
        XCTAssertEqual(r3.z["n"], 4)
        XCTAssertEqual(DocCRDT.assignZ(["p", "q"], [:]).z, ["p": 0, "q": 1])
    }

    // MARK: 混ぜる

    func testConcurrentAddsOnTwoDevicesKeepBoth() {
        let base = stamped()
        let (ca, _) = clock("a", at: 2_000)
        let (cb, _) = clock("b", at: 2_000)
        let a = DocCRDT.stamp(withStrokes(base, "p1") { $0.append(["id": .string("s3")]) }, basis: base, clock: ca)
        let b = DocCRDT.stamp(withStrokes(base, "p1") { $0.append(["id": .string("s4")]) }, basis: base, clock: cb)
        let ab = DocCRDT.mergeDoc(a, b)
        let ba = DocCRDT.mergeDoc(b, a)
        XCTAssertEqual(ab, ba)
        XCTAssertEqual(Set(strokeIDs(ab, "p1")), ["s1", "s2", "s3", "s4"])
        XCTAssertEqual(DocCRDT.mergeDoc(ab, a), ab)
        XCTAssertEqual(DocCRDT.mergeDoc(ab, ab), ab)
    }

    func testDeleteWinsOverAStaleCopy() {
        let base = stamped()
        let (c, _) = clock("a", at: 2_000)
        let deleted = DocCRDT.stamp(withStrokes(base, "p1") { _ = $0.removeFirst() }, basis: base, clock: c)
        for merged in [DocCRDT.mergeDoc(deleted, base), DocCRDT.mergeDoc(base, deleted)] {
            XCTAssertEqual(strokeIDs(merged, "p1"), ["s2"])
            XCTAssertEqual(SyncJSON.stringMap(page(merged, "p1")?["gone"])["s1"], "0000000002000-0000-a")
        }
    }

    func testEditNewerThanTheDeleteRevivesTheStroke() {
        let base = stamped()
        let (ca, _) = clock("a", at: 2_000)
        let (cb, _) = clock("b", at: 3_000)
        let deleted = DocCRDT.stamp(withStrokes(base, "p1") { _ = $0.removeFirst() }, basis: base, clock: ca)
        let edited = DocCRDT.stamp(withStrokes(base, "p1") { $0[0]["color"] = .number(7) }, basis: base, clock: cb)
        let merged = DocCRDT.mergeDoc(deleted, edited)
        XCTAssertEqual(SyncJSON.number(stroke(merged, "p1", "s1")?["color"]), 7)
        XCTAssertNil(page(merged, "p1")?["gone"])
        XCTAssertEqual(merged, DocCRDT.mergeDoc(edited, deleted))
    }

    func testConcurrentEditsTheNewerVersionWins() {
        let base = stamped()
        let (ca, _) = clock("a", at: 2_000)
        let (cb, _) = clock("b", at: 3_000)
        let a = DocCRDT.stamp(withStrokes(base, "p1") { $0[0]["color"] = .number(10) }, basis: base, clock: ca)
        let b = DocCRDT.stamp(withStrokes(base, "p1") { $0[0]["color"] = .number(20) }, basis: base, clock: cb)
        XCTAssertEqual(SyncJSON.number(stroke(DocCRDT.mergeDoc(a, b), "p1", "s1")?["color"]), 20)
        XCTAssertEqual(SyncJSON.number(stroke(DocCRDT.mergeDoc(b, a), "p1", "s1")?["color"]), 20)
    }

    func testMergeIsAssociative() {
        let base = stamped()
        let (ca, _) = clock("a", at: 2_000)
        let (cb, _) = clock("b", at: 2_500)
        let (cc, _) = clock("c", at: 3_000)
        var titled = base
        titled["title"] = .string("化学（直した）")
        let a = DocCRDT.stamp(titled, basis: base, clock: ca)
        let b = DocCRDT.stamp(withStrokes(base, "p1") { _ = $0.removeLast() }, basis: base, clock: cb)
        var withPage = base
        withPage["pages"] = SyncJSON.list(pages(base) + [["id": .string("p3"), "w": .number(10), "h": .number(10)]])
        let c = DocCRDT.stamp(withPage, basis: base, clock: cc)
        let left = DocCRDT.mergeDoc(DocCRDT.mergeDoc(a, b), c)
        let right = DocCRDT.mergeDoc(a, DocCRDT.mergeDoc(b, c))
        let shuffled = DocCRDT.mergeDoc(DocCRDT.mergeDoc(c, a), b)
        XCTAssertEqual(left, right)
        XCTAssertEqual(left, shuffled)
        XCTAssertEqual(SyncJSON.string(left["title"]), "化学（直した）")
        XCTAssertEqual(strokeIDs(left, "p1"), ["s1"])
        XCTAssertEqual(pages(left).compactMap { SyncJSON.string($0["id"]) }, ["p1", "p2", "p3"])
    }

    func testPagesGoneRemovesThePageAndNewerPageRevives() {
        let base = stamped()
        var removed = base
        removed["pages"] = SyncJSON.list([pages(base)[0]])
        let (c, _) = clock("a", at: 2_000)
        let a = DocCRDT.stamp(removed, basis: base, clock: c)
        let merged = DocCRDT.mergeDoc(base, a)
        XCTAssertEqual(pages(merged).count, 1)
        XCTAssertNotNil(SyncJSON.stringMap(merged["pagesGone"])["p2"])
    }

    func testOldTombstonesAreCollected() {
        let base = stamped(at: 1_000)
        let (c, _) = clock("a", at: 2_000)
        let deleted = DocCRDT.stamp(withStrokes(base, "p1") { _ = $0.removeFirst() }, basis: base, clock: c)
        let kept = DocCRDT.mergeDoc(deleted, base, gcBeforeMs: 1_500)
        XCTAssertNotNil(page(kept, "p1")?["gone"])
        let collected = DocCRDT.mergeDoc(deleted, base, gcBeforeMs: 5_000)
        XCTAssertNil(page(collected, "p1")?["gone"])
        XCTAssertEqual(DocCRDT.gcBefore(now: Date(timeIntervalSince1970: 100 * 24 * 3600)),
                       40 * 24 * 3600 * 1000)
    }

    func testMetaFieldWithTheNewerVersionWins() {
        let base = stamped()
        var renamed = base
        renamed["title"] = .string("新しい題")
        let (c, _) = clock("b", at: 5_000)
        let b = DocCRDT.stamp(renamed, basis: base, clock: c)
        XCTAssertEqual(SyncJSON.string(DocCRDT.mergeDoc(base, b)["title"]), "新しい題")
        XCTAssertEqual(SyncJSON.string(DocCRDT.mergeDoc(b, base)["title"]), "新しい題")
        XCTAssertEqual(SyncJSON.stringMap(DocCRDT.mergeDoc(base, b)["mv"])["title"], "0000000005000-0000-b")
    }

    func testRemovableMetaFieldDeletionIsVersioned() {
        var start = obj(sample)
        start["favorite"] = .bool(true)
        let (c, time) = clock("a", at: 1_000)
        let base = DocCRDT.stamp(start, basis: nil, clock: c)
        var unfav = base
        unfav["favorite"] = nil
        time.ms = 2_000
        let a = DocCRDT.stamp(unfav, basis: base, clock: c)
        XCTAssertEqual(SyncJSON.stringMap(a["mv"])["favorite"], "0000000002000-0000-a")
        XCTAssertNil(DocCRDT.mergeDoc(base, a)["favorite"])
        XCTAssertNil(DocCRDT.mergeDoc(a, base)["favorite"])
    }

    func testListFieldsMergePerItemWithTimeOrder() {
        var start = obj(sample)
        start["reviews"] = .array([.object(["sid": .string("k1"), "pid": .string("p1"), "at": .string("2026-12-02")])])
        let (c, time) = clock("a", at: 1_000)
        let base = DocCRDT.stamp(start, basis: nil, clock: c)
        var a = base
        a["reviews"] = .array((SyncJSON.array(base["reviews"]) ?? [])
            + [.object(["sid": .string("k2"), "pid": .string("p1"), "at": .string("2026-12-01")])])
        time.ms = 2_000
        let stampedA = DocCRDT.stamp(a, basis: base, clock: c)
        var b = base
        b["reviews"] = .array([])
        let (cb, _) = clock("b", at: 3_000)
        let stampedB = DocCRDT.stamp(b, basis: base, clock: cb)
        XCTAssertEqual(SyncJSON.stringMap(SyncJSON.object(stampedB["metaGone"])?["reviews"]).keys.first, "k1|p1|2026-12-02")
        let merged = DocCRDT.mergeDoc(stampedA, stampedB)
        XCTAssertEqual(merged, DocCRDT.mergeDoc(stampedB, stampedA))
        let reviews = SyncJSON.maps(merged["reviews"])
        XCTAssertEqual(reviews.compactMap { SyncJSON.string($0["sid"]) }, ["k2"])
    }

    func testLegacyPagesWithoutZKeepTheirOrder() {
        let a = obj(#"{"id":"n","title":"t","pages":[{"id":"x"},{"id":"y"},{"id":"z"}]}"#)
        let merged = DocCRDT.mergeDoc(a, obj(#"{"pages":[]}"#))
        XCTAssertEqual(pages(merged).compactMap { SyncJSON.string($0["id"]) }, ["x", "y", "z"])
        XCTAssertEqual(pages(merged).compactMap { SyncJSON.number($0["z"]) }, [0, 1, 2])
    }

    // MARK: 古い端末のデータ

    func testAdoptLegacyPageVersionsChangedElementsWithTheSendTime() {
        let local = page(stamped(), "p1")!
        let remote = obj(#"{"id":"p1","img":"","w":1000,"h":1400,"strokes":[{"id":"s1","color":99,"width":2,"pts":[0,0,1,1]},{"id":"s2","color":2,"width":2,"pts":[5,5]},{"id":"s9"}]}"#)
        let adopted = DocCRDT.adoptLegacyPage(remote, local: local, editedMs: 7_000)
        let list = SyncJSON.maps(adopted["strokes"])
        XCTAssertEqual(SyncJSON.string(list[0]["v"]), HybridLogicalClock.fromMillis(7_000))
        XCTAssertEqual(SyncJSON.string(list[1]["v"]), "0000000001000-0000-a")
        XCTAssertNil(list[2]["v"])
        // 設定は同じなので、手元の版。
        XCTAssertEqual(SyncJSON.string(adopted["v"]), "0000000001000-0000-a")
        XCTAssertEqual(DocCRDT.adoptLegacyPage(remote, local: nil, editedMs: 1), remote)
    }

    func testAdoptLegacyMetaVersionsChangedFields() {
        let local = stamped()
        let remote = obj(#"{"id":"n1","title":"別の題","created":"2026-12-01T00:00:00.000Z"}"#)
        let adopted = DocCRDT.adoptLegacyMeta(remote, local: local, editedMs: 8_000)
        let mv = SyncJSON.stringMap(adopted["mv"])
        XCTAssertEqual(mv["title"], HybridLogicalClock.fromMillis(8_000))
        XCTAssertNil(mv["id"])
    }

    // MARK: そのほか

    func testMaxVersionAndAlignBasis() {
        let base = stamped()
        let (c, _) = clock("z", at: 9_000)
        let deleted = DocCRDT.stamp(withStrokes(base, "p1") { _ = $0.removeFirst() }, basis: base, clock: c)
        XCTAssertEqual(DocCRDT.maxVersion(deleted), "0000000009000-0000-z")
        XCTAssertNil(DocCRDT.maxVersion(obj(sample)))

        // 画面の内容（版なし）に、保存されている版を引き継ぐ。
        let aligned = DocCRDT.alignBasis(obj(sample), stored: base)
        XCTAssertEqual(SyncJSON.string(stroke(aligned, "p1", "s1")?["v"]), "0000000001000-0000-a")
        XCTAssertEqual(SyncJSON.stringMap(aligned["mv"])["title"], "0000000001000-0000-a")
    }

    func testKeyOfUsesIdOrContent() {
        XCTAssertEqual(DocCRDT.keyOf("reviews", ["id": .string("r1")]), "r1")
        XCTAssertEqual(DocCRDT.keyOf("chat", ["created": .string("t"), "role": .string("user")]), "t|user")
        XCTAssertEqual(DocCRDT.keyOf("toc", ["title": .string("x")]), jsonFingerprint(["title": .string("x")] as JSONObject))
    }
}
