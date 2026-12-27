import Foundation
import LocalAuthentication

/// どのノートにロックをかけたか（この端末だけ。UserDefaults の `noteLocks`。今のアプリの settings の `noteLocks` と同じ名前）。
///
/// 今のアプリはノートごとのパスコード（塩とハッシュ）を持っていたが、こちらは Face ID / Touch ID / 端末のパスコードで開けるので、
/// パスコードは持たない。値は `{ノートの id: {"method": "deviceOwner", "at": ミリ秒}}`。
/// 今のアプリの形（`{"salt", "hash"}`）が入っていても「ロックあり」として読み、端末の認証で開ける。
final class NoteLockStore: @unchecked Sendable {
    static let defaultsKey = "noteLocks"
    static let method = "deviceOwner"
    /// ロックをかけた・外した。家のサーバーに「どのノートがロックか」を知らせ直すため（SecretaryActionCenter.writePresence）。
    static let didChange = Notification.Name("NoteLockStoreDidChange")

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func entries() -> [String: Any] {
        defaults.dictionary(forKey: Self.defaultsKey) ?? [:]
    }

    func lockedIDs() -> Set<String> {
        Set(entries().keys)
    }

    func isLocked(_ noteID: String) -> Bool {
        entries()[noteID] != nil
    }

    func setLocked(_ noteID: String, _ locked: Bool, at date: Date = Date()) {
        var all = entries()
        guard locked || all[noteID] != nil else { return }
        if locked {
            all[noteID] = [
                "method": Self.method,
                "at": Int64((date.timeIntervalSince1970 * 1000).rounded()),
            ] as [String: Any]
        } else {
            all.removeValue(forKey: noteID)
        }
        defaults.set(all, forKey: Self.defaultsKey)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}

/// 端末で使える認証。
enum NoteLockBiometry: Equatable, Sendable {
    case faceID
    case touchID
    case opticID
    /// 生体認証が無い・登録していない（端末のパスコードだけ）。
    case passcode

    /// ボタンなどに出す名前。
    var title: String {
        switch self {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        case .passcode: "パスコード"
        }
    }

    var symbolName: String {
        switch self {
        case .faceID: "faceid"
        case .touchID: "touchid"
        case .opticID: "opticid"
        case .passcode: "lock.fill"
        }
    }
}

enum NoteLockAvailability: Equatable, Sendable {
    case available(NoteLockBiometry)
    /// 端末にパスコードが無いなど。ロックは使えない。
    case unavailable(String)
}

enum NoteLockResult: Equatable, Sendable {
    case success
    case cancelled
    case unavailable(String)
    case failed(String)
}

/// 認証の仕組み（テストでは差し替える）。
@MainActor
protocol NoteLockAuthenticating: AnyObject {
    func availability() -> NoteLockAvailability
    func authenticate(reason: String, completion: @escaping @MainActor @Sendable (NoteLockResult) -> Void)
}

/// Face ID / Touch ID、だめなら端末のパスコード（`.deviceOwnerAuthentication`）。
@MainActor
final class DeviceOwnerAuthenticator: NoteLockAuthenticating {
    /// 認証の間だけ持っておく（途中で解放されないように）。
    private var context: LAContext?

    func availability() -> NoteLockAvailability {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return .unavailable("この端末にパスコードが設定されていないため、ロックを使えません。設定アプリでパスコードを設定してください。")
        }
        switch context.biometryType {
        case .faceID: return .available(.faceID)
        case .touchID: return .available(.touchID)
        case .opticID: return .available(.opticID)
        default: return .available(.passcode)
        }
    }

    func authenticate(reason: String, completion: @escaping @MainActor @Sendable (NoteLockResult) -> Void) {
        let context = LAContext()
        context.localizedCancelTitle = "キャンセル"
        self.context = context
        // 返事は裏のスレッドで来るので、@Sendable の閉包にして（メインに縛らない）、結果だけメインへ渡す。
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { @Sendable (success, error) in
            let result = DeviceOwnerAuthenticator.result(success: success, code: (error as? LAError)?.code)
            Task { @MainActor [weak self] in
                self?.context = nil
                completion(result)
            }
        }
    }

    nonisolated static func result(success: Bool, code: LAError.Code?) -> NoteLockResult {
        if success { return .success }
        switch code {
        case .userCancel?, .appCancel?, .systemCancel?, .userFallback?:
            return .cancelled
        case .passcodeNotSet?:
            return .unavailable("この端末にパスコードが設定されていません。")
        case .biometryLockout?:
            return .failed("生体認証がロックされています。端末のパスコードで解除してからもう一度お試しください。")
        default:
            return .failed("認証できませんでした。")
        }
    }
}

/// ノートのロック（この端末だけ）。今のアプリの `NoteLock` と同じ決まり:
/// - ロックしたノートは、アプリを起動するたびに最初に開く時だけ認証を求める（解除したノートは、アプリを終えるまで開いたまま）。
/// - ロックをかけた直後は、そのノートは解除済み（次に起動した時から求める）。
/// - ロックを外すと、そのノートは何も求めない。
@MainActor
final class NoteLock {
    static let shared = NoteLock(store: NoteLockStore(), authenticator: DeviceOwnerAuthenticator())

    private let store: NoteLockStore
    private let authenticator: NoteLockAuthenticating
    /// このアプリを起動している間に解除したノート。
    private var unlocked: Set<String> = []

    init(store: NoteLockStore, authenticator: NoteLockAuthenticating) {
        self.store = store
        self.authenticator = authenticator
    }

    func isLocked(_ noteID: String) -> Bool {
        store.isLocked(noteID)
    }

    /// ロックされていて、まだ解除していないノートか。
    func needsUnlock(_ noteID: String) -> Bool {
        isLocked(noteID) && !unlocked.contains(noteID)
    }

    func availability() -> NoteLockAvailability {
        authenticator.availability()
    }

    /// ロックをかける。持ち主か確かめてから（端末の認証が使えなければかけない）。
    func lock(_ noteID: String, completion: @escaping @MainActor @Sendable (NoteLockResult) -> Void) {
        if case .unavailable(let message) = authenticator.availability() {
            completion(.unavailable(message))
            return
        }
        authenticator.authenticate(reason: "ノートにロックをかけます") { [weak self] result in
            guard let self else { return }
            if result == .success {
                self.store.setLocked(noteID, true)
                self.unlocked.insert(noteID)
            }
            completion(result)
        }
    }

    /// ロックを外す。持ち主か確かめてから。
    func removeLock(_ noteID: String, completion: @escaping @MainActor @Sendable (NoteLockResult) -> Void) {
        guard isLocked(noteID) else {
            completion(.success)
            return
        }
        authenticator.authenticate(reason: "ノートのロックを外します") { [weak self] result in
            guard let self else { return }
            if result == .success {
                self.store.setLocked(noteID, false)
                self.unlocked.remove(noteID)
            }
            completion(result)
        }
    }

    /// ノートを開く前に解除する。解除が要らなければすぐ `.success`。
    func unlock(_ noteID: String, completion: @escaping @MainActor @Sendable (NoteLockResult) -> Void) {
        guard needsUnlock(noteID) else {
            completion(.success)
            return
        }
        authenticator.authenticate(reason: "ロックされたノートを開きます") { [weak self] result in
            guard let self else { return }
            if result == .success {
                self.unlocked.insert(noteID)
            }
            completion(result)
        }
    }

    /// もう一度ロックする（次に開く時にまた求める）。
    func relock(_ noteID: String) {
        unlocked.remove(noteID)
    }

    /// 解除したノートを全部ロックし直す（今のアプリはアプリの起動ごとだけ。裏へ回った時に呼ぶかは任意）。
    func relockAll() {
        unlocked.removeAll()
    }

    /// ノートを消した時: ロックの記録も消す。
    func forget(_ noteID: String) {
        store.setLocked(noteID, false)
        unlocked.remove(noteID)
    }
}
