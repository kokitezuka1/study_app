import UIKit

/// 「ページへ移動」（Goodnotes の ⌥⌘G、今のアプリの go_to_page_dialog.dart）。
/// ページ番号（1始まり）を打って、移動先のページの位置（0始まり）を返す。範囲の外は端のページに丸める。
enum GoToPagePrompt {
    /// 打った文字 → 移動先の位置。数字でなければ nil。全角数字も読む。
    static func targetIndex(from text: String, pageCount: Int) -> Int? {
        guard pageCount > 0 else { return nil }
        let halfWidth = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        let trimmed = halfWidth.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        // 桁が多すぎても落ちないように、Int に入らなければ最後のページ。
        guard let number = Int(trimmed) else { return pageCount - 1 }
        return min(max(number, 1), pageCount) - 1
    }

    /// 番号を打つアラート。「移動」で `handler(移動先の位置)`。
    @MainActor
    static func make(pageCount: Int, currentIndex: Int, handler: @escaping @MainActor (Int) -> Void) -> UIAlertController {
        let alert = UIAlertController(title: "ページへ移動", message: "1〜\(max(pageCount, 1))", preferredStyle: .alert)
        let current = String(min(max(currentIndex, 0), max(pageCount - 1, 0)) + 1)
        let move = UIAlertAction(title: "移動", style: .default) { [weak alert] _ in
            let text = alert?.textFields?.first?.text ?? ""
            if let index = targetIndex(from: text, pageCount: pageCount) { handler(index) }
        }
        alert.addTextField { field in
            field.text = current
            field.placeholder = "ページ番号"
            field.keyboardType = .numberPad
            field.clearButtonMode = .whileEditing
            field.accessibilityIdentifier = "goToPageField"
            field.addAction(UIAction { [weak move] action in
                let text = (action.sender as? UITextField)?.text ?? ""
                move?.isEnabled = targetIndex(from: text, pageCount: pageCount) != nil
            }, for: .editingChanged)
            // 開いた時は今の番号を選んでおき、そのまま打てば置き換わる。
            field.addAction(UIAction { action in
                guard let target = action.sender as? UITextField else { return }
                Task { @MainActor in target.selectAll(nil) }
            }, for: .editingDidBegin)
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(move)
        alert.preferredAction = move
        return alert
    }
}
