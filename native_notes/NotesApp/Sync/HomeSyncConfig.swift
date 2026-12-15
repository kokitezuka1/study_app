import Foundation
import Security

/// 「前もって保存」（ページの画像と文字の配置を、先に手元へ入れておく）をいつするか。端末ごと。
enum HomeSyncPrefetchMode: String, CaseIterable, Sendable {
    case off
    case wifi
    case wifiCharging
    case always

    var label: String {
        switch self {
        case .off: "しない"
        case .wifi: "Wi-Fi のとき"
        case .wifiCharging: "Wi-Fi で充電中のとき"
        case .always: "いつでも"
        }
    }

    /// 条件を満たすか。
    func allows(onWiFi: Bool, charging: Bool) -> Bool {
        switch self {
        case .off: false
        case .always: true
        case .wifi: onWiFi
        case .wifiCharging: onWiFi && charging
        }
    }
}

/// 家のサーバーへの接続の設定（端末ごと）。アドレスは本人が入れる。ここに読み書きするのは保存した値だけで、
/// 空の欄に組み込みの値（HomeServerDefaults）を当てはめるのは HomeSyncController（`effectiveConfig`）。
/// 合言葉はキーチェーン（HomeSyncKeychain）に置き、ここには持たない。
struct HomeSyncConfig: Equatable, Sendable {
    /// 例 `https://<サーバー>:<ポート>`。2つ目からは予備（家の LAN と VPN など）。
    var addresses: [String] = []
    /// 端末に入れていないルート証明書（PEM）。無ければ空。
    var rootCertificatePEM = ""
    var enabled = true
    var prefetch: HomeSyncPrefetchMode = .wifi
    /// 変わったらすぐ受け取る（PocketBase の realtime。Sync/HomeRealtime.swift）。最初はオフ:
    /// 合言葉のヘッダーで realtime まで通るかはサーバーの設定しだいなので、入れた端末だけで使う。
    /// つながらなくても、今までの見回りの受信で同期する。
    var realtime = false

    var cleanAddresses: [String] { URLSessionHomeTransport.cleanAddresses(addresses) }
    var hasAddress: Bool { !cleanAddresses.isEmpty }

    private static let addressesKey = "homeSync.addresses"
    private static let pemKey = "homeSync.rootCertificate"
    private static let enabledKey = "homeSync.enabled"
    private static let prefetchKey = "homeSync.prefetch"
    private static let realtimeKey = "homeSync.realtime"

    static func load(_ defaults: UserDefaults = .standard) -> HomeSyncConfig {
        var config = HomeSyncConfig()
        config.addresses = defaults.stringArray(forKey: addressesKey) ?? []
        config.rootCertificatePEM = defaults.string(forKey: pemKey) ?? ""
        config.enabled = defaults.object(forKey: enabledKey) as? Bool ?? true
        config.prefetch = defaults.string(forKey: prefetchKey).flatMap(HomeSyncPrefetchMode.init(rawValue:)) ?? .wifi
        config.realtime = defaults.object(forKey: realtimeKey) as? Bool ?? false
        return config
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(cleanAddresses, forKey: Self.addressesKey)
        defaults.set(rootCertificatePEM.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.pemKey)
        defaults.set(enabled, forKey: Self.enabledKey)
        defaults.set(prefetch.rawValue, forKey: Self.prefetchKey)
        defaults.set(realtime, forKey: Self.realtimeKey)
    }

    /// アドレスが http(s) の形か（空はよい）。
    static func isValidAddress(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        guard let url = URL(string: t), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host?.isEmpty == false else { return false }
        return true
    }
}

/// 同期の合言葉（X-Printnote-Key）をキーチェーンに置く。
enum HomeSyncKeychain {
    static let service = "com.kokitezuka.printnote.homesync"
    static let syncKeyAccount = "syncKey"

    static func read(account: String = syncKeyAccount, service: String = service) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 書く（nil か空なら消す）。書けたら true。
    @discardableResult
    static func write(_ value: String?, account: String = syncKeyAccount, service: String = service) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(base as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(value.utf8)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
