import Foundation

/// ファイルの読み書き・ノートの作成・書き出しに失敗した時に、画面に出す短い説明。
///
/// 前のアプリの失敗（エラーの生の文字列「The file couldn’t be saved…」などをそのまま出していた）から、
/// 何が起きたかと、次に何をすればよいかを日本語で1文にする。分からない失敗は「もう一度」とだけ言う。
/// 接続・AI のエラーの文は、ここでは扱わない（Settings/Connections と AI/AIClient が持つ）。
enum FileErrorText {
    /// 失敗の説明（「ノートを作れませんでした。」などの見出しの後ろに続ける文）。
    static func describe(_ error: Error) -> String {
        switch kind(of: error) {
        case .noSpace:
            "この端末の空き容量が足りません。いらない写真やファイルを消してから、もう一度試してください。"
        case .noPermission:
            "ファイルを開く許可がありません。ファイルアプリから、もう一度選んでください。"
        case .notFound:
            "ファイルが見つかりません。iCloud Drive のファイルは、先にファイルアプリでダウンロードしてください。"
        case .unreadable:
            "ファイルの中身が読めません（壊れているか、対応していない形です）。"
        case .tooLarge:
            "ファイルが大きすぎて読めません。"
        case .readOnly:
            "この場所には書き込めません。別の場所を選んでください。"
        case .cancelled:
            "取りやめました。"
        case .other:
            "もう一度試してください。続くときは、アプリを開き直してください。"
        }
    }

    /// 見出しと説明を1つの文にする（「ノートを作れませんでした。この端末の空き容量が…」）。
    static func message(_ headline: String, _ error: Error) -> String {
        "\(headline)。\(describe(error))"
    }

    /// 失敗の種類（テストで確かめる）。
    enum Kind: Equatable, Sendable {
        case noSpace, noPermission, notFound, unreadable, tooLarge, readOnly, cancelled, other
    }

    static func kind(of error: Error) -> Kind {
        if error is DecodingError { return .unreadable }
        if let cocoa = error as? CocoaError {
            switch cocoa.code {
            case .fileWriteOutOfSpace:
                return .noSpace
            case .fileReadNoPermission, .fileWriteNoPermission:
                return .noPermission
            case .fileReadNoSuchFile, .fileNoSuchFile:
                return .notFound
            case .fileReadCorruptFile, .coderReadCorrupt, .propertyListReadCorrupt,
                 .fileReadInapplicableStringEncoding, .fileReadUnknownStringEncoding:
                return .unreadable
            case .fileReadTooLarge:
                return .tooLarge
            case .fileWriteVolumeReadOnly:
                return .readOnly
            case .userCancelled:
                return .cancelled
            default:
                break
            }
        }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain {
            switch ns.code {
            case Int(ENOSPC): return .noSpace
            case Int(EACCES), Int(EPERM): return .noPermission
            case Int(ENOENT): return .notFound
            case Int(EROFS): return .readOnly
            default: break
            }
        }
        return .other
    }
}
