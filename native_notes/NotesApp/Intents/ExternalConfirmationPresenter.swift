import UIKit

/// アプリの中で確かめる（リンクから来た命令など）。いちばん上の画面に確認を出す。
@MainActor
enum ExternalConfirmationPresenter {
    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        // iPad の複数ウインドウでは、操作中のウインドウに出す。
        let active = scenes.filter { $0.activationState == .foregroundActive }
        let windows = (active.isEmpty ? scenes : active).flatMap(\.windows)
        var top = (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    /// 確認の文（出どころ・何が変わるか・理由）。
    nonisolated static func message(for request: ExternalConfirmationRequest) -> String {
        var lines: [String] = []
        if !request.detail.isEmpty { lines.append(request.detail) }
        lines.append("出どころ: \(request.source.label)")
        if let target = request.callbackTarget { lines.append("結果を返す先: \(target)") }
        if !request.reason.isEmpty { lines.append(request.reason) }
        return lines.joined(separator: "\n")
    }

    /// 「実行」なら true。画面が無ければ false（動かさない）。
    static func ask(_ request: ExternalConfirmationRequest) async -> Bool {
        guard let top = topViewController() else { return false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let alert = UIAlertController(title: "外からの操作: \(request.title)", message: message(for: request),
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "やめる", style: .cancel) { _ in
                continuation.resume(returning: false)
            })
            alert.addAction(UIAlertAction(title: "実行", style: request.destructive ? .destructive : .default) { _ in
                continuation.resume(returning: true)
            })
            top.present(alert, animated: true)
        }
    }

    /// 結果やエラーを知らせる。
    static func show(title: String, message: String) {
        guard let top = topViewController() else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        top.present(alert, animated: true)
    }
}
