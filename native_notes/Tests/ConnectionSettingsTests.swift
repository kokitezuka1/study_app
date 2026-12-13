import XCTest
@testable import PrintNoteNotes

/// 「つなぐ先」: 共通と個別の決まり、今までのキーからの読み取り、今までの置き場所への書き込み、確かめの返事の読み方。
/// UserDefaults は使い捨ての suite、キーチェーンは偽物を使う（本物のキーチェーンにも通信にも触らない）。
final class ConnectionSettingsTests: XCTestCase {
    /// キーチェーンの偽物（service と account の組で覚える）。
    final class FakeSecrets: ConnectionSecretStore, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]

        func read(service: String, account: String) -> String {
            lock.withLock { values[service + "|" + account] ?? "" }
        }

        func write(_ value: String, service: String, account: String) {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            lock.withLock {
                if clean.isEmpty {
                    values.removeValue(forKey: service + "|" + account)
                } else {
                    values[service + "|" + account] = clean
                }
            }
        }
    }

    // 入れる値はどれも作り物（本物のアドレスや合言葉ではない）。
    private let home = "https://home.example.test:8443"
    private let other = "https://other.example.test"
    private let backup = "https://vpn.example.test:8443"

    private var suiteName = ""
    private var defaults: UserDefaults!
    private var secrets: FakeSecrets!

    override func setUp() {
        super.setUp()
        suiteName = "ConnectionSettingsTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suiteName)
        secrets = FakeSecrets()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        secrets = nil
        super.tearDown()
    }

    private var store: ConnectionSettingsStore { ConnectionSettingsStore(defaults: defaults, secrets: secrets) }

    /// 今までの画面で入れたのと同じ置き場所に値を置く。
    private func seedExisting(secretaryURL: String? = nil) {
        defaults.set(home + "/", forKey: NotifyServerSettings.baseURLKey)
        defaults.set([home, backup], forKey: "homeSync.addresses")
        defaults.set(home, forKey: AISettingsStore.baseURLKey)
        defaults.set(secretaryURL ?? home, forKey: SecretaryConnectionSettings.urlKey)
        secrets.write("server-key", service: HomeSyncKeychain.service, account: HomeSyncKeychain.syncKeyAccount)
        secrets.write("server-key", service: NotifyKeychain.service, account: NotifyServerSettings.syncKeyAccount)
        secrets.write("ai-token", service: NotifyKeychain.service, account: NotifyServerSettings.aiTokenAccount)
        secrets.write("ai-token", service: KeychainSecretStore.standard.service, account: AISettingsStore.tokenAccount)
        secrets.write("server-key", service: SecretaryConnectionSettings.keychainService,
                      account: SecretaryConnectionSettings.keychainAccount)
    }

    // MARK: 今までのキーから読む

    func testReadsExistingKeysForEachService() {
        seedExisting()
        let s = store.load()
        XCTAssertEqual(s.stored[.homeServer], ConnectionValues(address: home, serverKey: "server-key", aiToken: "ai-token"))
        XCTAssertEqual(s.stored[.sync], ConnectionValues(address: home, backupAddress: backup, serverKey: "server-key"))
        XCTAssertEqual(s.stored[.ai], ConnectionValues(address: home, aiToken: "ai-token"))
        XCTAssertEqual(s.stored[.secretary], ConnectionValues(address: home, serverKey: "server-key"))
    }

    func testFirstLoadInfersSharedValuesAndModesFromExistingKeys() {
        seedExisting()
        let s = store.load()
        XCTAssertFalse(store.hasSavedShared)
        XCTAssertEqual(s.shared, ConnectionValues(address: home, backupAddress: backup, serverKey: "server-key", aiToken: "ai-token"))
        for service in ConnectionService.allCases {
            XCTAssertEqual(s.mode(for: service), .shared, service.rawValue)
        }
        // AI には予備のアドレスがまだ無い（同期にだけある）。保存すると共通の予備が配られる。
        XCTAssertTrue(s.isOutOfSync(.ai))
        XCTAssertFalse(s.isOutOfSync(.sync))
        XCTAssertEqual(store.save(s), [.ai])
        let after = store.load()
        for service in ConnectionService.allCases {
            XCTAssertFalse(after.isOutOfSync(service), service.rawValue)
        }
        XCTAssertEqual(defaults.string(forKey: AISettingsStore.alternateURLKey), backup)
    }

    func testServiceWithDifferentAddressStaysCustom() {
        seedExisting(secretaryURL: other)
        let s = store.load()
        XCTAssertEqual(s.shared.address, home)
        XCTAssertEqual(s.mode(for: .secretary), .custom)
        XCTAssertEqual(s.effective(for: .secretary).address, other)
        XCTAssertEqual(s.mode(for: .sync), .shared)
    }

    func testEmptyServiceIsSharedAndGetsFilledOnSave() {
        defaults.set(home, forKey: NotifyServerSettings.baseURLKey)
        secrets.write("server-key", service: NotifyKeychain.service, account: NotifyServerSettings.syncKeyAccount)
        let s = store.load()
        XCTAssertEqual(s.mode(for: .sync), .shared)
        let changed = store.save(s)
        XCTAssertTrue(changed.contains(.sync))
        XCTAssertTrue(changed.contains(.secretary))
        XCTAssertFalse(changed.contains(.homeServer))
        XCTAssertEqual(HomeSyncConfig.load(defaults).cleanAddresses, [home])
        XCTAssertEqual(secrets.read(service: HomeSyncKeychain.service, account: HomeSyncKeychain.syncKeyAccount), "server-key")
        XCTAssertEqual(defaults.string(forKey: SecretaryConnectionSettings.urlKey), home)
    }

    // MARK: 共通と個別

    func testEffectiveUsesSharedOrOwnValues() {
        var s = ConnectionSettings()
        s.shared = ConnectionValues(address: home + "/", backupAddress: "\(backup), \(other)", serverKey: " k ", aiToken: "t",
                                    rootCertificatePEM: "PEM")
        s.stored[.secretary] = ConnectionValues(address: other, serverKey: "own")
        s.modes[.secretary] = .custom

        XCTAssertEqual(s.effective(for: .sync),
                       ConnectionValues(address: home, backupAddress: "\(backup), \(other)", serverKey: "k", rootCertificatePEM: "PEM"))
        // AI は予備を1つだけ持ち、合言葉は AI の合言葉だけ。
        XCTAssertEqual(s.effective(for: .ai),
                       ConnectionValues(address: home, backupAddress: backup, aiToken: "t", rootCertificatePEM: "PEM"))
        XCTAssertEqual(s.effective(for: .homeServer), ConnectionValues(address: home, serverKey: "k", aiToken: "t"))
        XCTAssertEqual(s.effective(for: .secretary), ConnectionValues(address: other, serverKey: "own"))
    }

    func testInferModeIgnoresEmptyFieldsButNotDifferentOnes() {
        let shared = ConnectionValues(address: home, serverKey: "k", aiToken: "t")
        XCTAssertEqual(ConnectionSettings.inferMode(service: .sync, stored: ConnectionValues(), shared: shared), .shared)
        XCTAssertEqual(ConnectionSettings.inferMode(service: .sync, stored: ConnectionValues(address: home + "/"), shared: shared), .shared)
        XCTAssertEqual(ConnectionSettings.inferMode(service: .sync, stored: ConnectionValues(address: home, serverKey: "x"), shared: shared), .custom)
        // AI は合言葉（X-Printnote-Key）を使わないので、違っていても関係ない。
        XCTAssertEqual(ConnectionSettings.inferMode(service: .ai, stored: ConnectionValues(address: home, serverKey: "x", aiToken: "t"), shared: shared), .shared)
    }

    func testSavedModeWinsOverInference() {
        seedExisting()
        var s = store.load()
        s.modes[.ai] = .custom
        store.save(s)
        XCTAssertEqual(defaults.string(forKey: ConnectionSettingsStore.modeKey(.ai)), "custom")
        XCTAssertEqual(store.load().mode(for: .ai), .custom)
    }

    // MARK: 書く

    func testSaveWritesSharedIntoExistingStorageAndSkipsCustom() {
        seedExisting(secretaryURL: other)
        var s = store.load()
        s.shared.address = "https://new.example.test/"
        s.shared.serverKey = "new-key"
        s.shared.aiToken = "new-token"
        let changed = store.save(s)

        XCTAssertEqual(changed, [.sync, .ai, .homeServer])
        XCTAssertEqual(defaults.string(forKey: NotifyServerSettings.baseURLKey), "https://new.example.test")
        XCTAssertEqual(secrets.read(service: NotifyKeychain.service, account: NotifyServerSettings.syncKeyAccount), "new-key")
        XCTAssertEqual(secrets.read(service: NotifyKeychain.service, account: NotifyServerSettings.aiTokenAccount), "new-token")
        XCTAssertEqual(HomeSyncConfig.load(defaults).cleanAddresses, ["https://new.example.test", backup])
        XCTAssertEqual(secrets.read(service: HomeSyncKeychain.service, account: HomeSyncKeychain.syncKeyAccount), "new-key")
        let ai = AISettingsStore.loadStored(defaults: defaults,
                                            secrets: ConnectionAISecrets(store: secrets, service: KeychainSecretStore.standard.service))
        XCTAssertEqual(ai.baseURL, "https://new.example.test")
        XCTAssertEqual(ai.alternateURL, backup)
        XCTAssertEqual(ai.token, "new-token")
        // 個別の秘書はそのまま。
        XCTAssertEqual(defaults.string(forKey: SecretaryConnectionSettings.urlKey), other)
        XCTAssertEqual(secrets.read(service: SecretaryConnectionSettings.keychainService,
                                    account: SecretaryConnectionSettings.keychainAccount), "server-key")
        // 共通の設定は新しいキーに入る。
        XCTAssertTrue(store.hasSavedShared)
        XCTAssertEqual(defaults.string(forKey: ConnectionSettingsStore.sharedAddressKey), "https://new.example.test")
        XCTAssertEqual(secrets.read(service: ConnectionSettingsStore.keychainService,
                                    account: ConnectionSettingsStore.serverKeyAccount), "new-key")
        XCTAssertEqual(store.load().shared.address, "https://new.example.test")
    }

    func testSaveKeepsOtherSyncSettings() {
        var config = HomeSyncConfig()
        config.addresses = [home]
        config.enabled = false
        config.prefetch = .always
        config.save(defaults)
        var s = store.load()
        s.shared.address = other
        store.save(s)
        let after = HomeSyncConfig.load(defaults)
        XCTAssertEqual(after.cleanAddresses, [other])
        XCTAssertFalse(after.enabled)
        XCTAssertEqual(after.prefetch, .always)
    }

    func testSecondSaveChangesNothing() {
        seedExisting()
        let s = store.load()
        store.save(s)
        XCTAssertEqual(store.save(store.load()), [])
    }

    func testOutOfSyncWhenAnotherScreenChangedAServiceAndSaveRepairsIt() {
        seedExisting()
        store.save(store.load())
        defaults.set(other, forKey: AISettingsStore.baseURLKey)  // AI の今までの画面で書き換えた
        let s = store.load()
        XCTAssertEqual(s.mode(for: .ai), .shared)
        XCTAssertTrue(s.isOutOfSync(.ai))
        XCTAssertEqual(s.valuesInUse(for: .ai).address, other)
        XCTAssertEqual(store.save(s), [.ai])
        XCTAssertFalse(store.load().isOutOfSync(.ai))
    }

    func testNewKeysArePrefixed() {
        for key in ConnectionSettingsStore.newDefaultsKeys {
            XCTAssertTrue(key.hasPrefix("connections."), key)
        }
    }

    // MARK: 足りないもの・確かめ

    func testMissingAndPrecheck() {
        XCTAssertEqual(ConnectionSettings.missing(ConnectionValues(), service: .sync), ["アドレス", "合言葉"])
        XCTAssertEqual(ConnectionSettings.missing(ConnectionValues(address: home), service: .ai), ["AIの合言葉"])
        XCTAssertEqual(ConnectionSettings.missing(ConnectionValues(address: home, aiToken: "t"), service: .homeServer), [])
        XCTAssertNil(ConnectionCheck.precheck(ConnectionValues(address: home, serverKey: "k"), service: .secretary))
        XCTAssertEqual(ConnectionCheck.precheck(ConnectionValues(address: "ftp://x"), service: .sync)?.ok, false)
        XCTAssertEqual(ConnectionCheck.precheck(ConnectionValues(), service: .sync)?.message, "アドレスと合言葉が入っていません")
    }

    func testStatusMapping() {
        XCTAssertTrue(ConnectionCheck.describe(status: 200, service: .sync).ok)
        XCTAssertTrue(ConnectionCheck.describe(status: 400, service: .ai).ok)
        XCTAssertFalse(ConnectionCheck.describe(status: 400, service: .sync).ok)
        XCTAssertEqual(ConnectionCheck.describe(status: 401, service: .ai).message, "サーバーにはつながりましたが、合言葉が違います")
        XCTAssertFalse(ConnectionCheck.describe(status: 404, service: .secretary).ok)
        XCTAssertFalse(ConnectionCheck.describe(status: 502, service: .homeServer).ok)
        XCTAssertFalse(ConnectionCheck.describe(error: URLError(.timedOut)).ok)
        XCTAssertEqual(ConnectionCheck.describe(error: SecretaryTransportError.badResponse(403, "")).message,
                       "サーバーにはつながりましたが、合言葉が違います")
    }

    func testCombineHomeServerChecks() {
        let ok = ConnectionCheckResult.connected
        let bad = ConnectionCheckResult(ok: false, message: "だめ")
        XCTAssertEqual(ConnectionCheck.combine([(label: "朝の音声", result: ok), (label: "Podcast", result: ok)]), ok)
        XCTAssertEqual(ConnectionCheck.combine([(label: "朝の音声", result: bad)]), bad)
        let mixed = ConnectionCheck.combine([(label: "朝の音声", result: ok), (label: "Podcast", result: bad)])
        XCTAssertFalse(mixed.ok)
        XCTAssertEqual(mixed.message, "朝の音声: つながりました／Podcast: だめ")
    }
}
