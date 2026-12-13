import Foundation

// 「つなぐ先」の読み書き。
//
// 機能ごとの値は、今までと同じ置き場所（同じ UserDefaults のキー・同じキーチェーンの service/account）に、
// できるだけ今までの読み書きの関数（HomeSyncConfig.load/save・AISettingsStore.loadStored/save など）を通して読み書きする。
// 読むのは保存した値だけ（組み込みの値 HomeServerDefaults は混ぜない。混ぜると、保存のときに書き込んでしまう）。
// だから前に入れた値はそのまま出てきて、それぞれの通信の部分は何も変えなくてよい。
// 新しく足すのは共通の設定と使い方だけで、キーはすべて「connections.」で始める。

/// キーチェーンの読み書きの口（本物はキーチェーン。テストでは差し替える）。値は画面にも記録にも出さない。
protocol ConnectionSecretStore: Sendable {
    /// 無ければ空文字。
    func read(service: String, account: String) -> String
    /// 空文字なら消す。
    func write(_ value: String, service: String, account: String)
}

/// 本物。今までのそれぞれの読み書き（同じ service・account・保護の種類）にそのまま回す。
struct KeychainConnectionSecretStore: ConnectionSecretStore {
    init() {}

    func read(service: String, account: String) -> String {
        switch service {
        case NotifyKeychain.service:
            return NotifyKeychain.read(account, service: service)
        case KeychainSecretStore.standard.service:
            return KeychainSecretStore(service: service).string(for: account) ?? ""
        case SecretaryConnectionSettings.keychainService where account == SecretaryConnectionSettings.keychainAccount:
            return SecretaryConnectionSettings.passphrase
        default:
            // 同期の合言葉と、共通の設定の合言葉（HomeSyncKeychain はどの service でも読み書きできる）。
            return HomeSyncKeychain.read(account: account, service: service) ?? ""
        }
    }

    func write(_ value: String, service: String, account: String) {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch service {
        case NotifyKeychain.service:
            NotifyKeychain.write(clean, account: account, service: service)
        case KeychainSecretStore.standard.service:
            KeychainSecretStore(service: service).set(clean, for: account)
        case SecretaryConnectionSettings.keychainService where account == SecretaryConnectionSettings.keychainAccount:
            SecretaryConnectionSettings.passphrase = clean
        default:
            HomeSyncKeychain.write(clean.isEmpty ? nil : clean, account: account, service: service)
        }
    }
}

/// AISettingsStore.load/save に渡すための形（AI の service に固定する）。
struct ConnectionAISecrets: AISecretStore {
    let store: any ConnectionSecretStore
    let service: String

    func string(for account: String) -> String? {
        let value = store.read(service: service, account: account)
        return value.isEmpty ? nil : value
    }

    func set(_ value: String?, for account: String) {
        store.write(value ?? "", service: service, account: account)
    }
}

/// 「つなぐ先」の設定を読み書きする。
struct ConnectionSettingsStore {
    // 新しく足すキー（すべて「connections.」で始める）。
    static let versionKey = "connections.version"
    static let sharedAddressKey = "connections.shared.address"
    static let sharedBackupKey = "connections.shared.backupAddress"
    static let sharedCertificateKey = "connections.shared.rootCertificatePEM"
    static let modeKeyPrefix = "connections.mode."
    static let keychainService = "com.kokitezuka.printnote.connections"
    static let serverKeyAccount = "sharedServerKey"
    static let aiTokenAccount = "sharedAIToken"

    static func modeKey(_ service: ConnectionService) -> String { Self.modeKeyPrefix + service.rawValue }

    /// 新しく足した UserDefaults のキー（テストと README のため）。
    static var newDefaultsKeys: [String] {
        [Self.versionKey, Self.sharedAddressKey, Self.sharedBackupKey, Self.sharedCertificateKey]
            + ConnectionService.allCases.map { Self.modeKey($0) }
    }

    let defaults: UserDefaults
    let secrets: any ConnectionSecretStore

    init(defaults: UserDefaults = .standard, secrets: any ConnectionSecretStore = KeychainConnectionSecretStore()) {
        self.defaults = defaults
        self.secrets = secrets
    }

    /// 共通の設定を一度でも保存したか（まだなら、今までの値から読み取る）。
    var hasSavedShared: Bool { defaults.object(forKey: Self.versionKey) != nil }

    private var aiSecrets: ConnectionAISecrets {
        ConnectionAISecrets(store: secrets, service: KeychainSecretStore.standard.service)
    }

    // MARK: 読む

    func load() -> ConnectionSettings {
        var stored: [ConnectionService: ConnectionValues] = [:]
        for service in ConnectionService.allCases { stored[service] = readService(service) }
        let shared = hasSavedShared ? readShared() : ConnectionSettings.inferShared(from: stored)
        var modes: [ConnectionService: ConnectionMode] = [:]
        for service in ConnectionService.allCases {
            if let raw = defaults.string(forKey: Self.modeKey(service)), let mode = ConnectionMode(rawValue: raw) {
                modes[service] = mode
            } else {
                modes[service] = ConnectionSettings.inferMode(
                    service: service, stored: stored[service] ?? ConnectionValues(), shared: shared)
            }
        }
        return ConnectionSettings(shared: shared, modes: modes, stored: stored)
    }

    func readShared() -> ConnectionValues {
        ConnectionValues(
            address: defaults.string(forKey: Self.sharedAddressKey) ?? "",
            backupAddress: defaults.string(forKey: Self.sharedBackupKey) ?? "",
            serverKey: secrets.read(service: Self.keychainService, account: Self.serverKeyAccount),
            aiToken: secrets.read(service: Self.keychainService, account: Self.aiTokenAccount),
            rootCertificatePEM: defaults.string(forKey: Self.sharedCertificateKey) ?? ""
        )
    }

    /// その機能が今までの置き場所にしまっている値（その機能が使う欄だけ）。
    func readService(_ service: ConnectionService) -> ConnectionValues {
        switch service {
        case .sync:
            let config = HomeSyncConfig.load(defaults)
            return ConnectionValues(
                address: config.cleanAddresses.first ?? "",
                backupAddress: config.cleanAddresses.dropFirst().joined(separator: ", "),
                serverKey: secrets.read(service: HomeSyncKeychain.service, account: HomeSyncKeychain.syncKeyAccount),
                rootCertificatePEM: config.rootCertificatePEM
            ).limited(to: .sync)
        case .ai:
            let ai = AISettingsStore.loadStored(defaults: defaults, secrets: aiSecrets)
            return ConnectionValues(
                address: ai.baseURL,
                backupAddress: ai.alternateURL,
                aiToken: ai.token,
                rootCertificatePEM: ai.rootCertificatePEM
            ).limited(to: .ai)
        case .secretary:
            return ConnectionValues(
                address: defaults.string(forKey: SecretaryConnectionSettings.urlKey) ?? "",
                serverKey: secrets.read(service: SecretaryConnectionSettings.keychainService,
                                        account: SecretaryConnectionSettings.keychainAccount)
            ).limited(to: .secretary)
        case .homeServer:
            return ConnectionValues(
                address: defaults.string(forKey: NotifyServerSettings.baseURLKey) ?? "",
                serverKey: secrets.read(service: NotifyKeychain.service, account: NotifyServerSettings.syncKeyAccount),
                aiToken: secrets.read(service: NotifyKeychain.service, account: NotifyServerSettings.aiTokenAccount)
            ).limited(to: .homeServer)
        }
    }

    // MARK: 書く

    /// 共通の設定と使い方を保存し、「共通の設定を使う」機能の今までの置き場所へ値を配る。
    /// 個別の機能には触らない。値が変わった機能を返す（つなぎ直すため）。
    @discardableResult
    func save(_ settings: ConnectionSettings) -> Set<ConnectionService> {
        let shared = settings.shared.normalized
        writeShared(shared)
        defaults.set(1, forKey: Self.versionKey)
        var changed: Set<ConnectionService> = []
        for service in ConnectionService.allCases {
            let mode = settings.mode(for: service)
            defaults.set(mode.rawValue, forKey: Self.modeKey(service))
            guard mode == .shared else { continue }
            let wanted = shared.limited(to: service)
            if readService(service) != wanted {
                writeService(service, wanted)
                changed.insert(service)
            }
        }
        return changed
    }

    private func writeShared(_ shared: ConnectionValues) {
        defaults.set(shared.address, forKey: Self.sharedAddressKey)
        defaults.set(shared.backupAddress, forKey: Self.sharedBackupKey)
        defaults.set(shared.rootCertificatePEM, forKey: Self.sharedCertificateKey)
        secrets.write(shared.serverKey, service: Self.keychainService, account: Self.serverKeyAccount)
        secrets.write(shared.aiToken, service: Self.keychainService, account: Self.aiTokenAccount)
    }

    /// 1つの機能の今までの置き場所へ書く（その機能が使う欄だけ。ほかの設定はそのまま残す）。
    func writeService(_ service: ConnectionService, _ values: ConnectionValues) {
        let v = values.limited(to: service)
        switch service {
        case .sync:
            var config = HomeSyncConfig.load(defaults)  // 同期を使うか・前もって保存は残す
            config.addresses = [v.address] + v.backupList
            config.rootCertificatePEM = v.rootCertificatePEM
            config.save(defaults)
            secrets.write(v.serverKey, service: HomeSyncKeychain.service, account: HomeSyncKeychain.syncKeyAccount)
        case .ai:
            var ai = AISettingsStore.loadStored(defaults: defaults, secrets: aiSecrets)
            ai.baseURL = v.address
            ai.alternateURL = v.backupAddress
            ai.token = v.aiToken
            ai.rootCertificatePEM = v.rootCertificatePEM
            AISettingsStore.save(ai, defaults: defaults, secrets: aiSecrets)
        case .secretary:
            // SecretaryConnectionSettings.serverURL と同じ書き方（空なら消す）。
            if v.address.isEmpty {
                defaults.removeObject(forKey: SecretaryConnectionSettings.urlKey)
            } else {
                defaults.set(v.address, forKey: SecretaryConnectionSettings.urlKey)
            }
            secrets.write(v.serverKey, service: SecretaryConnectionSettings.keychainService,
                          account: SecretaryConnectionSettings.keychainAccount)
        case .homeServer:
            // NotifyServerSettings.save と同じキー・同じ account。
            defaults.set(v.address, forKey: NotifyServerSettings.baseURLKey)
            secrets.write(v.aiToken, service: NotifyKeychain.service, account: NotifyServerSettings.aiTokenAccount)
            secrets.write(v.serverKey, service: NotifyKeychain.service, account: NotifyServerSettings.syncKeyAccount)
        }
    }
}
