import Foundation
import PDFKit
import XCTest
@testable import PrintNoteNotes

/// ノート内検索・目次・ノートのAI が1つの PageTextIndex を同時に使っても、読んだ結果を失わず、
/// どの頼みにも completion が1度だけ来ること。読み取りは差し替え（ページの id をそのまま文字にする）。
final class PageTextIndexConcurrencyTests: XCTestCase {
    /// どのスレッドからも呼ばれる記録係。
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var reads: [String] = []
        private var completions: [Int: Int] = [:]
        private var progressAfterCompletion = 0
        private var lastProgress: [Int: Int] = [:]

        func read(_ id: String) {
            lock.lock(); reads.append(id); lock.unlock()
        }

        func progress(_ job: Int, done: Int) {
            lock.lock(); defer { lock.unlock() }
            if completions[job] != nil { progressAfterCompletion += 1 }
            lastProgress[job] = done
        }

        func complete(_ job: Int) {
            lock.lock(); completions[job, default: 0] += 1; lock.unlock()
        }

        var readOrder: [String] { lock.lock(); defer { lock.unlock() }; return reads }
        var completionCounts: [Int: Int] { lock.lock(); defer { lock.unlock() }; return completions }
        var lateProgress: Int { lock.lock(); defer { lock.unlock() }; return progressAfterCompletion }
    }

    /// 最初の1回だけ true を返す。
    private final class FirstCall: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false

        func take() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if used { return false }
            used = true
            return true
        }
    }

    private func page(_ id: String) -> StudyPage {
        StudyPage(id: id, imageKey: "", imageWidth: 100, imageHeight: 100)
    }

    /// 読んだページの id を、そのまま1行の文字にする読み方。
    private static func layout(_ page: StudyPage) -> PageTextLayout {
        PageTextLayout([TextLine(text: page.id, bounds: CGRect(x: 0, y: 0, width: 10, height: 10), chars: [])])
    }

    private func makeIndex(reader: @escaping PageTextIndex.Reader) -> PageTextIndex {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("text-index-\(UUID().uuidString)")
        return PageTextIndex(
            imageDirectory: missing,
            pdfURL: missing.appendingPathComponent("note.pdf"),
            pageMapURL: missing.appendingPathComponent("pagemap.json"),
            reader: reader
        )
    }

    func testManyThreadsAskingForDifferentPagesLoseNothing() {
        let recorder = Recorder()
        let index = makeIndex { page, _ in
            recorder.read(page.id)
            usleep(100)
            return Self.layout(page)
        }
        let pages = (0..<200).map { page("p\($0)") }
        let finished = expectation(description: "全部の頼みが終わる")
        finished.expectedFulfillmentCount = pages.count

        DispatchQueue.concurrentPerform(iterations: pages.count) { i in
            index.index([pages[i]], progress: { done, _ in
                recorder.progress(i, done: done)
            }, completion: {
                recorder.complete(i)
                finished.fulfill()
            })
            // 書いている最中に読んでも壊れない。
            _ = index.cachedLayouts(for: pages)
            _ = index.pending(pages)
        }
        wait(for: [finished], timeout: 30)

        XCTAssertTrue(index.pending(pages).isEmpty)
        for page in pages {
            XCTAssertEqual(index.cached(page)?.fullText, page.id, "読んだ結果が別のページと入れ替わったり消えたりしない")
        }
        XCTAssertEqual(recorder.readOrder.count, pages.count, "1ページを1度だけ読む")
        XCTAssertEqual(Set(recorder.readOrder).count, pages.count)
        XCTAssertEqual(recorder.completionCounts.count, pages.count)
        XCTAssertTrue(recorder.completionCounts.values.allSatisfy { $0 == 1 }, "completion はどの頼みにも1度だけ")
        XCTAssertEqual(recorder.lateProgress, 0, "completion の後に progress は来ない")
    }

    func testOverlappingRequestsReadEachPageOnceAndAllComplete() {
        let recorder = Recorder()
        let index = makeIndex { page, _ in
            recorder.read(page.id)
            usleep(200)
            return Self.layout(page)
        }
        let pages = (0..<20).map { page("q\($0)") }
        let requests = 50
        let finished = expectation(description: "重なった頼みが全部終わる")
        finished.expectedFulfillmentCount = requests

        DispatchQueue.concurrentPerform(iterations: requests) { i in
            // 検索・目次・AI がそれぞれ同じノートの全ページを頼むのと同じ。
            index.index(pages.shuffled(), progress: { done, _ in
                recorder.progress(i, done: done)
            }, completion: {
                recorder.complete(i)
                finished.fulfill()
            })
        }
        wait(for: [finished], timeout: 30)

        XCTAssertEqual(recorder.readOrder.count, pages.count, "同じページを2度読まない")
        XCTAssertEqual(Set(recorder.readOrder), Set(pages.map(\.id)))
        XCTAssertEqual(index.cachedLayouts(for: pages).count, pages.count)
        XCTAssertEqual(recorder.completionCounts.count, requests)
        XCTAssertTrue(recorder.completionCounts.values.allSatisfy { $0 == 1 })
        XCTAssertEqual(recorder.lateProgress, 0)
    }

    func testCancellingOneRunKeepsTheOthersAndNewestIsReadFirst() {
        let recorder = Recorder()
        let started = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        let firstCall = FirstCall()
        let index = makeIndex { page, _ in
            if firstCall.take() {
                // 1ページ目を読んでいる途中で止めておく。
                started.signal()
                gate.wait()
            }
            recorder.read(page.id)
            return Self.layout(page)
        }
        let older = (0..<10).map { page("a\($0)") }
        let newer = (0..<3).map { page("b\($0)") }
        let finished = expectation(description: "両方の completion")
        finished.expectedFulfillmentCount = 2

        let olderRun = index.index(older, progress: { _, _ in }, completion: {
            recorder.complete(0)
            finished.fulfill()
        })
        started.wait()
        index.index(newer, progress: { done, _ in
            recorder.progress(1, done: done)
        }, completion: {
            recorder.complete(1)
            finished.fulfill()
        })
        // 検索を閉じた時と同じく、古い頼みだけ止める。
        index.cancel(olderRun)
        gate.signal()
        wait(for: [finished], timeout: 10)

        // 読みかけだった a0 は読み終えて覚え、止めた回の残りは読まない。新しい頼みは全部読む。
        XCTAssertEqual(recorder.readOrder, ["a0", "b0", "b1", "b2"])
        XCTAssertNotNil(index.cached(older[0]))
        XCTAssertEqual(index.pending(older).count, older.count - 1)
        XCTAssertTrue(index.pending(newer).isEmpty)
        XCTAssertEqual(recorder.completionCounts, [0: 1, 1: 1], "止めた回にも completion が1度来る")
    }

    func testNewerRequestIsReadBeforeTheRestOfAnOlderOne() {
        let recorder = Recorder()
        let started = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        let firstCall = FirstCall()
        let index = makeIndex { page, _ in
            if firstCall.take() {
                started.signal()
                gate.wait()
            }
            recorder.read(page.id)
            return Self.layout(page)
        }
        let older = (0..<4).map { page("a\($0)") }
        let newer = [page("b0"), page("b1")]
        let finished = expectation(description: "両方の completion")
        finished.expectedFulfillmentCount = 2

        index.index(older, progress: { _, _ in }, completion: { finished.fulfill() })
        started.wait()
        index.index(newer, progress: { _, _ in }, completion: { finished.fulfill() })
        gate.signal()
        wait(for: [finished], timeout: 10)

        XCTAssertEqual(recorder.readOrder, ["a0", "b0", "b1", "a1", "a2", "a3"], "いま待っている人の分（新しい頼み）から読む")
    }

    func testCancelAllCompletesEveryRunOnce() {
        let recorder = Recorder()
        let gate = DispatchSemaphore(value: 0)
        let index = makeIndex { page, _ in
            gate.wait()
            recorder.read(page.id)
            return Self.layout(page)
        }
        let requests = 30
        let finished = expectation(description: "止めた回が全部終わる")
        finished.expectedFulfillmentCount = requests

        DispatchQueue.concurrentPerform(iterations: requests) { i in
            index.index([page("c\(i)"), page("d\(i)")], progress: { done, _ in
                recorder.progress(i, done: done)
            }, completion: {
                recorder.complete(i)
                finished.fulfill()
            })
        }
        index.cancel()
        // 読みかけの1ページを読み終えさせる（止めた後に読み始めることはない）。
        gate.signal()
        wait(for: [finished], timeout: 10)

        XCTAssertLessThanOrEqual(recorder.readOrder.count, 1)
        XCTAssertEqual(recorder.completionCounts.count, requests)
        XCTAssertTrue(recorder.completionCounts.values.allSatisfy { $0 == 1 })
        XCTAssertEqual(recorder.lateProgress, 0)
    }

    func testChangedPageIsReadAgainAndOldResultIsNotReturned() {
        let recorder = Recorder()
        let index = makeIndex { page, _ in
            recorder.read(page.id)
            return PageTextLayout([TextLine(text: "\(page.id)-\(page.strokes.count)", bounds: CGRect(x: 0, y: 0, width: 10, height: 10), chars: [])])
        }
        var current = page("e")
        let first = expectation(description: "1回目")
        index.index([current], progress: { _, _ in }, completion: { first.fulfill() })
        wait(for: [first], timeout: 10)
        XCTAssertEqual(index.cached(current)?.fullText, "e-0")

        let before = current
        current.strokes.append(Stroke(id: "s", color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 1, y: 2)]))
        XCTAssertNil(index.cached(current), "手書きが変わったら読み直す")
        let second = expectation(description: "2回目")
        index.index([current], progress: { _, _ in }, completion: { second.fulfill() })
        wait(for: [second], timeout: 10)

        XCTAssertEqual(index.cached(current)?.fullText, "e-1")
        XCTAssertNil(index.cached(before))
        XCTAssertEqual(recorder.readOrder, ["e", "e"])
    }

    func testNothingToReadCompletesImmediately() {
        let index = makeIndex { page, _ in Self.layout(page) }
        let done = expectation(description: "すぐ終わる")
        index.index([], progress: { _, _ in XCTFail("読むページが無ければ progress は来ない") }, completion: { done.fulfill() })
        wait(for: [done], timeout: 5)
    }
}
