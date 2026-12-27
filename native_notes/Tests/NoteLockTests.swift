import LocalAuthentication
import XCTest
@testable import PrintNoteNotes

/// 認証の代わり（答えを決めておく）。
@MainActor
private final class FakeAuthenticator: NoteLockAuthenticating {
    var available: NoteLockAvailability = .available(.faceID)
    var answer: NoteLockResult = .success
    private(set) var reasons: [String] = []

    func availability() -> NoteLockAvailability {
        available
    }

    func authenticate(reason: String, completion: @escaping @MainActor @Sendable (NoteLockResult) -> Void) {
        reasons.append(reason)
        completion(answer)
    }
}

/// 結果を受け取る箱。
@MainActor
private final class ResultBox {
    var value: NoteLockResult?
}

/// ノートのロック: 記録の保存、起動ごとの解除、かける・外すときの認証、使えない端末。
@MainActor
final class NoteLockTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var auth: FakeAuthenticator!
    private var lock: NoteLock!

    override func setUp() async throws {
        suiteName = "note-lock-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        auth = FakeAuthenticator()
        lock = NoteLock(store: NoteLockStore(defaults: defaults), authenticator: auth)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func run(_ action: (@escaping @MainActor @Sendable (NoteLockResult) -> Void) -> Void) -> NoteLockResult? {
        let box = ResultBox()
        action { result in box.value = result }
        return box.value
    }

    func testStoreUsesFlutterKeyAndPersists() {
        let store = NoteLockStore(defaults: defaults)
        XCTAssertFalse(store.isLocked("a"))
        store.setLocked("a", true, at: Date(timeIntervalSince1970: 2))
        XCTAssertTrue(NoteLockStore(defaults: defaults).isLocked("a"))
        let saved = defaults.dictionary(forKey: "noteLocks")
        let entry = saved?["a"] as? [String: Any]
        XCTAssertEqual(entry?["method"] as? String, "deviceOwner")
        XCTAssertEqual((entry?["at"] as? NSNumber)?.int64Value, 2000)
        store.setLocked("a", false)
        XCTAssertFalse(store.isLocked("a"))
        XCTAssertEqual(store.lockedIDs(), [])
    }

    func testFlutterPasscodeEntryCountsAsLocked() {
        defaults.set(["old": ["salt": "s", "hash": "h"]], forKey: "noteLocks")
        XCTAssertTrue(lock.isLocked("old"))
        XCTAssertTrue(lock.needsUnlock("old"))
    }

    func testLockingNeedsAuthAndLeavesNoteOpenUntilRelaunch() {
        XCTAssertEqual(run { lock.lock("n", completion: $0) }, .success)
        XCTAssertEqual(auth.reasons.count, 1)
        XCTAssertTrue(lock.isLocked("n"))
        // かけた直後は開いたまま（今のアプリと同じ）。
        XCTAssertFalse(lock.needsUnlock("n"))

        // 起動し直したら（解除の記録はメモリだけ）、また求める。
        let relaunched = NoteLock(store: NoteLockStore(defaults: defaults), authenticator: auth)
        XCTAssertTrue(relaunched.needsUnlock("n"))
        XCTAssertEqual(run { relaunched.unlock("n", completion: $0) }, .success)
        XCTAssertFalse(relaunched.needsUnlock("n"))
        // 一度解除したら、同じ起動の間はもう求めない。
        let before = auth.reasons.count
        XCTAssertEqual(run { relaunched.unlock("n", completion: $0) }, .success)
        XCTAssertEqual(auth.reasons.count, before)
    }

    func testCancelledAuthChangesNothing() {
        auth.answer = .cancelled
        XCTAssertEqual(run { lock.lock("n", completion: $0) }, .cancelled)
        XCTAssertFalse(lock.isLocked("n"))

        auth.answer = .success
        _ = run { lock.lock("n", completion: $0) }
        lock.relockAll()
        auth.answer = .failed("x")
        XCTAssertEqual(run { lock.unlock("n", completion: $0) }, .failed("x"))
        XCTAssertTrue(lock.needsUnlock("n"))
        auth.answer = .cancelled
        XCTAssertEqual(run { lock.removeLock("n", completion: $0) }, .cancelled)
        XCTAssertTrue(lock.isLocked("n"))
    }

    func testRemoveLock() {
        _ = run { lock.lock("n", completion: $0) }
        XCTAssertEqual(run { lock.removeLock("n", completion: $0) }, .success)
        XCTAssertFalse(lock.isLocked("n"))
        XCTAssertFalse(lock.needsUnlock("n"))
        // ロックの無いノートは、外すのも開くのも認証なし。
        let before = auth.reasons.count
        XCTAssertEqual(run { lock.removeLock("n", completion: $0) }, .success)
        XCTAssertEqual(run { lock.unlock("n", completion: $0) }, .success)
        XCTAssertEqual(auth.reasons.count, before)
    }

    func testRelockSingleAndAll() {
        _ = run { lock.lock("a", completion: $0) }
        _ = run { lock.lock("b", completion: $0) }
        lock.relock("a")
        XCTAssertTrue(lock.needsUnlock("a"))
        XCTAssertFalse(lock.needsUnlock("b"))
        lock.relockAll()
        XCTAssertTrue(lock.needsUnlock("b"))
    }

    func testCannotLockWithoutDevicePasscode() {
        auth.available = .unavailable("パスコードなし")
        XCTAssertEqual(run { lock.lock("n", completion: $0) }, .unavailable("パスコードなし"))
        XCTAssertTrue(auth.reasons.isEmpty)
        XCTAssertFalse(lock.isLocked("n"))
    }

    func testForgetRemovesRecord() {
        _ = run { lock.lock("n", completion: $0) }
        lock.forget("n")
        XCTAssertFalse(lock.isLocked("n"))
    }

    func testLAErrorMapping() {
        XCTAssertEqual(DeviceOwnerAuthenticator.result(success: true, code: nil), .success)
        XCTAssertEqual(DeviceOwnerAuthenticator.result(success: false, code: .userCancel), .cancelled)
        XCTAssertEqual(DeviceOwnerAuthenticator.result(success: false, code: .systemCancel), .cancelled)
        if case .unavailable = DeviceOwnerAuthenticator.result(success: false, code: .passcodeNotSet) {} else {
            XCTFail("パスコードなしは使えない扱い")
        }
        if case .failed = DeviceOwnerAuthenticator.result(success: false, code: .authenticationFailed) {} else {
            XCTFail("認証の失敗")
        }
    }

    func testLockingAndUnlockingTellOthers() {
        let store = NoteLockStore(defaults: defaults)
        let told = expectation(forNotification: NoteLockStore.didChange, object: nil)
        told.expectedFulfillmentCount = 2
        told.assertForOverFulfill = true
        store.setLocked("a", true)
        store.setLocked("a", false)
        store.setLocked("a", false) // もともとロックしていないので、知らせない
        wait(for: [told], timeout: 1)
    }
}
