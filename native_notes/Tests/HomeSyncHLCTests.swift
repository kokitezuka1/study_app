import XCTest
@testable import PrintNoteNotes

/// 同期の土台: HLC（版の時計）と、JSON の指紋・文字の並び（今のアプリの Dart と同じ値になること）。
final class HomeSyncHLCTests: XCTestCase {
    /// 手で進める時計。
    private final class ManualTime: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int64
        init(_ ms: Int64) { value = ms }
        var ms: Int64 {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ v: String) { lock.withLock { list.append(v) } }
        var values: [String] { lock.withLock { list } }
    }

    private func clock(_ device: String, _ time: ManualTime) -> HybridLogicalClock {
        HybridLogicalClock(device: device, now: { time.ms })
    }

    func testFormatIsZeroPaddedAndSortsAsText() {
        XCTAssertEqual(HybridLogicalClock.format(1_700_000_000_123, 7, "dA"), "1700000000123-0007-dA")
        XCTAssertEqual(HybridLogicalClock.format(5, 0, "x"), "0000000000005-0000-x")
        XCTAssertEqual(HybridLogicalClock.fromMillis(42), "0000000000042-0000-legacy")
        // 版が無い "0" は、どの版より古い。
        XCTAssertLessThan(SyncJSON.compare(HybridLogicalClock.zero, HybridLogicalClock.fromMillis(0)), 0)
    }

    func testTickIsStrictlyIncreasingEvenWhenTimeStandsStill() {
        let time = ManualTime(1_000)
        let c = clock("a", time)
        XCTAssertEqual(c.current, HybridLogicalClock.zero)
        let v1 = c.tick()
        let v2 = c.tick()
        let v3 = c.tick()
        XCTAssertEqual(v1, "0000000001000-0000-a")
        XCTAssertEqual(v2, "0000000001000-0001-a")
        XCTAssertLessThan(SyncJSON.compare(v1, v2), 0)
        XCTAssertLessThan(SyncJSON.compare(v2, v3), 0)
        time.ms = 2_000
        XCTAssertEqual(c.tick(), "0000000002000-0000-a")
    }

    func testTickDoesNotGoBackWhenTheClockGoesBack() {
        let time = ManualTime(5_000)
        let c = clock("a", time)
        let before = c.tick()
        time.ms = 1_000
        let after = c.tick()
        XCTAssertGreaterThan(SyncJSON.compare(after, before), 0)
        XCTAssertEqual(HybridLogicalClock.millisOf(after), 5_000)
    }

    func testCounterOverflowMovesToTheNextMillisecond() {
        let time = ManualTime(10)
        let c = clock("a", time)
        c.restore("0000000000010-9999-b")
        XCTAssertEqual(c.tick(), "0000000000011-0000-a")
    }

    func testObserveMakesLaterTicksBiggerThanTheRemoteVersion() {
        let time = ManualTime(1_000)
        let c = clock("a", time)
        let advanced = Recorder()
        c.onAdvance = { v in advanced.add(v) }
        let remote = "0000000009000-0003-b"
        c.observe(remote)
        let next = c.tick()
        XCTAssertGreaterThan(SyncJSON.compare(next, remote), 0)
        XCTAssertEqual(next, "0000000009000-0004-a")
        // 古い版を受け取っても戻らない。
        c.observe("0000000000001-0000-b")
        XCTAssertEqual(c.current, next)
        XCTAssertEqual(advanced.values.count, 2)
    }

    func testParseRejectsMalformedVersions() {
        XCTAssertNil(HybridLogicalClock.parse(nil))
        XCTAssertNil(HybridLogicalClock.parse("0"))
        XCTAssertNil(HybridLogicalClock.parse("123-0000-a"))
        XCTAssertNil(HybridLogicalClock.parse("000000000001x-0000-a"))
        XCTAssertNil(HybridLogicalClock.parse("0000000000010-00000-a"))
        let parsed = HybridLogicalClock.parse("0000000000010-0002-dev-1")
        XCTAssertEqual(parsed?.ms, 10)
        XCTAssertEqual(parsed?.counter, 2)
        XCTAssertEqual(parsed?.device, "dev-1")
        XCTAssertEqual(HybridLogicalClock.millisOf("bad"), 0)
    }

    func testRestoreIgnoresOlderValues() {
        let time = ManualTime(1)
        let c = clock("a", time)
        c.restore("0000000000500-0001-a")
        c.restore("0000000000100-0000-a")
        XCTAssertEqual(c.current, "0000000000500-0001-a")
    }

    func testSameMillisecondDifferentDevicesOrderByDevice() {
        XCTAssertLessThan(SyncJSON.compare("0000000000500-0001-a", "0000000000500-0001-b"), 0)
        XCTAssertLessThan(SyncJSON.compare("0000000000500-0001-z", "0000000000500-0002-a"), 0)
    }

    // MARK: 文字の並びと指紋

    func testCompareUsesUTF16OrderLikeDart() {
        XCTAssertEqual(SyncJSON.compare("a", "a"), 0)
        XCTAssertLessThan(SyncJSON.compare("a", "ab"), 0)
        XCTAssertLessThan(SyncJSON.compare("B", "a"), 0)
        // U+FF5E（全角チルダ）は、サロゲートの絵文字（D83D…）より大きい（UTF-16 の並び）。
        XCTAssertGreaterThan(SyncJSON.compare("～", "😀"), 0)
    }

    func testDartStringOfValues() {
        XCTAssertEqual(SyncJSON.dartString(.number(3)), "3")
        XCTAssertEqual(SyncJSON.dartString(.number(2.5)), "2.5")
        XCTAssertEqual(SyncJSON.dartString(nil), "null")
        XCTAssertEqual(SyncJSON.dartString(.null), "null")
        XCTAssertEqual(SyncJSON.dartString(.string("x")), "x")
        XCTAssertEqual(SyncJSON.dartString(.bool(true)), "true")
    }

    private func value(_ json: String) -> JSONValue {
        try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    /// 期待値は Dart の _FingerprintHasher と同じ手順で計算した値。
    func testFingerprintMatchesDartValues() {
        XCTAssertEqual(jsonFingerprint(value(#"{"b":[1,2.5,"あ",true,null],"a":{"x":1}}"#)),
                       "f1:4a4147486d02a91ab5f5273e24eeb36d")
        XCTAssertEqual(jsonFingerprint(nil as JSONValue?), "f1:af945a43048c679bd7fabfe20daf293c")
        XCTAssertEqual(jsonFingerprint(.string("v")), "f1:be461e596ebbc856e14eefff3c3c4ccf")
        XCTAssertEqual(jsonFingerprint(value("[-3, 0.1]")), "f1:95005c5baf3ade2815c2a7fea00413fb")
    }

    func testFingerprintIgnoresKeyOrderAndNumberSpelling() {
        let a = value(#"{"a":{"x":1},"b":[1,2.5,"あ",true,null]}"#)
        let b = value(#"{"b":[1.0,2.5,"あ",true,null],"a":{"x":1.0}}"#)
        XCTAssertEqual(jsonFingerprint(a), jsonFingerprint(b))
        XCTAssertNotEqual(jsonFingerprint(value(#"{"a":1}"#)), jsonFingerprint(value(#"{"a":"1"}"#)))
        XCTAssertNotEqual(jsonFingerprint(value("[1,2]")), jsonFingerprint(value("[2,1]")))
        XCTAssertNotEqual(jsonFingerprint(value("true")), jsonFingerprint(value("1")))
    }

    // MARK: 送り直しの待ち時間

    func testBackoffDoublesUpToTheMaximum() {
        let b = SyncBackoff(base: 15, maximum: 300)
        XCTAssertEqual(b.delay(attempt: 0), 0)
        XCTAssertEqual(b.delay(attempt: 1), 15)
        XCTAssertEqual(b.delay(attempt: 2), 30)
        XCTAssertEqual(b.delay(attempt: 3), 60)
        XCTAssertEqual(b.delay(attempt: 6), 300)
        XCTAssertEqual(b.delay(attempt: 100), 300)
    }
}
