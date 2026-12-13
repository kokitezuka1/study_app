import Foundation

// 自宅サーバーの「組み込みの値」（今のアプリの home_server_secrets.dart と同じ働き）。
//
// アプリの中の `HomeServerDefaults.plist`（git に入れない。Mac で scripts/make-home-defaults.py が作る）に、
// サーバーのアドレス・予備のアドレス・AI の合言葉・同期の合言葉・ルート証明書を入れておく。
// 設定で入れた値が空の欄だけ、この値を使う（入れた値が勝つ。欄を空にすると組み込みの値に戻る）。
// ファイルが無ければ、どれも空（今までどおり、本人が設定で入れる）。
// 値は画面にも記録（print など）にも出さない。画面には「組み込みの値を使っています」とだけ出す。

/// 組み込みの値（アプリに入っている plist から読む。無ければ空）。
struct HomeServerDefaults: Equatable, Sendable {
    /// いつものアドレス（今のアプリの homeServerDefaultUrl）。
    var baseURL = ""
    /// 同じサーバーのほかのアドレス（家の LAN と VPN など。今のアプリの homeServerUrls）。
    var alternateURLs: [String] = []
    /// AI 中継の合言葉（homeServerDefaultAiToken）。
    var aiToken = ""
    /// 同期の合言葉（X-Printnote-Key。homeServerSyncKey）。
    var syncKey = ""
    /// Caddy の内部ルート証明書（PEM。homeServerRootCertificate）。
    var rootCertificatePEM = ""

    /// アプリに入れるファイルの名前（拡張子 plist）。
    static let resourceName = "HomeServerDefaults"
    /// 画面の欄に出す言葉（値そのものは出さない）。
    static let placeholder = "組み込みの値を使っています"

    /// 何も組み込まない（テストと、ファイルが無いとき）。
    static let empty = HomeServerDefaults()

    /// アプリに入っている値。初めて使うときに1回だけ読む。
    static let bundled: HomeServerDefaults = load(bundle: .main)

    /// バンドルから読む（無い・読めないときは空）。
    static func load(bundle: Bundle) -> HomeServerDefaults {
        guard let url = bundle.url(forResource: resourceName, withExtension: "plist")
                ?? bundle.url(forResource: resourceName, withExtension: "plist", subdirectory: "Resources"),
              let data = try? Data(contentsOf: url) else { return .empty }
        return HomeServerDefaults(plistData: data) ?? .empty
    }

    /// どの値も入っていないか。
    var isEmpty: Bool { knownURLs.isEmpty && aiToken.isEmpty && syncKey.isEmpty && rootCertificatePEM.isEmpty }

    /// 組み込みのアドレスの一覧（いつものアドレスが先。空・重複は外す）。
    var knownURLs: [String] { Self.cleanList([baseURL] + alternateURLs) }

    var hasAddress: Bool { !knownURLs.isEmpty }
    var hasAIToken: Bool { !aiToken.isEmpty }
    var hasSyncKey: Bool { !syncKey.isEmpty }
    var hasCertificate: Bool { !rootCertificatePEM.isEmpty }

    // MARK: 決まり（純粋な部分。テストする）

    /// 前後の空白と末尾の / を外す。
    nonisolated static func cleanURL(_ url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// アドレスを整える（空・重複を外す。順は保つ）。
    nonisolated static func cleanList(_ urls: [String]) -> [String] {
        var out: [String] = []
        for url in urls {
            let c = cleanURL(url)
            if !c.isEmpty, !out.contains(c) { out.append(c) }
        }
        return out
    }

    /// 保存した値が空なら組み込みの値（保存した値が勝つ）。
    nonisolated static func pick(_ saved: String, _ builtIn: String) -> String {
        saved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? builtIn : saved
    }

    /// 試すアドレスの順（今のアプリの HomeServerClient._bases と同じ考え）。
    /// - 保存したアドレスが無ければ、組み込みのアドレスを全部。
    /// - 保存したアドレスに組み込みのアドレスが入っていれば（同じサーバー）、組み込みのほかのアドレスも後ろに足す。
    /// - そうでなければ（本人が別のサーバーを入れた）、保存したアドレスだけ。
    /// 最後につながったアドレスを先にするのは、それぞれの通信の部分（AIClient・URLSessionHomeTransport）がする。
    func addresses(saved: [String]) -> [String] {
        let mine = Self.cleanList(saved)
        let known = knownURLs
        if mine.isEmpty { return known }
        guard mine.contains(where: { known.contains($0) }) else { return mine }
        return Self.cleanList(mine + known)
    }

    /// 確かめに使うルート証明書（今のアプリと同じく、組み込みの証明書と貼り付けた証明書の両方を使う）。
    func certificates(saved: String) -> String {
        let mine = saved.trimmingCharacters(in: .whitespacesAndNewlines)
        let builtIn = rootCertificatePEM
        if mine.isEmpty { return builtIn }
        if builtIn.isEmpty || mine.contains(builtIn) { return mine }
        return mine + "\n" + builtIn
    }

    // MARK: それぞれの設定に当てはめる

    /// AI の設定（空の欄だけ組み込みの値）。アドレスは組み込みの一覧も試す（3つ目からは extraURLs）。
    func applied(to settings: AIServerSettings) -> AIServerSettings {
        var s = settings
        let list = addresses(saved: [settings.baseURL, settings.alternateURL])
        s.baseURL = list.first ?? ""
        s.alternateURL = list.count > 1 ? list[1] : ""
        s.extraURLs = Array(list.dropFirst(2))
        s.token = Self.pick(settings.token, aiToken).trimmingCharacters(in: .whitespacesAndNewlines)
        s.rootCertificatePEM = certificates(saved: settings.rootCertificatePEM)
        return s
    }

    /// 同期の設定（アドレスと証明書。同期を使うか・前もって保存はそのまま）。
    func applied(to config: HomeSyncConfig) -> HomeSyncConfig {
        var c = config
        c.addresses = addresses(saved: config.addresses)
        c.rootCertificatePEM = certificates(saved: config.rootCertificatePEM)
        return c
    }

    /// 同期の合言葉（保存した合言葉が空なら組み込みの合言葉）。
    func effectiveSyncKey(saved: String) -> String {
        Self.pick(saved, syncKey).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 朝の音声・Podcast の設定（アドレスは1つだけ使う）。
    func applied(to settings: NotifyServerSettings) -> NotifyServerSettings {
        var s = settings
        s.baseURL = Self.pick(settings.baseURL, knownURLs.first ?? "")
        s.aiToken = Self.pick(settings.aiToken, aiToken)
        s.syncKey = Self.pick(settings.syncKey, syncKey)
        return s
    }

    /// 「つなぐ先」の値（確かめ・足りないものの表示に使う）。秘書は組み込みの値を使わないので、そのまま。
    func applied(to values: ConnectionValues, for service: ConnectionService) -> ConnectionValues {
        guard service != .secretary else { return values.limited(to: service) }
        var v = values.normalized
        let list = addresses(saved: [v.address] + v.backupList)
        v.address = list.first ?? ""
        v.backupAddress = list.dropFirst().joined(separator: ", ")
        v.serverKey = Self.pick(v.serverKey, syncKey)
        v.aiToken = Self.pick(v.aiToken, aiToken)
        v.rootCertificatePEM = certificates(saved: v.rootCertificatePEM)
        return v.limited(to: service)
    }

    /// 欄が空のときに出す言葉（組み込みの値があれば「組み込みの値を使っています」、無ければ normal）。
    static func fieldPlaceholder(_ hasBuiltIn: Bool, otherwise normal: String) -> String {
        hasBuiltIn ? placeholder : normal
    }
}

extension HomeServerDefaults {
    /// plist の中身（辞書）から作る。キー: baseURL・alternateURLs（文字の配列）・aiToken・syncKey・rootCertificatePEM。
    init?(plistData: Data) {
        guard let object = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dictionary = object as? [String: Any] else { return nil }
        self.init(dictionary: dictionary)
    }

    init(dictionary: [String: Any]) {
        func text(_ key: String) -> String {
            ((dictionary[key] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let alternates = ((dictionary["alternateURLs"] as? [Any]) ?? []).compactMap { $0 as? String }
        self.init(
            baseURL: Self.cleanURL(text("baseURL")),
            alternateURLs: Self.cleanList(alternates),
            aiToken: text("aiToken"),
            syncKey: text("syncKey"),
            rootCertificatePEM: text("rootCertificatePEM")
        )
    }
}
