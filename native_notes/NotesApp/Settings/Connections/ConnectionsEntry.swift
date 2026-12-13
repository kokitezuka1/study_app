import UIKit

// 「つなぐ先」への入口を1つにする。
// AI・エージェント・囲んで質問・AIで学ぶ・秘書などが「まだ使えない」「つながらない」ときは、
// どこからでも同じ言い方で、同じ「つなぐ先」の画面を開く（AI だけの設定の画面を別に出さない）。
// 機能だけの値を入れる今までの画面（AI の設定など）は、つなぐ先 › 機能 › 個別の設定（詳細）から開ける。

@MainActor
enum ConnectionsEntry {
    /// ボタンの名前（どこでも同じ）。
    static let buttonTitle = "つなぐ先を開く"
    /// メニューの項目の名前（開く画面の題名と同じ）。
    static let menuTitle = "つなぐ先"
    /// つなぐ先の記号（設定の「つなぐ先」の行と同じ。どの入口でも同じ記号にする）。
    static let symbolName = "server.rack"

    /// つなぐ先をシートで出す形（ナビゲーション付き。右上に完了）。
    static func makeSheet() -> UINavigationController {
        let controller = ConnectionsSettingsViewController()
        controller.showsDoneButton = true
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .formSheet
        return navigation
    }

    /// 「まだ使えません」の案内（つなぐ先を開くボタン付き）。open が nil なら、つなぐ先を from から出す。
    static func notReadyAlert(for service: ConnectionService, from presenter: UIViewController?,
                              open: (() -> Void)? = nil) -> UIAlertController {
        let alert = UIAlertController(title: service.notReadyTitle, message: service.notReadyMessage, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "閉じる", style: .cancel))
        alert.addAction(UIAlertAction(title: buttonTitle, style: .default) { [weak presenter] _ in
            if let open {
                open()
            } else {
                presenter?.present(makeSheet(), animated: true)
            }
        })
        return alert
    }
}
