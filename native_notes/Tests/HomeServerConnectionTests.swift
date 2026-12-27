import XCTest
@testable import PrintNoteNotes

/// 自宅サーバーへのつなぎ方（HomeServerConnection）: 機能ごとの値の決め方・アドレスの順・2つ目のアドレスへの切り替え、
/// それを使う通信の部分（朝の音声・秘書）と、エージェントの編集役の変更の絞り方。
/// アドレス・合言葉・証明書はすべてダミー。本物のキーチェーンと UserDefaults.standard は読まない。
final class HomeServerConnectionTests: XCTestCase {
    private let lan = "https://lan.example.test:1234"
    private let vpn = "https://vpn.example.test:1234"
    private let other = "https://other.example.test"
    private let pem = "-----BEGIN CERTIFICATE-----\nQUJD\n-----END CERTIFICATE-----"
    private let pem2 = "-----BEGIN CERTIFICATE-----\nREVG\n-----END CERTIFICATE-----"

    private var builtIn: HomeServerDefaults {
        HomeServerDefaults(baseURL: lan, alternateURLs: [lan, vpn], aiToken: "built-ai", syncKey: "built-sync",
                           rootCertificatePEM: pem)
    }

    /// キーチェーンの代わり（service と account の組で覚える）。
    final class Secrets: ConnectionSecretStore, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]

        func read(service: String, account: String) -> String {
            lock.withLock { values[service + "|" + account] ?? "" }
        }

        func write(_ value: String, service: String, account: String) {
            lock.withLock { values[service + "|" + account] = value.isEmpty ? nil : value }
        }
    }

    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "home-connection-test-\(UUID().uuidString)")!
    }

    // MARK: 値の決め方（純粋な部分）

    func testOwnAddressesComeFirstAndSameServerFillsTheRest() {
        let own = ConnectionValues(address: lan)
        let shared = ConnectionValues(address: lan, backupAddress: vpn, serverKey: "shared-key", aiToken: "shared-ai",
                                      rootCertificatePEM: pem)
        let elsewhere = ConnectionValues(address: other, aiToken: "other-ai", rootCertificatePEM: pem2)
        let endpoint = HomeServerResolution.resolve([own, shared, elsewhere], builtIn: .empty)
        XCTAssertEqual(endpoint.addresses, [lan, vpn], "同じサーバーの VPN のアドレスも試す")
        XCTAssertEqual(endpoint.aiToken, "shared-ai")
        XCTAssertEqual(endpoint.serverKey, "shared-key")
        XCTAssertTrue(endpoint.rootCertificatePEM.contains(pem))
        XCTAssertFalse(endpoint.rootCertificatePEM.contains(pem2), "別のサーバーの証明書は使わない")
        XCTAssertTrue(endpoint.hasAI)
    }

    func testOwnTokenWinsOverOtherPlaces() {
        let own = ConnectionValues(address: lan, aiToken: "mine")
        let shared = ConnectionValues(address: lan, aiToken: "shared-ai")
        XCTAssertEqual(HomeServerResolution.resolve([own, shared], builtIn: builtIn).aiToken, "mine")
    }

    func testAnotherServersTokenIsNotBorrowed() {
        let own = ConnectionValues(address: other)
        let shared = ConnectionValues(address: lan, aiToken: "shared-ai")
        let endpoint = HomeServerResolution.resolve([own, shared], builtIn: .empty)
        XCTAssertEqual(endpoint.addresses, [other])
        XCTAssertEqual(endpoint.aiToken, "")
        XCTAssertFalse(endpoint.hasAI)
    }

    func testPlacesWithoutAddressCountAsTheSameServer() {
        // 朝の音声の画面で合言葉だけ入れた、など。
        let own = ConnectionValues()
        let sync = ConnectionValues(address: lan, rootCertificatePEM: pem)
        let home = ConnectionValues(aiToken: "home-ai")
        let endpoint = HomeServerResolution.resolve([own, sync, home], builtIn: .empty)
        XCTAssertEqual(endpoint.addresses, [lan])
        XCTAssertEqual(endpoint.aiToken, "home-ai")
        XCTAssertEqual(endpoint.rootCertificatePEM, pem)
    }

    func testNothingSavedUsesTheBuiltInValues() {
        let endpoint = HomeServerResolution.resolve([ConnectionValues(), ConnectionValues()], builtIn: builtIn)
        XCTAssertEqual(endpoint.addresses, [lan, vpn])
        XCTAssertEqual(endpoint.aiToken, "built-ai")
        XCTAssertEqual(endpoint.serverKey, "built-sync")
        XCTAssertEqual(endpoint.rootCertificatePEM, pem)

        let empty = HomeServerResolution.resolve([], builtIn: .empty)
        XCTAssertEqual(empty, HomeServerEndpoint())
        XCTAssertFalse(empty.hasAddress)
    }

    func testEndpointShapesForEachFeature() {
        let endpoint = HomeServerEndpoint(addresses: [lan, vpn, other], rootCertificatePEM: pem, aiToken: "a", serverKey: "k")
        let ai = endpoint.aiSettings
        XCTAssertEqual(ai.baseURL, lan)
        XCTAssertEqual(ai.alternateURL, vpn)
        XCTAssertEqual(ai.extraURLs, [other])
        XCTAssertEqual(ai.token, "a")
        XCTAssertEqual(ai.rootCertificatePEM, pem)

        let notify = endpoint.notifySettings
        XCTAssertEqual(notify.baseURL, lan)
        XCTAssertEqual(notify.alternateURLs, [vpn, other])
        XCTAssertEqual(notify.addresses, [lan, vpn, other])
        XCTAssertEqual(notify.aiToken, "a")
        XCTAssertEqual(notify.syncKey, "k")
        XCTAssertEqual(notify.rootCertificatePEM, pem)
    }

    func testEachFeatureReadsItsOwnPlaceFirst() {
        XCTAssertEqual(HomeServerSettingsResolver.order(for: .ai).first, .ai)
        XCTAssertEqual(HomeServerSettingsResolver.order(for: .sync).first, .sync)
        XCTAssertEqual(HomeServerSettingsResolver.order(for: .secretary).first, .secretary)
        XCTAssertEqual(HomeServerSettingsResolver.order(for: .homeServer).first, .homeServer)
        for service in ConnectionService.allCases {
            XCTAssertEqual(Set(HomeServerSettingsResolver.order(for: service)).count, 5, "\(service) はどの置き場所も読む")
        }
        // 秘書は今のアプリと同じく、同期を AI より先に見る。
        let secretary = HomeServerSettingsResolver.order(for: .secretary)
        XCTAssertLessThan(secretary.firstIndex(of: .sync)!, secretary.firstIndex(of: .ai)!)
    }

    // MARK: 保存した値から（にせのキーチェーンで）

    func testSharedSettingsAloneReachEveryFeature() {
        let defaults = freshDefaults()
        let secrets = Secrets()
        defaults.set(1, forKey: ConnectionSettingsStore.versionKey)
        defaults.set(lan, forKey: ConnectionSettingsStore.sharedAddressKey)
        defaults.set(vpn, forKey: ConnectionSettingsStore.sharedBackupKey)
        defaults.set(pem, forKey: ConnectionSettingsStore.sharedCertificateKey)
        secrets.write("shared-ai", service: ConnectionSettingsStore.keychainService, account: ConnectionSettingsStore.aiTokenAccount)
        secrets.write("shared-key", service: ConnectionSettingsStore.keychainService, account: ConnectionSettingsStore.serverKeyAccount)
        let resolver = HomeServerSettingsResolver(defaults: defaults, secrets: secrets, aiSecrets: MemorySecretStore(),
                                                  builtIn: .empty)

        let ai = resolver.endpoint(for: .ai)
        XCTAssertEqual(ai.addresses, [lan, vpn])
        XCTAssertEqual(ai.aiToken, "shared-ai")
        XCTAssertEqual(ai.rootCertificatePEM, pem)

        let secretary = resolver.endpoint(for: .secretary)
        XCTAssertEqual(secretary.addresses, [lan, vpn])
        XCTAssertEqual(secretary.serverKey, "shared-key")

        let notify = resolver.endpoint(for: .homeServer).notifySettings
        XCTAssertEqual(notify.addresses, [lan, vpn])
        XCTAssertEqual(notify.aiToken, "shared-ai")
        XCTAssertEqual(notify.syncKey, "shared-key")
        XCTAssertEqual(notify.rootCertificatePEM, pem)
    }

    func testSharedSettingsNeverSavedAreIgnored() {
        let defaults = freshDefaults()
        let secrets = Secrets()
        defaults.set(lan, forKey: ConnectionSettingsStore.sharedAddressKey)
        secrets.write("shared-ai", service: ConnectionSettingsStore.keychainService, account: ConnectionSettingsStore.aiTokenAccount)
        let resolver = HomeServerSettingsResolver(defaults: defaults, secrets: secrets, aiSecrets: MemorySecretStore(),
                                                  builtIn: .empty)
        XCTAssertFalse(resolver.endpoint(for: .ai).hasAI)
    }

    func testAISettingsAloneReachPodcastAndSecretaryUsesSync() {
        let defaults = freshDefaults()
        let secrets = Secrets()
        let aiSecrets = MemorySecretStore()
        // AI の設定だけを入れた。
        AISettingsStore.save(AIServerSettings(baseURL: lan, alternateURL: vpn, token: "ai", rootCertificatePEM: pem),
                             defaults: defaults, secrets: aiSecrets)
        // 同期の設定（同じサーバー）と同期の合言葉。
        var sync = HomeSyncConfig()
        sync.addresses = [lan]
        sync.save(defaults)
        secrets.write("sync-key", service: HomeSyncKeychain.service, account: HomeSyncKeychain.syncKeyAccount)
        let resolver = HomeServerSettingsResolver(defaults: defaults, secrets: secrets, aiSecrets: aiSecrets, builtIn: .empty)

        let notify = resolver.endpoint(for: .homeServer).notifySettings
        XCTAssertEqual(notify.addresses, [lan, vpn])
        XCTAssertEqual(notify.aiToken, "ai", "AI の設定だけで Podcast もつながる")
        XCTAssertEqual(notify.syncKey, "sync-key")
        XCTAssertEqual(notify.rootCertificatePEM, pem)

        let secretary = resolver.endpoint(for: .secretary)
        XCTAssertEqual(secretary.addresses, [lan, vpn])
        XCTAssertEqual(secretary.serverKey, "sync-key", "秘書は同期と同じ合言葉")
        XCTAssertEqual(secretary.rootCertificatePEM, pem)
    }

    func testAIStoreLoadFallsBackToTheMorningAudioSettings() {
        let defaults = freshDefaults()
        let aiSecrets = MemorySecretStore()
        // AI の設定は空。朝の音声の画面にアドレスだけ入っている（合言葉は組み込み）。
        defaults.set(lan, forKey: NotifyServerSettings.baseURLKey)
        let loaded = AISettingsStore.load(defaults: defaults, secrets: aiSecrets, builtIn: builtIn)
        XCTAssertEqual(loaded.bases(lastWorking: nil), [lan, vpn])
        XCTAssertEqual(loaded.token, "built-ai")
        XCTAssertTrue(loaded.hasAI)
        // 入れた値は保存したまま（組み込みの値は保存しない）。
        XCTAssertEqual(AISettingsStore.loadStored(defaults: defaults, secrets: aiSecrets), AIServerSettings())
    }

    // MARK: アドレスの順と切り替え

    func testLastWorkingAddressGoesFirst() {
        XCTAssertEqual(HomeServerAddresses.ordered([lan, vpn], lastWorking: nil), [lan, vpn])
        XCTAssertEqual(HomeServerAddresses.ordered([lan, vpn], lastWorking: vpn), [vpn, lan])
        XCTAssertEqual(HomeServerAddresses.ordered([lan, vpn], lastWorking: other), [lan, vpn])
        XCTAssertEqual(HomeServerAddresses.ordered([lan + "/", " ", lan, vpn], lastWorking: lan), [lan, vpn])
    }

    func testConnectionAndCertificateProblemsTryTheNextAddress() {
        XCTAssertTrue(HomeServerFallback.shouldTryNext(URLError(.cannotConnectToHost)))
        XCTAssertTrue(HomeServerFallback.shouldTryNext(URLError(.timedOut)))
        XCTAssertTrue(HomeServerFallback.shouldTryNext(URLError(.cannotFindHost)))
        // 外の Wi-Fi で、家の LAN のアドレスに別の機械が答えたとき（.cancelled は、アプリが証明書を断ったとき）。
        XCTAssertTrue(HomeServerFallback.shouldTryNext(URLError(.serverCertificateUntrusted)))
        XCTAssertTrue(HomeServerFallback.shouldTryNext(URLError(.secureConnectionFailed)))
        XCTAssertTrue(HomeServerFallback.shouldTryNext(URLError(.cancelled)))
        XCTAssertFalse(HomeServerFallback.shouldTryNext(URLError(.cannotParseResponse)))
    }

    func testFallbackTriesTheNextAddressAndRemembersIt() async throws {
        let memory = AILockedValue<String?>(nil)
        let tried = AILockedValue<[String]>([])
        let lan = self.lan
        let result = try await HomeServerFallback.run(addresses: [lan, vpn], memory: memory) { (base: String) -> String in
            tried.value = tried.value + [base]
            if base == lan { throw URLError(.cannotConnectToHost) }
            return "ok:" + base
        }
        XCTAssertEqual(result, "ok:" + vpn)
        XCTAssertEqual(tried.value, [lan, vpn])
        XCTAssertEqual(memory.value, vpn)

        // 次からは、つながったアドレスを先に試す。
        tried.value = []
        _ = try await HomeServerFallback.run(addresses: [lan, vpn], memory: memory) { (base: String) -> String in
            tried.value = tried.value + [base]
            return base
        }
        XCTAssertEqual(tried.value, [vpn])
    }

    func testCertificateFailureTriesTheOtherAddress() async throws {
        for code in [URLError.Code.serverCertificateUntrusted, .cancelled] {
            let memory = AILockedValue<String?>(nil)
            let lan = self.lan
            let result = try await HomeServerFallback.run(addresses: [lan, vpn], memory: memory) { (base: String) -> String in
                if base == lan { throw URLError(code) }
                return base
            }
            XCTAssertEqual(result, vpn)
            XCTAssertEqual(memory.value, vpn, "証明書を確かめられたアドレスだけを覚える")
        }
    }

    func testCertificateFailureIsReportedWhenEveryAddressFails() async {
        // 2つとも証明書・2つ目は届かない・1つ目が届かない。どれも証明書の失敗を知らせる。
        let cases: [[URLError.Code]] = [
            [.serverCertificateUntrusted, .serverCertificateUntrusted],
            [.serverCertificateUntrusted, .timedOut],
            [.cannotConnectToHost, .serverCertificateUntrusted],
        ]
        for codes in cases {
            let memory = AILockedValue<String?>(nil)
            let tried = AILockedValue<Int>(0)
            do {
                _ = try await HomeServerFallback.run(addresses: [lan, vpn], memory: memory) { _ -> String in
                    let index = tried.value
                    tried.value = index + 1
                    throw URLError(codes[index])
                }
                XCTFail("失敗するはず")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .serverCertificateUntrusted)
            } catch {
                XCTFail("思わぬ失敗: \(error)")
            }
            XCTAssertEqual(tried.value, 2)
            XCTAssertNil(memory.value)
        }
    }

    func testNoAddressFails() async {
        do {
            _ = try await HomeServerFallback.run(addresses: [" "], memory: AILockedValue<String?>(nil)) { (base: String) -> String in base }
            XCTFail("失敗するはず")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .badURL)
        } catch {
            XCTFail("思わぬ失敗: \(error)")
        }
    }

    // MARK: 通信の部分

    /// 決まったホストにはつながらない、にせの送り口（ほかは 200 か 404）。
    actor FlakyTransport: NotifyHTTPTransport {
        let downHost: String
        let failure: URLError.Code
        let okPaths: Set<String>
        private(set) var requests: [URLRequest] = []

        init(downHost: String, failure: URLError.Code = .cannotConnectToHost, okPaths: Set<String> = []) {
            self.downHost = downHost
            self.failure = failure
            self.okPaths = okPaths
        }

        func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
            requests.append(request)
            if request.url?.host?.hasPrefix(downHost) == true { throw URLError(failure) }
            let status = okPaths.contains(request.url?.path ?? "") ? 200 : 404
            return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    func testMorningAudioClientFallsBackToTheVPNAddress() async throws {
        // ほかのテストが覚えたアドレスと混ざらないよう、このテストだけのホストを使う。
        let down = "https://notify-lan.example.test"
        let up = "https://notify-vpn.example.test"
        let transport = FlakyTransport(downHost: "notify-lan.example.test", okPaths: ["/ai/podcast/x"])
        let client = NotifyHomeServerClient(
            settings: NotifyServerSettings(baseURL: down, aiToken: "token", alternateURLs: [up]),
            transport: transport
        )
        let response = try await client.request("GET", "/ai/podcast/x")
        XCTAssertTrue(response.ok)
        let requests = await transport.requests
        XCTAssertEqual(requests.last?.url?.absoluteString, up + "/ai/podcast/x")
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer token")
    }

    func testMorningAudioClientReportsCertificateProblems() async {
        let transport = FlakyTransport(downHost: "notify-cert", failure: .serverCertificateUntrusted)
        let client = NotifyHomeServerClient(
            settings: NotifyServerSettings(baseURL: "https://notify-cert.example.test", aiToken: "t",
                                           alternateURLs: ["https://notify-cert-2.example.test"]),
            transport: transport
        )
        do {
            _ = try await client.request("GET", "/ai/podcast/x")
            XCTFail("失敗するはず")
        } catch let error as NotifyServerError {
            XCTAssertEqual(error.message, AIError.certificate.errorDescription)
        } catch {
            XCTFail("思わぬ失敗: \(error)")
        }
        let hosts = await transport.requests.map { $0.url?.host }
        XCTAssertEqual(hosts, ["notify-cert.example.test", "notify-cert-2.example.test"], "ほかのアドレスも試す")
    }

    func testSecretaryTransportFallsBackAndSendsTheSyncKey() async throws {
        let transport = FlakyTransport(downHost: "kv-lan.example.test")
        let secretary = HomeKVSecretaryTransport(
            baseURLs: [URL(string: "https://kv-lan.example.test")!, URL(string: "https://kv-vpn.example.test")!],
            passphrase: "kv-key", device: "test", transport: transport
        )
        let value = try await secretary.readKv("secretary:x")
        XCTAssertNil(value, "404 は「無い」")
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last?.url?.host, "kv-vpn.example.test")
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "X-Printnote-Key"), "kv-key")
        XCTAssertNil(requests.last?.value(forHTTPHeaderField: "Authorization"))
    }

    // MARK: エージェントの編集役

    func testRewritePageKeepsOnlyChangesOnThatPage() {
        var doc = StudyDocument.blank(title: "世界史")
        doc.pages = [StudyPage.blank(id: "p1"), StudyPage.blank(id: "p2")]
        let rect = CGRect(x: 100, y: 100, width: 300, height: 40)
        doc.pages[0].textNotes = [TextNote(id: "a", rect: rect, text: "一枚目", color: TextNote.defaultColor, fontSize: 30)]
        doc.pages[1].textNotes = [TextNote(id: "b", rect: rect, text: "二枚目", color: TextNote.defaultColor, fontSize: 30)]
        let context = NoteAIContext.build(document: doc, layouts: [:], current: 0)
        let first = context.texts.first { $0.value.itemID == "a" }!.key
        let second = context.texts.first { $0.value.itemID == "b" }!.key
        func op(_ raw: [String: FlutterJSON]) -> NoteEditOp { NoteEditOp(raw: raw) }
        let ops = [
            op(["op": .string("add_text"), "page": .number(1), "text": .string("足す")]),
            op(["op": .string("add_text"), "page": .number(2), "text": .string("ほかのページ")]),
            op(["op": .string("edit_text"), "id": .string(first), "text": .string("直す")]),
            op(["op": .string("delete"), "id": .string(second)]),
            op(["op": .string("outline"), "page": .number(1), "title": .string("見出し")]),
            op(["op": .string("delete_page"), "page": .number(1)]),
            op(["op": .string("rename_note"), "title": .string("新しい名前")]),
            op(["op": .string("marker"), "page": .number(1), "line": .number(0)]),
        ]
        let kept = AgentAIRoleTools.pageOps(ops, pageNumber: 1, context: context)
        XCTAssertEqual(kept.map(\.op), ["add_text", "edit_text", "outline"])

        var changed = doc
        let outcome = NoteEditApplier.apply(kept, context: context, to: &changed)
        XCTAssertEqual(outcome.count, 3)
        XCTAssertEqual(changed.pages.count, 2)
        XCTAssertEqual(changed.pages[0].textNotes.map(\.text), ["直す", "足す"])
        XCTAssertEqual(changed.pages[1].textNotes.map(\.text), ["二枚目"], "ほかのページは変えない")
        XCTAssertEqual(changed.title, "世界史")
    }

    @MainActor
    func testAgentRegistryHasTheRoleTools() {
        let registry = AgentAIRoleTools.registry()
        let explain = registry.definition("explain_page")
        let rewrite = registry.definition("rewrite_page")
        XCTAssertEqual(explain?.readOnly, true)
        XCTAssertEqual(rewrite?.readOnly, false, "書き換えは確かめて、控えを取る")
        XCTAssertNotNil(registry.handlers["explain_page"])
        XCTAssertNotNil(registry.handlers["rewrite_page"])
        XCTAssertNotNil(registry.definition("notes_list"), "秘書の命令もそのまま")
        let names = AgentEngine.availableDefinitions(registry).map(\.name)
        XCTAssertTrue(names.contains("explain_page"))
        XCTAssertTrue(names.contains("rewrite_page"))
    }

    @MainActor
    func testRewritePagePlanCapturesThePageForUndo() async throws {
        var doc = StudyDocument.blank(title: "世界史")
        doc.pages = [StudyPage.blank(id: "p1")]
        let repo = InMemorySecretaryRepository()
        try repo.save(doc)
        let context = SecretaryActionContext(repo: repo, cmdID: "c1", now: Date(), center: nil)
        let handler = try XCTUnwrap(AgentAIRoleTools.handlers()["rewrite_page"])
        let plan = try await handler(context, ["note": .string(doc.id), "page": .number(1), "instruction": .string("直して")])
        let kinds = plan.capture.compactMap { $0["t"]?.string }
        XCTAssertEqual(kinds, ["pageList", "pageList", "outline"])
        XCTAssertFalse(plan.detail.isEmpty)
    }
}
