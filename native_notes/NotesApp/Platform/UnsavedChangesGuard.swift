import UIKit

/// 書きかけがあるかどうかの決まり（画面を持たないのでテストできる）。
/// 前後の空白・改行だけの違い、nil と空の文字は「変わっていない」とみなす。
enum UnsavedChanges {
    static func differs(_ initial: [String?], _ current: [String?]) -> Bool {
        guard initial.count == current.count else { return true }
        return zip(initial, current).contains { normalized($0) != normalized($1) }
    }

    private static func normalized(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 書きかけのあるシートを、下へなぞって（または iPad で外をタップして）閉じようとした時に確かめる。
/// メモ・リマインダー・カレンダーと同じく、シートは戻り、「変更を破棄」「編集を続ける」を出す。
/// 書きかけが無ければ、いつも通りそのまま閉じる。
///
/// 使い方: 画面が持っておき（delegate は弱い参照なので）、viewDidAppear で `attach()` を呼ぶ。
/// `state` は画面の入力欄の今の値。最初に attach した時の値と比べる。
@MainActor
final class UnsavedChangesGuard: NSObject, UIAdaptivePresentationControllerDelegate {
    private weak var owner: UIViewController?
    private let state: @MainActor () -> [String?]
    private var initial: [String?]?

    init(owner: UIViewController, state: @escaping @MainActor () -> [String?]) {
        self.owner = owner
        self.state = state
        super.init()
    }

    /// 出した後に呼ぶ（何度呼んでもよい。最初の値は1回目だけ覚える）。
    func attach() {
        guard let owner else { return }
        if initial == nil { initial = state() }
        (owner.navigationController ?? owner).presentationController?.delegate = self
    }

    /// 最初に覚えた値から変わっているか。
    var hasChanges: Bool {
        guard let initial else { return false }
        return UnsavedChanges.differs(initial, state())
    }

    // MARK: UIAdaptivePresentationControllerDelegate

    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        !hasChanges
    }

    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
        // 確かめのシートがもう出ている時は、2つ目を出さない。
        guard let owner, (owner.navigationController ?? owner).presentedViewController == nil else { return }
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "変更を破棄", style: .destructive) { [weak self] _ in
            guard let self else { return }
            let host = self.owner?.navigationController ?? self.owner
            // 出した側から閉じる（確かめのシートを閉じるだけにならないように）。
            host?.presentingViewController?.dismiss(animated: true)
        })
        sheet.addAction(UIAlertAction(title: "編集を続ける", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            // iPad: 左上の「キャンセル」から出す（無ければ画面の上の真ん中）。
            if let cancel = owner.navigationItem.leftBarButtonItem {
                popover.sourceItem = cancel
            } else {
                popover.sourceView = owner.view
                popover.sourceRect = CGRect(x: owner.view.bounds.midX, y: owner.view.safeAreaInsets.top, width: 1, height: 1)
            }
        }
        owner.present(sheet, animated: true)
    }
}
