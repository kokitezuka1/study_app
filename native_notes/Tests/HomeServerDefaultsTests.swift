import XCTest
@testable import PrintNoteNotes

/// 組み込みの値（HomeServerDefaults）: plist の読み方と、「保存した値が勝ち、空の欄は組み込みの値」の決まり。
/// 組み込みの値はテストの中で作って渡す（アプリに入っている本物の plist は読まない。値はすべてダミー）。
final class HomeServerDefaultsTests: XCTestCase {
    private let lan = "https://lan.example.test:1234"
    private let vpn = "https://vpn.example.test:1234"
    private let other = "https://other.example.test"
    private let pem = "-----BEGIN CERTIFICATE-----\nQUJD\n-----END CERTIFICATE-----"
    private let pem2 = "-----BEGIN CERTIFICATE-----\nREVG\n-----END CERTIFICATE-----"

    private var builtIn: HomeServerDefaults {
        HomeServerDefaults(baseURL: lan, alternateURLs: [lan, vpn], aiToken: "built-ai", syncKey: "built-sync",
                           rootCertificatePEM: pem)
    }

    // MARK: plist

    func testReadsThePlistAndCleansValues() throws {
        let dictionary: [String: Any] = [
            "baseURL": " \(lan)/ ",
            "alternateURLs": [lan + "/", " \(vpn)", "", 3],
            "aiToken": " ai ",
            "syncKey": "sync\n",
            "rootCertificatePEM": "\n\(pem)\n",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
        let read = try XCTUnwrap(HomeServerDefaults(plistData: data))
        XCTAssertEqual(read.baseURL, lan)
        XCTAssertEqual(read.alternateURLs, [lan, vpn])
        XCTAssertEqual(read.knownURLs, [lan, vpn])
        XCTAssertEqual(read.aiToken, "ai")
        XCTAssertEqual(read.syncKey, "sync")
        XCTAssertEqual(read.rootCertificatePEM, pem)
        XCTAssertFalse(read.isEmpty)
    }

    func testMissingKeysAreEmptyAndBrokenDataIsNil() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["baseURL": ""], format: .xml, options: 0)
        let read = try XCTUnwrap(HomeServerDefaults(plistData: data))
        XCTAssertEqual(read, HomeServerDefaults.empty)
        XCTAssertTrue(read.isEmpty)
        XCTAssertNil(HomeServerDefaults(plistData: Data("not a plist".utf8)))
        let array = try PropertyListSerialization.data(fromPropertyList: ["x"], format: .xml, options: 0)
        XCTAssertNil(HomeServerDefaults(plistData: array))
    }

    func testBundleWithoutTheFileGivesEmpty() {
        // テストのバンドルには HomeServerDefaults.plist を入れていない。
        XCTAssertEqual(HomeServerDefaults.load(bundle: Bundle(for: HomeServerDefaultsTests.self)), .empty)
    }

    // MARK: 決まり

    func testSavedValueWinsAndEmptyFallsBack() {
        XCTAssertEqual(HomeServerDefaults.pick("mine", "built"), "mine")
        XCTAssertEqual(HomeServerDefaults.pick("", "built"), "built")
        XCTAssertEqual(HomeServerDefaults.pick("  \n", "built"), "built")
        XCTAssertEqual(HomeServerDefaults.pick("", ""), "")
    }

    func testAddressesFollowTheOldAppsList() {
        // 何も入れていない → 組み込みのアドレスを全部。
        XCTAssertEqual(builtIn.addresses(saved: []), [lan, vpn])
        XCTAssertEqual(builtIn.addresses(saved: ["", " "]), [lan, vpn])
        // 組み込みのアドレスを入れた → 同じサーバーなので、ほかの組み込みのアドレスも試す。
        XCTAssertEqual(builtIn.addresses(saved: [vpn + "/"]), [vpn, lan])
        // 別のサーバーを入れた → それだけ。
        XCTAssertEqual(builtIn.addresses(saved: [other]), [other])
        XCTAssertEqual(builtIn.addresses(saved: [other, lan]), [other, lan, vpn])
        // 組み込みが無ければ、入れたものだけ。
        XCTAssertEqual(HomeServerDefaults.empty.addresses(saved: [other, other + "/"]), [other])
        XCTAssertEqual(HomeServerDefaults.empty.addresses(saved: []), [])
    }

    func testCertificatesUseBothLikeTheOldApp() {
        XCTAssertEqual(builtIn.certificates(saved: ""), pem)
        XCTAssertEqual(builtIn.certificates(saved: pem2), pem2 + "\n" + pem)
        XCTAssertEqual(builtIn.certificates(saved: " \(pem) "), pem)
        XCTAssertEqual(HomeServerDefaults.empty.certificates(saved: pem2), pem2)
    }

    // MARK: AI

    func testAISettingsFallBackToBuiltIn() {
        let s = builtIn.applied(to: AIServerSettings())
        XCTAssertEqual(s.baseURL, lan)
        XCTAssertEqual(s.alternateURL, vpn)
        XCTAssertEqual(s.extraURLs, [])
        XCTAssertEqual(s.token, "built-ai")
        XCTAssertEqual(s.rootCertificatePEM, pem)
        XCTAssertTrue(s.hasAI)
        XCTAssertEqual(s.bases(lastWorking: vpn), [vpn, lan])
    }

    func testSavedAISettingsWin() {
        let saved = AIServerSettings(baseURL: other, alternateURL: "", token: "mine", rootCertificatePEM: "")
        let s = builtIn.applied(to: saved)
        XCTAssertEqual(s.baseURL, other)
        XCTAssertEqual(s.alternateURL, "")
        XCTAssertEqual(s.token, "mine")
        XCTAssertEqual(s.bases(lastWorking: nil), [other])
        // 組み込みのアドレスを入れて予備も入れた → 3つ目からが組み込みの残り。
        let three = HomeServerDefaults(baseURL: lan, alternateURLs: [vpn, other])
            .applied(to: AIServerSettings(baseURL: lan, alternateURL: "https://x.example.test", token: "t"))
        XCTAssertEqual(three.bases(lastWorking: nil), [lan, "https://x.example.test", vpn, other])
        XCTAssertEqual(three.extraURLs, [vpn, other])
    }

    func testEmptyBuiltInChangesNothing() {
        let saved = AIServerSettings(baseURL: lan, alternateURL: vpn, token: "t", rootCertificatePEM: pem)
        XCTAssertEqual(HomeServerDefaults.empty.applied(to: saved), saved)
        XCTAssertEqual(HomeServerDefaults.empty.applied(to: AIServerSettings()), AIServerSettings())
    }

    func testStoreLoadsWithBuiltInButKeepsStoredValuesRaw() {
        let defaults = UserDefaults(suiteName: "home-defaults-test-\(UUID().uuidString)")!
        let secrets = MemorySecretStore()
        XCTAssertEqual(AISettingsStore.loadStored(defaults: defaults, secrets: secrets), AIServerSettings())
        XCTAssertEqual(AISettingsStore.load(defaults: defaults, secrets: secrets, builtIn: builtIn).token, "built-ai")

        // 入れた値が勝つ。
        AISettingsStore.save(AIServerSettings(baseURL: other, alternateURL: "", token: "mine", rootCertificatePEM: ""),
                             defaults: defaults, secrets: secrets)
        let mine = AISettingsStore.load(defaults: defaults, secrets: secrets, builtIn: builtIn)
        XCTAssertEqual(mine.baseURL, other)
        XCTAssertEqual(mine.token, "mine")

        // 欄を空にして保存すると、組み込みの値に戻る（組み込みの値は保存しない）。
        AISettingsStore.save(AIServerSettings(), defaults: defaults, secrets: secrets)
        let back = AISettingsStore.load(defaults: defaults, secrets: secrets, builtIn: builtIn)
        XCTAssertEqual(back.baseURL, lan)
        XCTAssertEqual(back.token, "built-ai")
        XCTAssertEqual(AISettingsStore.loadStored(defaults: defaults, secrets: secrets).token, "")
        XCTAssertEqual(defaults.string(forKey: AISettingsStore.baseURLKey), "")
    }

    // MARK: 同期・朝の音声

    func testSyncConfigAndKeyFallBack() {
        var config = HomeSyncConfig()
        config.enabled = false
        config.prefetch = .always
        let filled = builtIn.applied(to: config)
        XCTAssertEqual(filled.cleanAddresses, [lan, vpn])
        XCTAssertEqual(filled.rootCertificatePEM, pem)
        XCTAssertFalse(filled.enabled, "同期を使うか・前もって保存はそのまま")
        XCTAssertEqual(filled.prefetch, .always)

        config.addresses = [other]
        XCTAssertEqual(builtIn.applied(to: config).cleanAddresses, [other])

        XCTAssertEqual(builtIn.effectiveSyncKey(saved: ""), "built-sync")
        XCTAssertEqual(builtIn.effectiveSyncKey(saved: " mine "), "mine")
        XCTAssertEqual(HomeServerDefaults.empty.effectiveSyncKey(saved: ""), "")
    }

    func testNotifySettingsFallBack() {
        let filled = builtIn.applied(to: NotifyServerSettings())
        XCTAssertEqual(filled.cleanBaseURL, lan)
        XCTAssertEqual(filled.aiToken, "built-ai")
        XCTAssertEqual(filled.syncKey, "built-sync")
        XCTAssertTrue(filled.hasAI)
        XCTAssertTrue(filled.hasSync)

        let mine = builtIn.applied(to: NotifyServerSettings(baseURL: other, aiToken: "a", syncKey: ""))
        XCTAssertEqual(mine.baseURL, other)
        XCTAssertEqual(mine.aiToken, "a")
        XCTAssertEqual(mine.syncKey, "built-sync")

        // いつものアドレスが空でも、ほかのアドレスがあればそれを使う。
        let onlyAlternates = HomeServerDefaults(alternateURLs: [vpn])
        XCTAssertEqual(onlyAlternates.applied(to: NotifyServerSettings()).baseURL, vpn)
    }

    // MARK: つなぐ先

    func testConnectionValuesFallBack() {
        let ai = builtIn.applied(to: ConnectionValues(), for: .ai)
        XCTAssertEqual(ai.address, lan)
        XCTAssertEqual(ai.backupAddress, vpn)
        XCTAssertEqual(ai.aiToken, "built-ai")
        XCTAssertEqual(ai.serverKey, "", "AI は合言葉（X-Printnote-Key）を使わない")

        let sync = builtIn.applied(to: ConnectionValues(serverKey: "mine"), for: .sync)
        XCTAssertEqual(sync.serverKey, "mine")
        XCTAssertEqual(sync.rootCertificatePEM, pem)

        // 秘書も、今のアプリと同じく同期と同じサーバー・合言葉なので、組み込みの値を使う。
        let secretary = builtIn.applied(to: ConnectionValues(), for: .secretary)
        XCTAssertEqual(secretary.address, lan)
        XCTAssertEqual(secretary.serverKey, "built-sync")
        XCTAssertEqual(secretary.aiToken, "", "秘書は AI の合言葉を使わない")
    }

    func testMissingCountsBuiltInValues() {
        let settings = ConnectionSettings()
        XCTAssertEqual(settings.missing(for: .ai), ["アドレス", "AIの合言葉"])
        XCTAssertEqual(settings.missing(for: .ai, builtIn: builtIn), [])
        XCTAssertEqual(settings.missing(for: .sync, builtIn: builtIn), [])
        XCTAssertEqual(settings.missing(for: .homeServer, builtIn: builtIn), [])
        XCTAssertEqual(settings.missing(for: .secretary, builtIn: builtIn), [])
        XCTAssertEqual(settings.missing(for: .secretary), ["アドレス", "合言葉"])
    }

    func testPlaceholderNeverShowsTheValue() {
        XCTAssertEqual(HomeServerDefaults.fieldPlaceholder(true, otherwise: "未設定"), "組み込みの値を使っています")
        XCTAssertEqual(HomeServerDefaults.fieldPlaceholder(false, otherwise: "未設定"), "未設定")
    }
}
