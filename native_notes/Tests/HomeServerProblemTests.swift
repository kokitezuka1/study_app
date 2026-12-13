import XCTest
@testable import PrintNoteNotes

/// 家のサーバーにつながらないときの「なぜ」と「どうすれば」（HomeServerProblem）と、つなぐ先のまとめ方。
/// 通信もネットの見張りも使わない（様子はテストで渡す）。
final class HomeServerProblemTests: XCTestCase {
    // MARK: ネットの様子

    func testNetworkSituationFromInterfaces() {
        XCTAssertEqual(HomeNetworkSituation.from(satisfied: false, wifi: true, wired: false, cellular: false,
                                                 interfaceNames: ["en0"]), .offline)
        XCTAssertEqual(HomeNetworkSituation.from(satisfied: true, wifi: false, wired: false, cellular: true,
                                                 interfaceNames: ["pdp_ip0"]), .cellular(vpn: false))
        XCTAssertEqual(HomeNetworkSituation.from(satisfied: true, wifi: false, wired: false, cellular: true,
                                                 interfaceNames: ["pdp_ip0", "utun3"]), .cellular(vpn: true))
        XCTAssertEqual(HomeNetworkSituation.from(satisfied: true, wifi: true, wired: false, cellular: false,
                                                 interfaceNames: ["en0"]), .wifi(vpn: false))
        XCTAssertEqual(HomeNetworkSituation.from(satisfied: true, wifi: false, wired: true, cellular: false,
                                                 interfaceNames: ["en1"]), .wifi(vpn: false))
        XCTAssertEqual(HomeNetworkSituation.from(satisfied: true, wifi: false, wired: false, cellular: false,
                                                 interfaceNames: ["ipsec0"]), .other(vpn: true))
    }

    func testVPNGuessAndFlags() {
        XCTAssertTrue(HomeNetworkSituation.looksLikeVPN(interfaceNames: ["UTUN2"]))
        XCTAssertTrue(HomeNetworkSituation.looksLikeVPN(interfaceNames: ["en0", "wg0"]))
        XCTAssertFalse(HomeNetworkSituation.looksLikeVPN(interfaceNames: ["en0", "pdp_ip0"]))
        XCTAssertTrue(HomeNetworkSituation.cellular(vpn: false).isCellularWithoutVPN)
        XCTAssertFalse(HomeNetworkSituation.cellular(vpn: true).isCellularWithoutVPN)
        XCTAssertTrue(HomeNetworkSituation.offline.isOffline)
        XCTAssertFalse(HomeNetworkSituation.unknown.vpnLikely)
        XCTAssertTrue(HomeNetworkSituation.wifi(vpn: true).vpnLikely)
    }

    // MARK: 失敗から理由へ

    func testURLErrorCodes() {
        XCTAssertEqual(HomeServerProblem.from(urlErrorCode: .notConnectedToInternet), .offline)
        XCTAssertEqual(HomeServerProblem.from(urlErrorCode: .timedOut), .timeout)
        XCTAssertEqual(HomeServerProblem.from(urlErrorCode: .cannotConnectToHost), .refused)
        XCTAssertEqual(HomeServerProblem.from(urlErrorCode: .cannotFindHost), .unreachable)
        XCTAssertEqual(HomeServerProblem.from(urlErrorCode: .networkConnectionLost), .unreachable)
        XCTAssertEqual(HomeServerProblem.from(urlErrorCode: .serverCertificateUntrusted), .certificate)
        // 証明書を確かめる部分（HomeServerTrust）は、だめなとき取り消すので cancelled も証明書。
        XCTAssertEqual(HomeServerProblem.from(urlErrorCode: .cancelled), .certificate)
        XCTAssertEqual(HomeServerProblem.from(urlErrorCode: .badURL), .badAddress)
    }

    func testStatusCodes() {
        XCTAssertNil(HomeServerProblem.from(status: 200, passphrase: .serverKey))
        XCTAssertEqual(HomeServerProblem.from(status: 401, passphrase: .aiToken), .wrongPassphrase(.aiToken))
        XCTAssertEqual(HomeServerProblem.from(status: 403, passphrase: .serverKey), .wrongPassphrase(.serverKey))
        XCTAssertEqual(HomeServerProblem.from(status: 404, passphrase: .serverKey), .notFound)
        XCTAssertEqual(HomeServerProblem.from(status: 503, passphrase: .serverKey), .busy)
        XCTAssertEqual(HomeServerProblem.from(status: 502, passphrase: .serverKey), .serverError(502))
        XCTAssertEqual(HomeServerProblem.from(status: 0, passphrase: .serverKey), .unreachable)
    }

    func testClassifyAppErrors() {
        XCTAssertEqual(HomeServerProblem.classify(URLError(.timedOut)), .timeout)
        XCTAssertEqual(HomeServerProblem.classify(AIError.server(status: 401, message: nil)), .wrongPassphrase(.aiToken))
        XCTAssertEqual(HomeServerProblem.classify(AIError.refused), .refused)
        XCTAssertEqual(HomeServerProblem.classify(AIError.unreachable(AIError.badURLDetail)), .badAddress)
        XCTAssertEqual(HomeServerProblem.classify(AIError.unreachable("x")), .unreachable)
        XCTAssertNil(HomeServerProblem.classify(AIError.unreadableAnswer))
        XCTAssertEqual(HomeServerProblem.classify(HomeSyncError.server(status: 403, message: "no")), .wrongPassphrase(.serverKey))
        XCTAssertEqual(HomeServerProblem.classify(HomeSyncError.timeout), .timeout)
        XCTAssertEqual(HomeServerProblem.classify(SecretaryTransportError.badResponse(401, "")), .wrongPassphrase(.serverKey))
        XCTAssertNil(HomeServerProblem.classify(SecretaryTransportError.invalidData))
        XCTAssertEqual(HomeServerProblem.classify(NotifyServerError(problem: .certificate)), .certificate)
    }

    // MARK: 文

    func testUnreachableMessageDependsOnTheNetwork() {
        let cellular = HomeServerProblem.unreachable.message(situation: .cellular(vpn: false))
        XCTAssertTrue(cellular.contains("モバイル回線"))
        XCTAssertTrue(cellular.contains("WireGuard"))
        XCTAssertTrue(cellular.contains("家のWi-Fi"))
        // 分からないときは、両方（家の Wi-Fi と VPN）を書く。
        let unknown = HomeServerProblem.unreachable.message(situation: .unknown)
        XCTAssertTrue(unknown.contains("家のWi-Fi"))
        XCTAssertTrue(unknown.contains("WireGuard（VPN）"))
        XCTAssertEqual(HomeServerProblem.unreachable.message(situation: .offline), HomeServerProblem.offlineMessage)
        // モバイル回線で VPN が見えなければ、時間切れも「届かない」として言う。
        XCTAssertEqual(HomeServerProblem.timeout.message(situation: .cellular(vpn: false)),
                       HomeServerProblem.unreachableMessage(.cellular(vpn: false)))
        XCTAssertTrue(HomeServerProblem.timeout.message(situation: .wifi(vpn: false)).contains("時間内"))
    }

    func testPassphraseMessagesNameWhichPassphrase() {
        let ai = HomeServerProblem.wrongPassphrase(.aiToken).message(situation: .unknown)
        XCTAssertTrue(ai.contains("AIの合言葉が違います"))
        XCTAssertTrue(ai.contains("AI・Podcast"))
        XCTAssertTrue(ai.contains("つなぐ先"))
        let key = HomeServerProblem.wrongPassphrase(.serverKey).message(situation: .unknown)
        XCTAssertTrue(key.contains("、合言葉が違います"))
        XCTAssertTrue(key.contains("同期・秘書・朝の音声"))
        XCTAssertEqual(HomeServerProblem.wrongPassphrase(.aiToken).shortMessage, "AIの合言葉が違います")
        XCTAssertEqual(HomeServerProblem.missing(["アドレス", "合言葉"]).shortMessage, "アドレスと合言葉が入っていません")
        XCTAssertFalse(HomeServerPassphrase.serverKey.whereToFind.isEmpty)
        XCTAssertFalse(HomeServerPassphrase.aiToken.whereToFind.isEmpty)
    }

    func testConnectionMessageDetection() {
        XCTAssertTrue(HomeServerProblem.isConnectionMessage(HomeServerProblem.unreachableMessage(.unknown)))
        XCTAssertTrue(HomeServerProblem.isConnectionMessage(HomeServerProblem.offlineMessage))
        XCTAssertTrue(HomeServerProblem.isConnectionMessage(HomeServerProblem.certificate.message(situation: .unknown)))
        XCTAssertTrue(HomeServerProblem.isConnectionMessage(AIError.notConfigured.errorDescription ?? ""))
        XCTAssertFalse(HomeServerProblem.isConnectionMessage("Claudeの回答を読み取れませんでした"))
    }

    func testSecretaryOfflineBanner() {
        XCTAssertTrue(SecretaryViewController.offlineBannerText(.cellular(vpn: false)).contains("モバイル回線"))
        XCTAssertTrue(SecretaryViewController.offlineBannerText(.offline).hasPrefix("ネットにつながっていません"))
        XCTAssertTrue(SecretaryViewController.offlineBannerText(.wifi(vpn: false)).contains("WireGuard"))
    }

    func testNotifyStatusErrors() {
        XCTAssertEqual(NotifyServerError.status(401, passphrase: .aiToken, what: "Podcast").problem, .wrongPassphrase(.aiToken))
        XCTAssertEqual(NotifyServerError.status(503, passphrase: .aiToken, what: "Podcast").problem, .busy)
        let other = NotifyServerError.status(404, passphrase: .aiToken, what: "Podcastを読めませんでした")
        XCTAssertNil(other.problem)
        XCTAssertEqual(other.message, "Podcastを読めませんでした（404）")
        XCTAssertEqual(other.statusCode, 404)
    }

    // MARK: つなぐ先のまとめ

    func testNetworkGroups() {
        XCTAssertEqual(HomeServerProblem.timeout.networkGroup(situation: .wifi(vpn: false)), .unreachable)
        XCTAssertEqual(HomeServerProblem.unreachable.networkGroup(situation: .offline), .offline)
        XCTAssertEqual(HomeServerProblem.refused.networkGroup(situation: .cellular(vpn: false)), .unreachable)
        XCTAssertEqual(HomeServerProblem.refused.networkGroup(situation: .wifi(vpn: false)), .refused)
        XCTAssertNil(HomeServerProblem.wrongPassphrase(.aiToken).networkGroup(situation: .unknown))
        XCTAssertNil(HomeServerProblem.certificate.networkGroup(situation: .unknown))
    }

    func testCommonNetworkProblemMakesOneNotice() {
        let timeout = ConnectionCheckResult(problem: .timeout)
        let unreachable = ConnectionCheckResult(problem: .unreachable)
        let missing = ConnectionCheckResult(problem: .missing(["合言葉"]))
        let wrong = ConnectionCheckResult(problem: .wrongPassphrase(.aiToken))
        // 時間切れと届かないは、同じ「届かない」にまとめる。足りない欄の機能は数えない。
        XCTAssertEqual(ConnectionCheck.commonNetworkProblem([timeout, unreachable, missing, timeout],
                                                            situation: .cellular(vpn: false)), .unreachable)
        // 1つだけでは、まとめない。
        XCTAssertNil(ConnectionCheck.commonNetworkProblem([timeout, missing], situation: .unknown))
        // 理由が違えば、まとめない。
        XCTAssertNil(ConnectionCheck.commonNetworkProblem([timeout, wrong], situation: .unknown))
        // 1つでもつながれば、まとめない。
        XCTAssertNil(ConnectionCheck.commonNetworkProblem([timeout, timeout, .connected], situation: .unknown))
    }

    func testCombineMergesTheSameProblem() {
        let a = ConnectionCheckResult(problem: .unreachable)
        XCTAssertEqual(ConnectionCheck.combine([(label: "朝の音声", result: a), (label: "Podcast", result: a)]), a)
    }

    func testEachServiceSaysWhichPassphrase() {
        XCTAssertTrue(ConnectionService.sync.passphraseNeed.contains("「合言葉」"))
        XCTAssertTrue(ConnectionService.ai.passphraseNeed.contains("「AIの合言葉」"))
        XCTAssertTrue(ConnectionService.homeServer.passphraseNeed.contains("「合言葉」"))
        XCTAssertTrue(ConnectionService.homeServer.passphraseNeed.contains("「AIの合言葉」"))
        XCTAssertTrue(ConnectionService.ai.notReadyMessage.contains("つなぐ先"))
    }
}
