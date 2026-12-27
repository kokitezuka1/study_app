import CoreShims

// アプリのソースが参照する、画面側・ほかの機能側の型の、最小の形（家のサーバーでは使わない所）。

/// 家のサーバーとのつながりの失敗の文。
struct HomeServerProblem {
    enum Passphrase { case serverKey }
    var currentMessage: String
    static func missing(_ names: [String]) -> HomeServerProblem { .init(currentMessage: names.joined(separator: "・") + "がありません") }
    static var unreachable: HomeServerProblem { .init(currentMessage: "同期サーバーにつながりません") }
    static func wrongPassphrase(_ passphrase: Passphrase) -> HomeServerProblem { .init(currentMessage: "同期サーバーの合言葉が違います") }
    static var certificate: HomeServerProblem { .init(currentMessage: "同期サーバーの証明書を確かめられません") }
    static var timeout: HomeServerProblem { .init(currentMessage: "同期サーバーが時間内に答えませんでした") }
}

protocol AssignmentServer: Sendable {}
protocol ProblemBoxServer: Sendable {}
extension OfflineAgendaRemote {
    var problemBoxServer: (any ProblemBoxServer)? { nil }
}

enum PDFPageImportError: Error {
    case cannotOpen, locked, empty, renderFailed, cannotRender(Int), pageOutOfRange(Int)
}

/// 文字の箱の高さ合わせ（画面の字の組み方が要る）。サーバーでは付箋をしまう・広げる操作をしないので、そのまま返す。
enum TextNoteDrawing {
    static func fitted(_ note: TextNote) -> TextNote { note }
}
