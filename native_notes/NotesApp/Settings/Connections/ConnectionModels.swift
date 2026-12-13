import Foundation

// 「つなぐ先（家のサーバー）」の決まり（画面を持たない、純粋な部分）。
//
// 家のサーバーの上で、同期・AI・秘書・朝の音声/Podcast が動く。今までは機能ごとに別の画面で
// アドレスと合言葉を入れていた。ここでは「共通の設定」（アドレス・予備のアドレス・合言葉・AIの合言葉・
// ルート証明書）を1か所に持ち、「共通の設定を使う」機能には同じ値を配る。
// 機能ごとに違う値にしたいとき（個別）は、その機能の今までの画面で入れる。

/// 家のサーバーにつなぐ機能。
enum ConnectionService: String, CaseIterable, Sendable {
    /// ノートと単語帳の同期（PocketBase。合言葉は X-Printnote-Key）。
    case sync
    /// AI 中継（ノートのAI・AIで学ぶ・翻訳。合言葉は Authorization: Bearer）。
    case ai
    /// 秘書（PocketBase の kv。合言葉は X-Printnote-Key）。
    case secretary
    /// 朝の音声（kv と blobs。X-Printnote-Key）と Podcast（AI。Bearer）。
    case homeServer

    var title: String {
        switch self {
        case .sync: "ノートの同期"
        case .ai: "AI"
        case .secretary: "秘書"
        case .homeServer: "朝の音声・Podcast"
        }
    }

    /// 何に使うか（一覧の小さな字）。
    var purpose: String {
        switch self {
        case .sync: "ノートと単語帳を、ほかの端末とそろえます"
        case .ai: "ノートへの質問・AIで書き換え・AIで学ぶ・翻訳"
        case .secretary: "秘書との会話・承認・依頼"
        case .homeServer: "朝の学校連絡の音声と、Podcast づくり"
        }
    }

    var symbol: String {
        switch self {
        case .sync: "arrow.triangle.2.circlepath"
        case .ai: "sparkles"
        case .secretary: "person.crop.circle.badge.checkmark"
        case .homeServer: "headphones"
        }
    }

    /// どの合言葉を使うか（ふつうの言葉で。つなぐ先の行の小さな字）。
    var passphraseNeed: String {
        switch self {
        case .sync, .secretary: "「合言葉」を使います"
        case .ai: "「AIの合言葉」を使います"
        case .homeServer: "朝の音声は「合言葉」、Podcastは「AIの合言葉」を使います"
        }
    }

    /// まだ使えないときの見出し（AI・同期などの入口で、どこでも同じ言い方）。
    var notReadyTitle: String {
        switch self {
        case .sync: "同期はまだ使えません"
        case .ai: "AIはまだ使えません"
        case .secretary: "秘書はまだ使えません"
        case .homeServer: "朝の音声・Podcastはまだ使えません"
        }
    }

    /// まだ使えないときの説明（何が要るか・どこで入れるか）。
    var notReadyMessage: String {
        switch self {
        case .sync, .secretary:
            "家のサーバーのアドレスと「合言葉」（同期・秘書・朝の音声に使う合言葉）が要ります。設定の「つなぐ先」で入れてください。"
        case .ai:
            "家のサーバーのアドレスと「AIの合言葉」（AI・Podcastに使う合言葉）が要ります。設定の「つなぐ先」で入れてください。"
        case .homeServer:
            "家のサーバーのアドレスと、朝の音声には「合言葉」、Podcastには「AIの合言葉」が要ります。設定の「つなぐ先」で入れてください。"
        }
    }

    /// 合言葉（X-Printnote-Key）を使うか。
    var usesServerKey: Bool { self != .ai }
    /// AI の合言葉（Bearer）を使うか。
    var usesAIToken: Bool { self == .ai || self == .homeServer }
    /// 予備のアドレスを持てるか（同期はいくつでも、AI は1つ）。
    var usesBackupAddress: Bool { self == .sync || self == .ai }
    /// ルート証明書を持てるか。
    var usesCertificate: Bool { self == .sync || self == .ai }
}

/// 共通の設定を使うか、その機能だけの値（個別）を使うか。
enum ConnectionMode: String, Sendable {
    case shared
    case custom

    var label: String {
        switch self {
        case .shared: "共通の設定"
        case .custom: "個別の設定"
        }
    }
}

/// つなぐ先の値（共通の設定にも、機能ごとの今の値にも使う）。
struct ConnectionValues: Equatable, Sendable {
    /// 例 `https://（家のサーバー）:（ポート）`。
    var address = ""
    /// 予備のアドレス（家の LAN と VPN など）。いくつかあるときは「,」で区切る。
    var backupAddress = ""
    /// 合言葉（同期・秘書・朝の音声。X-Printnote-Key）。
    var serverKey = ""
    /// AI の合言葉（AI・Podcast。Bearer）。
    var aiToken = ""
    /// 端末に入れていないルート証明書（PEM）。
    var rootCertificatePEM = ""

    /// 前後の空白と末尾の / を外す。
    nonisolated static func cleanAddress(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// 予備のアドレスを1つずつ（空・重複・主のアドレスと同じものは外す）。
    var backupList: [String] {
        let main = Self.cleanAddress(address)
        var seen: Set<String> = main.isEmpty ? [] : [main]
        var out: [String] = []
        for part in backupAddress.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" || $0 == "、" }) {
            let clean = Self.cleanAddress(String(part))
            if clean.isEmpty || !seen.insert(clean).inserted { continue }
            out.append(clean)
        }
        return out
    }

    /// 空白を整えた形（比べるとき・保存するとき）。
    var normalized: ConnectionValues {
        ConnectionValues(
            address: Self.cleanAddress(address),
            backupAddress: backupList.joined(separator: ", "),
            serverKey: serverKey.trimmingCharacters(in: .whitespacesAndNewlines),
            aiToken: aiToken.trimmingCharacters(in: .whitespacesAndNewlines),
            rootCertificatePEM: rootCertificatePEM.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// その機能が使う欄だけを残した形（整えたもの。AI の予備は1つだけ）。
    func limited(to service: ConnectionService) -> ConnectionValues {
        var v = normalized
        if !service.usesBackupAddress {
            v.backupAddress = ""
        } else if service == .ai {
            v.backupAddress = v.backupList.first ?? ""
        }
        if !service.usesServerKey { v.serverKey = "" }
        if !service.usesAIToken { v.aiToken = "" }
        if !service.usesCertificate { v.rootCertificatePEM = "" }
        return v
    }

    /// アドレスが http(s) の形か（空はよい）。
    nonisolated static func isValidAddress(_ text: String) -> Bool {
        let t = cleanAddress(text)
        if t.isEmpty { return true }
        guard let url = URL(string: t), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host?.isEmpty == false else { return false }
        return true
    }

    /// 形の正しくないアドレス（主と予備）。無ければ nil。
    var invalidAddress: String? {
        ([Self.cleanAddress(address)] + backupList).first { !Self.isValidAddress($0) }
    }
}

/// 画面に出す1回分の設定（共通の値・機能ごとの使い方・機能ごとに今しまってある値）。
struct ConnectionSettings: Equatable, Sendable {
    var shared = ConnectionValues()
    var modes: [ConnectionService: ConnectionMode] = [:]
    /// 機能ごとに、今までの置き場所にしまってある値。
    var stored: [ConnectionService: ConnectionValues] = [:]

    func mode(for service: ConnectionService) -> ConnectionMode { modes[service] ?? .shared }

    /// その機能が実際に使う値。共通なら共通の値、個別ならしまってある値。
    func effective(for service: ConnectionService) -> ConnectionValues {
        switch mode(for: service) {
        case .shared: shared.limited(to: service)
        case .custom: (stored[service] ?? ConnectionValues()).limited(to: service)
        }
    }

    /// 共通の設定を使うはずなのに、今までの置き場所に別の値が入っている（ほかの画面で書き換えた）か。
    /// 次に共通の設定を保存すると、共通の値で上書きされる。
    func isOutOfSync(_ service: ConnectionService) -> Bool {
        guard mode(for: service) == .shared else { return false }
        return (stored[service] ?? ConnectionValues()).limited(to: service) != shared.limited(to: service)
    }

    /// 今その機能が本当に使っている値（ずれていれば、今までの置き場所にある値）。
    func valuesInUse(for service: ConnectionService) -> ConnectionValues {
        isOutOfSync(service) ? (stored[service] ?? ConnectionValues()).limited(to: service) : effective(for: service)
    }

    /// 足りないもの（「アドレス」「合言葉」など）。空ならそろっている。
    /// builtIn: 空の欄に使う組み込みの値（それで埋まる欄は足りないと言わない）。
    func missing(for service: ConnectionService, builtIn: HomeServerDefaults = .empty) -> [String] {
        Self.missing(builtIn.applied(to: effective(for: service), for: service), service: service)
    }

    nonisolated static func missing(_ values: ConnectionValues, service: ConnectionService) -> [String] {
        let v = values.limited(to: service)
        var out: [String] = []
        if v.address.isEmpty { out.append("アドレス") }
        switch service {
        case .sync, .secretary:
            if v.serverKey.isEmpty { out.append("合言葉") }
        case .ai:
            if v.aiToken.isEmpty { out.append("AIの合言葉") }
        case .homeServer:
            // 朝の音声は合言葉、Podcast は AI の合言葉。どちらか1つあれば片方は使える。
            if v.serverKey.isEmpty && v.aiToken.isEmpty { out.append("合言葉") }
        }
        return out
    }

    // MARK: 今までの値から読み取る（初めて開いたとき）

    /// 機能ごとの値から、共通の設定の候補を作る（いちばん広く使う「自宅サーバー」→同期→AI→秘書の順に、最初に見つかった値）。
    nonisolated static func inferShared(from stored: [ConnectionService: ConnectionValues]) -> ConnectionValues {
        func first(_ order: [ConnectionService], _ pick: (ConnectionValues) -> String) -> String {
            for service in order {
                let value = pick((stored[service] ?? ConnectionValues()).limited(to: service))
                if !value.isEmpty { return value }
            }
            return ""
        }
        return ConnectionValues(
            address: first([.homeServer, .sync, .ai, .secretary]) { $0.address },
            backupAddress: first([.sync, .ai]) { $0.backupAddress },
            serverKey: first([.sync, .homeServer, .secretary]) { $0.serverKey },
            aiToken: first([.ai, .homeServer]) { $0.aiToken },
            rootCertificatePEM: first([.sync, .ai]) { $0.rootCertificatePEM }
        )
    }

    /// まだ選んでいない機能の使い方を決める。しまってある値が共通の値とぶつからなければ（空か同じなら）共通、
    /// 1つでも違えば個別（今の動きを変えないため）。
    nonisolated static func inferMode(service: ConnectionService, stored: ConnectionValues, shared: ConnectionValues) -> ConnectionMode {
        let mine = stored.limited(to: service)
        let common = shared.limited(to: service)
        let pairs: [(String, String)] = [
            (mine.address, common.address),
            (mine.backupAddress, common.backupAddress),
            (mine.serverKey, common.serverKey),
            (mine.aiToken, common.aiToken),
            (mine.rootCertificatePEM, common.rootCertificatePEM),
        ]
        for (own, other) in pairs where !own.isEmpty && own != other {
            return .custom
        }
        return .shared
    }
}
