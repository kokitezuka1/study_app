import Foundation

// 家のサーバーにつながらないときの「なぜ」と「どうすれば」（画面を持たない、純粋な部分。テストする）。
//
// 前の版では、時間切れ・つながらない・合言葉の違いが、どれも「サーバーにつながりません（リクエストが
// タイムアウトになりました。）」のような技術的な文になり、つなぐ先では4つの機能が別々に赤い行を出していた。
// ここで1か所にまとめて、原因とすることを、ふつうの日本語で返す（AI・同期・秘書・朝の音声・Podcast・確かめ）。
//
// 家のサーバーは、家の Wi-Fi か WireGuard（VPN）からしか届かない。モバイル回線で VPN が見えなければ、そう言う。
// VPN の見分けは推測（家の中だけを通す WireGuard は見えないことがある）なので、はっきりしないときは両方を書く。

/// 端末のネットの様子（HomeNetworkMonitor が NWPathMonitor から作る）。
enum HomeNetworkSituation: Equatable, Sendable {
    /// まだ分からない（見張りを始めた直後・テスト）。
    case unknown
    /// ネットにつながっていない（機内モードなど）。
    case offline
    /// モバイル回線（4G/5G）。vpn: VPN らしいつなぎ口が見えるか（推測）。
    case cellular(vpn: Bool)
    /// Wi-Fi か有線（家の Wi-Fi かどうかは分からない）。
    case wifi(vpn: Bool)
    /// そのほか（VPN のつなぎ口だけが見える など）。
    case other(vpn: Bool)

    /// VPN らしいつなぎ口が見えるか（推測）。
    var vpnLikely: Bool {
        switch self {
        case .unknown, .offline: false
        case .cellular(let vpn), .wifi(let vpn), .other(let vpn): vpn
        }
    }

    var isOffline: Bool { self == .offline }

    /// モバイル回線だけで、VPN が見えない（家のサーバーには、まず届かない）。
    var isCellularWithoutVPN: Bool { self == .cellular(vpn: false) }

    /// 短い言葉（つなぐ先の小さな字）。
    var label: String {
        switch self {
        case .unknown: "ネットの様子を確かめています"
        case .offline: "ネットにつながっていません"
        case .cellular(let vpn): vpn ? "モバイル回線（VPNらしいつなぎ口あり）" : "モバイル回線（4G/5G）"
        case .wifi(let vpn): vpn ? "Wi-Fi（VPNらしいつなぎ口あり）" : "Wi-Fi"
        case .other(let vpn): vpn ? "VPN" : "ネットにつながっています"
        }
    }

    /// つなぎ口の名前から、VPN らしいかを推測する（WireGuard などは utun、IPsec は ipsec）。
    nonisolated static func looksLikeVPN(interfaceNames: [String]) -> Bool {
        let prefixes = ["utun", "ipsec", "ppp", "tun", "tap", "wg"]
        return interfaceNames.contains { name in
            let lower = name.lowercased()
            return prefixes.contains { lower.hasPrefix($0) }
        }
    }

    /// つなぎ口の種類から様子を決める（純粋な部分。HomeNetworkMonitor が NWPath から呼ぶ）。
    nonisolated static func from(satisfied: Bool, wifi: Bool, wired: Bool, cellular: Bool,
                                 interfaceNames: [String]) -> HomeNetworkSituation {
        guard satisfied else { return .offline }
        let vpn = looksLikeVPN(interfaceNames: interfaceNames)
        if wifi || wired { return .wifi(vpn: vpn) }
        if cellular { return .cellular(vpn: vpn) }
        return .other(vpn: vpn)
    }
}

/// どちらの合言葉か（家のサーバーには2つの合言葉がある）。
enum HomeServerPassphrase: Equatable, Sendable {
    /// 同期・秘書・朝の音声の合言葉（ヘッダー X-Printnote-Key）。
    case serverKey
    /// AI・Podcast の合言葉（Authorization: Bearer）。
    case aiToken

    var title: String {
        switch self {
        case .serverKey: "合言葉"
        case .aiToken: "AIの合言葉"
        }
    }

    /// 何に使うか。
    var usedBy: String {
        switch self {
        case .serverKey: "同期・秘書・朝の音声"
        case .aiToken: "AI・Podcast"
        }
    }

    /// どこで見つかるか（つなぐ先の「？」）。値そのものは書かない。
    var whereToFind: String {
        switch self {
        case .serverKey:
            "同期・秘書・朝の音声に使う合言葉です（サーバーの X-Printnote-Key）。"
                + "前のアプリには組み込まれていて、画面には出ません。"
                + "Mac が手元にあるときに scripts/make-home-defaults.py で組み込みの設定を作ると、ここは空のままで使えます。"
        case .aiToken:
            "AI と Podcast に使う合言葉です。前のアプリの設定「自宅サーバー・同期」の「AIの合言葉」で表示できます。"
                + "サーバーでは printnote-ai.env の AI_BRIDGE_TOKEN です。"
        }
    }
}

/// 家のサーバーにつながらない理由。
enum HomeServerProblem: Equatable, Sendable {
    /// 足りない欄（「アドレス」「合言葉」など）。
    case missing([String])
    /// アドレスの形が正しくない。
    case badAddress
    /// 端末がネットにつながっていない（モバイル通信が切ってある も含む）。
    case offline
    /// 家のサーバーに届かない（見つからない・途中で切れた）。
    case unreachable
    /// 時間内に返事が無い。
    case timeout
    /// サーバーは見つかったが受け付けない（止まっている・ポート番号が違う）。
    case refused
    /// 届いたが、合言葉が違う（401/403）。
    case wrongPassphrase(HomeServerPassphrase)
    /// 証明書を確かめられない。
    case certificate
    /// 届いたが、置き場が無い（404。ポート番号の間違いが多い）。
    case notFound
    /// サーバーが混んでいる（503）。
    case busy
    /// サーバーの中のエラー（5xx）。
    case serverError(Int)
    /// そのほか（そのまま出す文）。
    case other(String)

    // MARK: 失敗から理由へ

    /// 通信の失敗（URLError の種類）から。
    nonisolated static func from(urlErrorCode code: URLError.Code) -> HomeServerProblem {
        switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return .offline
        case .timedOut:
            return .timeout
        case .cannotConnectToHost:
            return .refused
        case .cannotFindHost, .dnsLookupFailed, .networkConnectionLost, .callIsActive, .cannotLoadFromNetwork:
            return .unreachable
        // 証明書の確かめで断ると .cancelled になる（HomeServerTrust）。利用者の取り消しは呼ぶ側が先に見る。
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .secureConnectionFailed, .clientCertificateRejected,
             .clientCertificateRequired, .cancelled:
            return .certificate
        case .badURL, .unsupportedURL:
            return .badAddress
        case .badServerResponse, .cannotParseResponse, .zeroByteResource, .cannotDecodeRawData, .cannotDecodeContentData:
            return .other("家のサーバーの返事が読めませんでした。少し待ってからもう一度試してください。")
        default:
            return .unreachable
        }
    }

    /// HTTP の状態の番号から（うまくいった番号なら nil）。passphrase: その問い合わせで送った合言葉。
    nonisolated static func from(status: Int, passphrase: HomeServerPassphrase) -> HomeServerProblem? {
        switch status {
        case 200..<300: return nil
        case 401, 403: return .wrongPassphrase(passphrase)
        case 404: return .notFound
        case 503: return .busy
        case 500..<600: return .serverError(status)
        case 0: return .unreachable
        default: return .other("家のサーバーから思わぬ返事がありました（\(status)）。")
        }
    }

    /// いろいろな失敗から（家のサーバーの問題と分からなければ nil）。
    nonisolated static func classify(_ error: Error, passphrase: HomeServerPassphrase = .serverKey) -> HomeServerProblem? {
        if let url = error as? URLError { return from(urlErrorCode: url.code) }
        if let ai = error as? AIError {
            switch ai {
            case .notConfigured: return .missing(["アドレスかAIの合言葉"])
            case .unreachable(let detail): return detail == AIError.badURLDetail ? .badAddress : .unreachable
            case .refused: return .refused
            case .timeout: return .timeout
            case .certificate: return .certificate
            case .server(let status, _): return from(status: status, passphrase: .aiToken)
            default: return nil
            }
        }
        if let sync = error as? HomeSyncError {
            switch sync {
            case .notConfigured: return .missing(["アドレスか合言葉"])
            case .unreachable: return .unreachable
            case .timeout: return .timeout
            case .certificate: return .certificate
            case .server(let status, _): return from(status: status, passphrase: .serverKey)
            }
        }
        if let secretary = error as? SecretaryTransportError {
            switch secretary {
            case .notConfigured: return .missing(["アドレスか合言葉"])
            case .badResponse(let status, _): return from(status: status, passphrase: .serverKey)
            case .invalidData: return nil
            }
        }
        if let notify = error as? NotifyServerError { return notify.problem }
        return nil
    }

    // MARK: 文

    /// 道（家の Wi-Fi・VPN・ネット）の問題のまとまり。同じまとまりの失敗は、つなぐ先で1つのお知らせにまとめる。
    /// 道の問題でなければ nil。
    func networkGroup(situation: HomeNetworkSituation) -> HomeServerProblem? {
        switch self {
        case .offline: return .offline
        case .unreachable, .timeout: return situation.isOffline ? .offline : .unreachable
        case .refused: return situation.isCellularWithoutVPN ? .unreachable : .refused
        default: return nil
        }
    }

    /// 行に出す短い文（何が起きたかだけ）。
    var shortMessage: String {
        switch self {
        case .missing(let fields): fields.joined(separator: "と") + "が入っていません"
        case .badAddress: "アドレスの形が正しくありません"
        case .offline: "ネットにつながっていません"
        case .unreachable: "家のサーバーに届きません"
        case .timeout: "時間内に返事がありません"
        case .refused: "サーバーが受け付けていません"
        case .wrongPassphrase(let passphrase): passphrase.title + "が違います"
        case .certificate: "サーバーの証明書を確かめられません"
        case .notFound: "置き場が見つかりません（ポート番号を確認）"
        case .busy: "サーバーが混んでいます"
        case .serverError(let status): "サーバーのエラーです（\(status)）"
        case .other(let text): text
        }
    }

    /// 原因とすること（ネットの様子に合わせて）。
    func message(situation: HomeNetworkSituation) -> String {
        switch self {
        case .missing(let fields):
            return fields.joined(separator: "と") + "が入っていません。設定の「つなぐ先」で入れてください。"
        case .badAddress:
            return "アドレスの形が正しくありません。設定の「つなぐ先」で https:// から入れ直してください。"
        case .offline:
            return Self.offlineMessage
        case .unreachable:
            return Self.unreachableMessage(situation)
        case .timeout:
            if situation.isOffline || situation.isCellularWithoutVPN { return Self.unreachableMessage(situation) }
            return "家のサーバーから時間内に返事がありません。家のWi-FiかWireGuard（VPN）につながっているか確かめてください。"
                + "つながっているなら、サーバーが混んでいるか止まっているかもしれません。少し待ってからもう一度試してください。"
        case .refused:
            if situation.isOffline || situation.isCellularWithoutVPN { return Self.unreachableMessage(situation) }
            return "家のサーバーは見つかりましたが、受け付けていません。サーバーが止まっているか、アドレスのポート番号が違うかもしれません。"
                + "サーバーが動いているか確かめてください。"
        case .wrongPassphrase(let passphrase):
            return "家のサーバーには届きましたが、\(passphrase.title)が違います。"
                + "設定の「つなぐ先」で\(passphrase.title)（\(passphrase.usedBy)に使う合言葉）を入れ直してください。"
        case .certificate:
            return "家のサーバーの証明書を確かめられません。外のWi-Fiにいるなら、WireGuard（VPN）をオンにしてからもう一度試してください。"
                + "家のWi-Fiなら、設定の「つなぐ先」でルート証明書を貼り付けるか、端末にルート証明書を入れてください。"
        case .notFound:
            return "家のサーバーには届きましたが、置き場が見つかりません。アドレスのポート番号が合っているか確かめてください。"
        case .busy:
            return "家のサーバーが別の仕事で混んでいます。少し待ってからもう一度試してください。"
        case .serverError(let status):
            return "家のサーバーの中でエラーが起きました（\(status)）。少し待ってからもう一度試してください。"
        case .other(let text):
            return text
        }
    }

    /// 今のネットの様子での文（HomeNetworkMonitor を読む）。
    var currentMessage: String { message(situation: HomeNetworkMonitor.shared.situation) }

    static let offlineMessage = "この端末がネットにつながっていません。Wi-Fiかモバイル回線につないでから試してください。"

    /// 家のサーバーに届かないときの文。
    nonisolated static func unreachableMessage(_ situation: HomeNetworkSituation) -> String {
        switch situation {
        case .offline:
            return offlineMessage
        case .cellular(vpn: false):
            return "家のサーバーに届きません。今はモバイル回線（4G/5G）なので、家のWi-Fiにつなぐか、WireGuard（VPN）をオンにしてから試してください。"
        case .wifi(vpn: false):
            return "家のサーバーに届きません。家のWi-Fiでなければ、WireGuard（VPN）をオンにしてから試してください。"
                + "家のWi-Fiなら、サーバーが止まっているかもしれません。"
        case .cellular(vpn: true), .wifi(vpn: true), .other(vpn: true):
            return "家のサーバーに届きません。VPNらしいつなぎ口は見えますが、WireGuard（VPN）がつながっているか、"
                + "家のサーバーが動いているかを確かめてください。"
        case .unknown, .other(vpn: false):
            return "家のサーバーに届きません。家のWi-FiかWireGuard（VPN）につないでから試してください。"
        }
    }

    /// 家のサーバーへのつなぎ方の文か（ここの文は「家のサーバー」「つなぐ先」などを含む）。
    /// エージェント・囲んで質問のお知らせに「つなぐ先を開く」を出すかを決める。
    nonisolated static func isConnectionMessage(_ text: String) -> Bool {
        ["家のサーバー", "つなぐ先", "ネットにつながっていません", "AIの合言葉"].contains { text.contains($0) }
    }

    /// 失敗を文にする（家のサーバーの問題でなければ nil）。
    static func describe(_ error: Error, passphrase: HomeServerPassphrase = .serverKey) -> String? {
        classify(error, passphrase: passphrase)?.currentMessage
    }
}
