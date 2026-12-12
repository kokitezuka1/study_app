import Foundation

// 外からの操作（ショートカット・Siri・Apple Intelligence・printnote:// のリンク）の決まり。
//
// - 読むだけの命令は、そのまま動く（リンクで結果をほかのアプリへ返すときだけ確かめる）。
// - 書く命令は、設定「外からの書き込み」に従う（しない / 毎回確認 / 許可する）。
// - 「許可する」でも、消す系（destructive）の命令は確かめる。
// - リンク（URL）からの書き込みは、設定にかかわらず必ず確かめる（リンクはどこからでも開けるので）。

/// 命令がどこから来たか。
enum ExternalSource: String, Codable, Sendable, CaseIterable {
    /// ショートカット・Siri・Apple Intelligence（App Intents）。
    case shortcuts
    /// `printnote://` のリンク。
    case url
    /// 「外からの変更」の画面で元に戻したもの。
    case undo

    var label: String {
        switch self {
        case .shortcuts: "ショートカット・Siri"
        case .url: "リンク"
        case .undo: "元に戻す"
        }
    }

    var symbol: String {
        switch self {
        case .shortcuts: "square.stack.3d.up"
        case .url: "link"
        case .undo: "arrow.uturn.backward"
        }
    }
}

/// 設定「外からの書き込み」。
enum ExternalWritePolicy: String, Codable, Sendable, CaseIterable {
    /// 書く命令は動かさない（読むだけ）。
    case off
    /// 書く命令は毎回確かめる（既定）。
    case ask
    /// 確かめずに書く（消す系とリンクからのものは確かめる）。
    case allow

    var label: String {
        switch self {
        case .off: "しない"
        case .ask: "毎回確認"
        case .allow: "許可する"
        }
    }

    var explanation: String {
        switch self {
        case .off: "外からは読むだけ。ノートは変えません。"
        case .ask: "ノートを変える前に、毎回確かめます。"
        case .allow: "確かめずに変えます。消す系の命令とリンクからの書き込みは確かめます。"
        }
    }
}

/// 命令を動かしてよいか。
enum ExternalPermission: Equatable, Sendable {
    case run
    /// 確かめてから。`reason` は確認の画面に添える理由。
    case confirm(reason: String)
    case deny(String)

    var needsConfirmation: Bool {
        if case .confirm = self { return true }
        return false
    }
}

enum ExternalAccessPolicy {
    static let deniedMessage = "「外からの書き込み」が「しない」になっているので、ノートを変える命令は動かしません（設定 > 外からの操作）"

    /// 命令の性質・設定・出どころから、動かしてよいかを決める（純粋な関数）。
    /// - Parameter hasCallback: リンクの x-success / x-error で、結果をほかのアプリへ返すか。
    nonisolated static func decide(readOnly: Bool, destructive: Bool, policy: ExternalWritePolicy,
                                   source: ExternalSource, hasCallback: Bool = false) -> ExternalPermission {
        if readOnly {
            if source == .url && hasCallback {
                return .confirm(reason: "読んだ中身を、リンクを開いたアプリへ返します")
            }
            return .run
        }
        if source == .undo { return .run }
        switch policy {
        case .off:
            return .deny(deniedMessage)
        case .ask:
            return .confirm(reason: source == .url ? "リンクからノートを変えようとしています" : "ノートを変えます")
        case .allow:
            if source == .url { return .confirm(reason: "リンクからの書き込みは、設定にかかわらず毎回確かめます") }
            if destructive { return .confirm(reason: "消す系の命令なので確かめます") }
            return .run
        }
    }
}

/// 設定の保存（UserDefaults）。
@MainActor
final class ExternalAccessSettings {
    static let shared = ExternalAccessSettings()
    nonisolated static let didChange = Notification.Name("ExternalAccessSettingsDidChange")
    nonisolated static let policyKey = "externalAccess.writePolicy"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var writePolicy: ExternalWritePolicy {
        get {
            guard let raw = defaults.string(forKey: Self.policyKey), let p = ExternalWritePolicy(rawValue: raw) else { return .ask }
            return p
        }
        set {
            defaults.set(newValue.rawValue, forKey: Self.policyKey)
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }
}
