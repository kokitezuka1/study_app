import XCTest
@testable import PrintNoteNotes

/// 録音の形（今のアプリと同じキー）、保存先、時刻の計算。
@MainActor
final class RecordingTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("recording-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func json(_ text: String) -> Data { Data(text.utf8) }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private var tokyo: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }

    // MARK: NoteRecording の JSON

    func testDecodesFlutterMapAndKeepsUnknownKeys() throws {
        let data = json(#"{"id":"1733900000123456","doc":"abc","file":"abc_1733900000123.m4a","at":1733900000123,"ms":65432,"page":2,"title":"英語","future":{"x":"y"}}"#)
        let recording = try JSONDecoder().decode(NoteRecording.self, from: data)
        XCTAssertEqual(recording.id, "1733900000123456")
        XCTAssertEqual(recording.docID, "abc")
        XCTAssertEqual(recording.fileName, "abc_1733900000123.m4a")
        XCTAssertEqual(recording.startedAtMilliseconds, 1_733_900_000_123)
        XCTAssertEqual(recording.durationMilliseconds, 65_432)
        XCTAssertEqual(recording.duration, 65.432, accuracy: 0.0001)
        XCTAssertEqual(recording.pageIndex, 2)
        XCTAssertEqual(recording.title, "英語")
        XCTAssertEqual(recording.extra["future"], .object(["x": .string("y")]))

        let back = try object(JSONEncoder().encode(recording))
        XCTAssertEqual(back["id"] as? String, "1733900000123456")
        XCTAssertEqual(back["doc"] as? String, "abc")
        XCTAssertEqual(back["file"] as? String, "abc_1733900000123.m4a")
        XCTAssertEqual((back["at"] as? NSNumber)?.int64Value, 1_733_900_000_123)
        XCTAssertEqual((back["ms"] as? NSNumber)?.intValue, 65_432)
        XCTAssertEqual((back["page"] as? NSNumber)?.intValue, 2)
        XCTAssertEqual(back["title"] as? String, "英語")
        XCTAssertNotNil(back["future"])
    }

    func testIntegersAreWrittenWithoutDecimals() throws {
        let recording = NoteRecording(
            id: "1", docID: "d", fileName: "d_1.m4a",
            startedAt: NoteRecording.date(milliseconds: 1_733_900_000_123),
            durationMilliseconds: 1000, pageIndex: 0
        )
        let text = String(decoding: try JSONEncoder().encode(recording), as: UTF8.self)
        XCTAssertTrue(text.contains(#""at":1733900000123"#), text)
        XCTAssertTrue(text.contains(#""ms":1000"#), text)
        XCTAssertFalse(text.contains("title"), "名前が無ければ title は書かない（Dart と同じ）")
    }

    func testDefaultsLikeDartFromMap() throws {
        let recording = try JSONDecoder().decode(NoteRecording.self, from: json(#"{"file":"x.m4a","at":1000}"#))
        XCTAssertEqual(recording.id, "x.m4a", "id が無ければファイル名")
        XCTAssertEqual(recording.docID, "")
        XCTAssertEqual(recording.durationMilliseconds, 0)
        XCTAssertEqual(recording.pageIndex, 0)
        XCTAssertNil(recording.title)
    }

    func testInvalidEntriesAreSkipped() throws {
        let data = json(#"[{"file":"a.m4a","at":1},{"at":2},{"file":"c.m4a","at":"soon"},{"file":"d.m4a","at":4.0}]"#)
        let list = try JSONDecoder().decode([LenientRecording].self, from: data).compactMap(\.value)
        XCTAssertEqual(list.map(\.fileName), ["a.m4a", "d.m4a"])
    }

    func testIDAndFileNameMatchDart() {
        let date = NoteRecording.date(milliseconds: 1_733_900_000_123)
        XCTAssertEqual(NoteRecording.makeFileName(docID: "note1", startedAt: date), "note1_1733900000123.m4a")
        XCTAssertEqual(NoteRecording.makeID(startedAt: date), "1733900000123000")
    }

    func testFormat() {
        XCTAssertEqual(NoteRecording.format(0), "00:00")
        XCTAssertEqual(NoteRecording.format(65.9), "01:05")
        XCTAssertEqual(NoteRecording.format(3599), "59:59")
        XCTAssertEqual(NoteRecording.format(3723), "1:02:03")
        XCTAssertEqual(NoteRecording.format(-3), "00:00")
        XCTAssertEqual(NoteRecording.format(.nan), "00:00")
    }

    func testDisplayTitles() {
        // 2024-12-11 09:05 (JST)
        let date = NoteRecording.date(milliseconds: 1_733_875_500_000)
        var recording = NoteRecording(id: "1", docID: "d", fileName: "f.m4a", startedAt: date, durationMilliseconds: 0, pageIndex: 0)
        XCTAssertEqual(recording.displayTitle(calendar: tokyo), "12/11 9:05")
        XCTAssertEqual(recording.detailTitle(calendar: tokyo), "12/11 の録音")
        recording.title = "化学の授業"
        XCTAssertEqual(recording.displayTitle(calendar: tokyo), "化学の授業")
        XCTAssertEqual(recording.detailTitle(calendar: tokyo), "化学の授業")
    }

    // MARK: 保存先

    private func sample(_ id: String, doc: String = "doc1", at ms: Int, title: String? = nil) -> NoteRecording {
        NoteRecording(id: id, docID: doc, fileName: "\(doc)_\(ms).m4a", startedAt: NoteRecording.date(milliseconds: ms),
                      durationMilliseconds: 5000, pageIndex: 1, title: title)
    }

    func testStoreAddsNewestFirstAndPersists() throws {
        let store = RecordingStore(directory: directory)
        var saved: [String] = []
        store.onSaved = { saved.append($0.id) }
        store.add(sample("a", at: 1_000))
        store.add(sample("b", at: 3_000))
        store.add(sample("c", doc: "doc2", at: 2_000))
        XCTAssertEqual(store.recordings(docID: "doc1").map(\.id), ["b", "a"])
        XCTAssertEqual(saved, ["a", "b", "c"])
        store.flush()

        let reopened = RecordingStore(directory: directory)
        XCTAssertEqual(reopened.recordings(docID: "doc1").map(\.id), ["b", "a"])
        XCTAssertEqual(reopened.recordings(docID: "doc2").map(\.id), ["c"])
        XCTAssertEqual(reopened.allRecordings().count, 3)

        // 形は Hive の箱と同じ { ノートの id: [Map] }。
        let raw = try object(Data(contentsOf: directory.appendingPathComponent("note_recordings.json")))
        let list = try XCTUnwrap(raw["doc1"] as? [[String: Any]])
        XCTAssertEqual(Set(list.compactMap { $0["id"] as? String }), ["a", "b"])
    }

    func testStoreReadsFlutterShapedIndexAndSkipsBrokenEntries() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let text = #"{"doc1":[{"id":"x","doc":"doc1","file":"doc1_5.m4a","at":5,"ms":10,"page":0},{"broken":true}],"doc2":[]}"#
        try json(text).write(to: directory.appendingPathComponent("note_recordings.json"))
        let store = RecordingStore(directory: directory)
        XCTAssertEqual(store.recordings(docID: "doc1").map(\.id), ["x"])
        XCTAssertTrue(store.recordings(docID: "doc2").isEmpty)
    }

    func testRenameAndClearTitle() {
        let store = RecordingStore(directory: directory)
        var updated: [String?] = []
        store.onUpdated = { updated.append($0.title) }
        store.add(sample("a", at: 1_000))
        XCTAssertEqual(store.rename(id: "a", to: "  数学  ")?.title, "数学")
        XCTAssertEqual(store.recording(id: "a")?.title, "数学")
        XCTAssertNil(store.rename(id: "a", to: "   ")?.title)
        XCTAssertNil(store.rename(id: "missing", to: "x"))
        XCTAssertEqual(updated, ["数学", nil])
    }

    func testDeleteRemovesFileAndInsight() throws {
        let store = RecordingStore(directory: directory)
        let recording = sample("a", at: 1_000)
        try Data([1, 2, 3]).write(to: store.fileURL(for: recording))
        store.add(recording)
        store.storeInsight(id: "a", RecordingInsight(segments: [], summary: "", transcribedAt: Date(), summarizedAt: nil))
        var deleted: [String] = []
        var insightDeleted: [String] = []
        store.onDeleted = { deleted.append($0.id) }
        store.onInsightDeleted = { insightDeleted.append($0) }

        store.delete(recording)
        XCTAssertFalse(store.hasFile(recording))
        XCTAssertTrue(store.recordings(docID: "doc1").isEmpty)
        XCTAssertFalse(store.insight(id: "a").hasTranscript)
        XCTAssertEqual(deleted, ["a"])
        XCTAssertEqual(insightDeleted, ["a"])
    }

    func testDeleteAllForNote() {
        let store = RecordingStore(directory: directory)
        store.add(sample("a", at: 1_000))
        store.add(sample("b", at: 2_000))
        store.add(sample("c", doc: "doc2", at: 3_000))
        store.deleteAll(docID: "doc1")
        XCTAssertTrue(store.recordings(docID: "doc1").isEmpty)
        XCTAssertEqual(store.recordings(docID: "doc2").map(\.id), ["c"])
    }

    func testRemoteRecordingsReplaceAndRemove() {
        let store = RecordingStore(directory: directory)
        store.add(sample("a", at: 1_000))
        store.putRemote(sample("a", at: 1_000, title: "届いた名前"))
        store.putRemote(sample("r", at: 9_000))
        XCTAssertEqual(store.recordings(docID: "doc1").map(\.id), ["r", "a"])
        XCTAssertEqual(store.recording(id: "a")?.title, "届いた名前")
        store.removeRemote(id: "r")
        XCTAssertEqual(store.recordings(docID: "doc1").map(\.id), ["a"])
    }

    func testAddExternal() throws {
        let store = RecordingStore(directory: directory)
        let now = NoteRecording.date(milliseconds: 1_733_900_000_123)
        let saved = try store.addExternal(docID: "doc1", data: Data([9]), fileExtension: "mp3", title: "Podcast", duration: 12.5, now: now)
        XCTAssertEqual(saved.fileName, "doc1_1733900000123.mp3")
        XCTAssertEqual(saved.durationMilliseconds, 12_500)
        XCTAssertEqual(saved.title, "Podcast")
        XCTAssertTrue(store.hasFile(saved))
    }

    func testEnsureLocalFileUsesFetchWhenMissing() async throws {
        let store = RecordingStore(directory: directory)
        let recording = sample("a", at: 1_000)
        do {
            _ = try await store.ensureLocalFile(recording)
            XCTFail("取ってくる口が無ければ失敗する")
        } catch {
            XCTAssertTrue(error is RecordingStoreError)
        }
        store.fetchRemote = { _ in Data([7, 7]) }
        let url = try await store.ensureLocalFile(recording)
        XCTAssertEqual(try Data(contentsOf: url), Data([7, 7]))
    }

    // MARK: 文字起こし・要約の形

    func testInsightDecodesBothKeyStylesAndSkipsEmptyText() throws {
        let data = json(##"{"segments":[{"s":0,"e":1500,"t":" こんにちは "},{"start":1500,"end":3000.9,"text":"二つ目"},{"s":3000,"e":4000,"t":"  "}],"summary":"# 要点","transcribedAt":1733900000000,"summarizedAt":null}"##)
        let insight = try JSONDecoder().decode(RecordingInsight.self, from: data)
        XCTAssertEqual(insight.segments, [
            TranscriptSegment(startMilliseconds: 0, endMilliseconds: 1500, text: "こんにちは"),
            TranscriptSegment(startMilliseconds: 1500, endMilliseconds: 3000, text: "二つ目"),
        ])
        XCTAssertEqual(insight.summary, "# 要点")
        XCTAssertTrue(insight.hasTranscript)
        XCTAssertTrue(insight.hasSummary)
        XCTAssertNil(insight.summarizedAt)
        XCTAssertEqual(insight.plainText, "こんにちは\n二つ目")
        XCTAssertEqual(insight.timedText, "[00:00] こんにちは\n[00:01] 二つ目")
    }

    func testInsightEncodesNullDatesLikeDart() throws {
        let insight = RecordingInsight(
            segments: [TranscriptSegment(startMilliseconds: 10, endMilliseconds: 20, text: "a")],
            summary: "", transcribedAt: NoteRecording.date(milliseconds: 5_000), summarizedAt: nil
        )
        let back = try object(JSONEncoder().encode(insight))
        XCTAssertEqual((back["transcribedAt"] as? NSNumber)?.intValue, 5_000)
        XCTAssertTrue(back["summarizedAt"] is NSNull)
        XCTAssertEqual(back["summary"] as? String, "")
        let segments = try XCTUnwrap(back["segments"] as? [[String: Any]])
        XCTAssertEqual((segments.first?["s"] as? NSNumber)?.intValue, 10)
        XCTAssertEqual((segments.first?["e"] as? NSNumber)?.intValue, 20)
        XCTAssertEqual(segments.first?["t"] as? String, "a")
    }

    func testNonMapInsightIsEmpty() throws {
        let insight = try JSONDecoder().decode(RecordingInsight.self, from: json("[1,2]"))
        XCTAssertEqual(insight, RecordingInsight())
    }

    func testEditedAtAndRemoteMerge() {
        let older = NoteRecording.date(milliseconds: 1_000)
        let newer = NoteRecording.date(milliseconds: 2_000)
        let local = RecordingInsight(segments: [], summary: "x", transcribedAt: older, summarizedAt: newer)
        XCTAssertEqual(local.editedAt, newer)
        XCTAssertFalse(RecordingInsight.shouldAcceptRemote(local: local, remoteEditedMilliseconds: 1_500), "手元の方が新しい")
        XCTAssertTrue(RecordingInsight.shouldAcceptRemote(local: local, remoteEditedMilliseconds: 3_000))
        XCTAssertTrue(RecordingInsight.shouldAcceptRemote(local: local, remoteEditedMilliseconds: 0), "時刻が無ければ受け取る")
        XCTAssertTrue(RecordingInsight.shouldAcceptRemote(local: RecordingInsight(), remoteEditedMilliseconds: 1))
    }

    func testStorePutRemoteInsight() {
        let store = RecordingStore(directory: directory)
        let local = RecordingInsight(segments: [], summary: "手元", transcribedAt: NoteRecording.date(milliseconds: 5_000), summarizedAt: nil)
        store.storeInsight(id: "a", local)
        store.putRemoteInsight(id: "a", RecordingInsight(summary: "古い"), editedMilliseconds: 1_000)
        XCTAssertEqual(store.insight(id: "a").summary, "手元")
        store.putRemoteInsight(id: "a", RecordingInsight(summary: "新しい"), editedMilliseconds: 9_000)
        XCTAssertEqual(store.insight(id: "a").summary, "新しい")
        store.putRemoteInsight(id: "a", nil)
        XCTAssertEqual(store.insight(id: "a"), RecordingInsight())
    }

    // MARK: 時刻の計算

    func testSplitIntoSentencesDistributesTimeByLength() {
        let segment = TranscriptSegment(startMilliseconds: 0, endMilliseconds: 6000, text: "今日は晴れ。明日は雨？")
        let split = TranscriptTiming.splitIntoSentences([segment])
        // 6文字と5文字: 6000 × 6/11 = 3272.7ms → 3272ms（Dart の Duration と同じく切り捨て）。
        XCTAssertEqual(split, [
            TranscriptSegment(startMilliseconds: 0, endMilliseconds: 3272, text: "今日は晴れ。"),
            TranscriptSegment(startMilliseconds: 3272, endMilliseconds: 6000, text: "明日は雨？"),
        ])
    }

    func testSplitKeepsSingleSentenceAndTrims() {
        let one = TranscriptSegment(startMilliseconds: 100, endMilliseconds: 900, text: "ひとつだけ。")
        XCTAssertEqual(TranscriptTiming.splitIntoSentences([one]), [one])
        XCTAssertEqual(TranscriptTiming.splitSentences("A! B?  C"), ["A!", "B?", "C"])
        XCTAssertEqual(TranscriptTiming.splitSentences("。。"), ["。", "。"])
    }

    func testCurrentSegmentIndex() {
        let segments = [
            TranscriptSegment(startMilliseconds: 0, endMilliseconds: 2000, text: "a"),
            TranscriptSegment(startMilliseconds: 2000, endMilliseconds: 4000, text: "b"),
            TranscriptSegment(startMilliseconds: 5000, endMilliseconds: 6000, text: "c"),
        ]
        XCTAssertEqual(TranscriptTiming.currentIndex(in: segments, at: 1.0), 0)
        XCTAssertEqual(TranscriptTiming.currentIndex(in: segments, at: 2.0), 1)
        XCTAssertEqual(TranscriptTiming.currentIndex(in: segments, at: 4.5), 1, "次の始まりまでは前の行")
        XCTAssertEqual(TranscriptTiming.currentIndex(in: segments, at: 5.5), 2)
        XCTAssertNil(TranscriptTiming.currentIndex(in: segments, at: 6.5), "最後の行は終わりまで")
        // 長さ0の行（次が同じ時刻）は、終わり＋1秒まで。
        let zero = [TranscriptSegment(startMilliseconds: 1000, endMilliseconds: 1000, text: "x")]
        XCTAssertEqual(TranscriptTiming.currentIndex(in: zero, at: 1.9), 0)
        XCTAssertNil(TranscriptTiming.currentIndex(in: zero, at: 2.0))
        XCTAssertNil(TranscriptTiming.currentIndex(in: [], at: 1))
    }

    func testGroupWordsSplitsOnGapsAndPunctuation() {
        typealias W = RecordingTranscriber.Word
        let words = [
            W(text: "今日", timestamp: 0.0, duration: 0.4),
            W(text: "は", timestamp: 0.4, duration: 0.2),
            W(text: "晴れ。", timestamp: 0.6, duration: 0.5),
            W(text: "明日", timestamp: 1.2, duration: 0.3),
            W(text: "も", timestamp: 2.6, duration: 0.2),
        ]
        let segments = RecordingTranscriber.groupWords(words)
        XCTAssertEqual(segments, [
            TranscriptSegment(startMilliseconds: 0, endMilliseconds: 1100, text: "今日は晴れ。"),
            TranscriptSegment(startMilliseconds: 1200, endMilliseconds: 1500, text: "明日"),
            TranscriptSegment(startMilliseconds: 2600, endMilliseconds: 2800, text: "も"),
        ])
    }

    func testRecordingClockSkipsPausedTime() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var clock = RecordingClock()
        XCTAssertFalse(clock.isStarted)
        XCTAssertEqual(clock.elapsed(at: t0), 0)
        clock.start(at: t0)
        XCTAssertEqual(clock.elapsed(at: t0.addingTimeInterval(4)), 4)
        clock.pause(at: t0.addingTimeInterval(10))
        XCTAssertTrue(clock.isPaused)
        XCTAssertEqual(clock.elapsed(at: t0.addingTimeInterval(14)), 10)
        clock.pause(at: t0.addingTimeInterval(12))
        XCTAssertEqual(clock.elapsed(at: t0.addingTimeInterval(14)), 10, "2回止めても変わらない")
        clock.resume(at: t0.addingTimeInterval(15))
        XCTAssertFalse(clock.isPaused)
        XCTAssertEqual(clock.elapsed(at: t0.addingTimeInterval(20)), 15)
        XCTAssertEqual(clock.startedAt, t0)
        clock.reset()
        XCTAssertFalse(clock.isStarted)
        clock.resume(at: t0)
        XCTAssertFalse(clock.isStarted, "始めていなければ再開しない")
    }

    func testPlaybackMath() {
        XCTAssertEqual(PlaybackMath.clamp(-3, duration: 10), 0)
        XCTAssertEqual(PlaybackMath.clamp(12, duration: 10), 10)
        XCTAssertEqual(PlaybackMath.clamp(12, duration: 0), 12)
        XCTAssertEqual(PlaybackMath.clamp(.infinity, duration: 10), 0)
        XCTAssertEqual(PlaybackMath.skip(from: 5, by: -15, duration: 60), 0)
        XCTAssertEqual(PlaybackMath.skip(from: 50, by: 15, duration: 60), 60)
        XCTAssertEqual(PlaybackMath.skip(from: 20, by: 15, duration: 60), 35)
        XCTAssertEqual(PlaybackMath.remainingLabel(current: 20, duration: 83), "-01:03")
        XCTAssertEqual(PlaybackMath.fraction(current: 30, duration: 120), 0.25, accuracy: 0.0001)
        XCTAssertEqual(PlaybackMath.fraction(current: 30, duration: 0), 0)
        XCTAssertEqual(PlaybackMath.rateLabel(1), "1×")
        XCTAssertEqual(PlaybackMath.rateLabel(1.5), "1.5×")
        XCTAssertEqual(PlaybackMath.rateLabel(0.75), "0.75×")
    }

    func testLevelNormalization() {
        XCTAssertEqual(RecordingLevel.normalized(decibels: -160), 0)
        XCTAssertEqual(RecordingLevel.normalized(decibels: -50), 0)
        XCTAssertEqual(RecordingLevel.normalized(decibels: -25), 0.5, accuracy: 0.0001)
        XCTAssertEqual(RecordingLevel.normalized(decibels: 3), 1)
        XCTAssertEqual(RecordingLevel.normalized(decibels: .nan), 0)
    }

    func testExportFileName() {
        let date = NoteRecording.date(milliseconds: 1_733_875_500_000) // 2024-12-11 09:05 JST
        var recording = NoteRecording(id: "1", docID: "d", fileName: "d_1.m4a", startedAt: date, durationMilliseconds: 0, pageIndex: 0)
        XCTAssertEqual(RecordingExportName.fileName(for: recording, noteTitle: "化学/基礎", calendar: tokyo), "化学 基礎 2024-12-11 9.05.m4a")
        XCTAssertEqual(RecordingExportName.fileName(for: recording, noteTitle: "  ", calendar: tokyo), "録音 2024-12-11 9.05.m4a")
        recording.title = "第3回: 酸と塩基"
        XCTAssertEqual(RecordingExportName.fileName(for: recording, noteTitle: "化学", calendar: tokyo), "第3回  酸と塩基.m4a")
        XCTAssertEqual(RecordingExportName.sanitized("..."), "録音")
    }

    func testPlainFromMarkdown() {
        let markdown = "## 要点\n- **酸**は H+ を出す\n  * `pH` が下がる\n普通の文"
        XCTAssertEqual(plainFromMarkdown(markdown), "【要点】\n・酸は H+ を出す\n  ・pH が下がる\n普通の文")
    }

    // MARK: 文字起こしを進める係

    func testTranscribeStoresSegmentsAndClearsSummary() async throws {
        let store = RecordingStore(directory: directory)
        let recording = sample("a", at: 1_000)
        try Data([1]).write(to: store.fileURL(for: recording))
        store.add(recording)
        store.storeInsight(id: "a", RecordingInsight(summary: "古い要約"))

        let insights = RecordingInsights()
        insights.storeOverride = store
        insights.transcriber = { _ in [TranscriptSegment(startMilliseconds: 0, endMilliseconds: 1000, text: "はい")] }
        await insights.transcribe(recording)

        let result = store.insight(id: "a")
        XCTAssertEqual(result.segments.map(\.text), ["はい"])
        XCTAssertEqual(result.summary, "", "文字起こしし直したら古い要約は消す")
        XCTAssertTrue(result.hasTranscript)
        XCTAssertEqual(insights.stage(of: "a"), .idle)
        XCTAssertNil(insights.error(of: "a"))
        XCTAssertEqual(insights.statusLabel(for: recording), "文字起こしあり")
    }

    func testTranscribeReportsErrorsAndEmptyResults() async throws {
        let store = RecordingStore(directory: directory)
        let recording = sample("a", at: 1_000)
        try Data([1]).write(to: store.fileURL(for: recording))
        store.add(recording)

        let insights = RecordingInsights()
        insights.storeOverride = store
        insights.transcriber = { _ in throw RecordingTranscriber.TranscriptionError.notAuthorized }
        await insights.transcribe(recording)
        XCTAssertEqual(insights.error(of: "a"), RecordingTranscriber.TranscriptionError.notAuthorized.errorDescription)
        XCTAssertEqual(insights.statusLabel(for: recording), "文字起こしできませんでした")

        insights.transcriber = { _ in [] }
        await insights.transcribe(recording)
        XCTAssertEqual(insights.error(of: "a"), "話し声を聞き取れませんでした")
        XCTAssertTrue(store.insight(id: "a").hasTranscript)
    }
}
