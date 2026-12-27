import XCTest
@testable import PrintNoteNotes

/// ロックしたノートの一覧を、端末の様子に入れて家のサーバーに知らせる（サーバーの「ノートの係」が断れるように）。
@MainActor
final class SecretaryLockPresenceTests: XCTestCase {
    private let key = SecretaryActionCenter.presencePrefix + "pad"

    private func makeCenter(_ transport: InMemorySecretaryTransport) -> SecretaryActionCenter {
        SecretaryActionCenter(transport: transport, repo: InMemorySecretaryRepository([]),
                              registry: SecretaryActionRegistry(definitions: [], handlers: [:]))
    }

    func testPresenceCarriesLockedNotes() async throws {
        let transport = InMemorySecretaryTransport(device: "pad")
        let center = makeCenter(transport)
        center.lockedIDs = { ["b", "a"] }
        try await center.writePresence()
        let row = try await transport.readKv(key)
        XCTAssertEqual(row?["locked"], ["a", "b"])
    }

    /// 1冊もロックしていなくても、空の一覧を書く（「無い」と「知らせていない」を分ける）。
    func testNoLocksIsAnEmptyListAndUnknownIsLeftOut() async throws {
        let transport = InMemorySecretaryTransport(device: "pad")
        let center = makeCenter(transport)
        try await center.writePresence()
        let before = try await transport.readKv(key)
        XCTAssertNil(before?["locked"])
        center.lockedIDs = { [] }
        try await center.writePresence()
        let after = try await transport.readKv(key)
        XCTAssertEqual(after?["locked"], [])
    }

    func testLockingWritesPresenceAgain() async throws {
        let change = Notification.Name("LockPresenceTest")
        let transport = InMemorySecretaryTransport(device: "pad")
        let center = makeCenter(transport)
        var ids: Set<String> = []
        center.lockedIDs = { ids }
        center.lockChange = change
        center.pollInterval = 0
        await center.start()
        ids = ["n1"]
        NotificationCenter.default.post(name: change, object: nil)
        for _ in 0..<100 {
            if try await transport.readKv(key)?["locked"] == ["n1"] { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let row = try await transport.readKv(key)
        XCTAssertEqual(row?["locked"], ["n1"])
        center.stop()
    }
}
