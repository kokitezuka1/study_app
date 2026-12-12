import UIKit

// 「囲んで質問」の入口（編集画面から呼ぶ）。
//
// - `CircleAsk.begin(in:host:)`: 編集画面の上に囲む面を出す。囲み終えたら、その所を指す吹き出しで答えの画面を出す。
// - `CircleAsk.ask(pageID:rect:host:sourceRect:)`: 囲む面を通さず、選んだ枠（画像・テキストボックスなど）について聞く。
// つなぎ方は README の「囲んで質問」を参照。

@MainActor
enum CircleAsk {
    /// メニュー・ボタンの名前。
    static let title = "囲んで質問"

    /// メニュー・ボタンの記号（使える記号を順に試す）。
    static var menuImage: UIImage? {
        UIImage(systemName: "lasso.badge.sparkles")
            ?? UIImage(systemName: "circle.dashed")
            ?? UIImage(systemName: "sparkles")
    }

    /// 囲む面を出す。containerView はページを並べた画面（編集画面の view）。出した面を返す（閉じるのは面が自分でする）。
    @discardableResult
    static func begin(in containerView: UIView, host: CircleAskHost) -> CircleAskOverlayView {
        for old in containerView.subviews.compactMap({ $0 as? CircleAskOverlayView }) {
            old.dismiss(animated: false)
        }
        let overlay = CircleAskOverlayView(frame: containerView.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        containerView.addSubview(overlay)
        overlay.onCancel = { [weak overlay] in
            overlay?.dismiss(animated: true)
        }
        overlay.onLoop = { [weak overlay, weak host] points in
            guard let overlay, let host else { return }
            loopFinished(points, overlay: overlay, host: host)
        }
        overlay.present()
        return overlay
    }

    /// 選んだ枠について聞く（囲む面は出さない）。rect はページの画像座標、sourceRect は host.circleAskPresenter.view の座標。
    static func ask(pageID: String, rect: CGRect, host: CircleAskHost, sourceRect: CGRect) {
        guard let size = host.circleAskPageSize(pageID: pageID),
              let region = CircleAskGeometry.region(pageID: pageID, rect: rect, pageSize: size) else { return }
        let presenter = host.circleAskPresenter
        let controller = CircleAskViewController(host: host, region: region)
        present(controller, from: presenter, sourceView: presenter.view, sourceRect: sourceRect)
    }

    private static func loopFinished(_ points: [CGPoint], overlay: CircleAskOverlayView, host: CircleAskHost) {
        let hits = points.compactMap { host.circleAskLocate($0, in: overlay) }
        guard let region = CircleAskGeometry.region(from: hits) else {
            overlay.reject(message: "ページの上を囲んでください")
            return
        }
        overlay.lock()
        let controller = CircleAskViewController(host: host, region: region)
        controller.onFinish = { [weak overlay] in
            overlay?.dismiss(animated: true)
        }
        present(controller, from: host.circleAskPresenter, sourceView: overlay, sourceRect: overlay.loopBounds)
    }

    /// iPad は囲んだ所を指す吹き出し、狭い画面は下からのシート（吹き出しが自動でシートに変わる）。
    private static func present(_ controller: CircleAskViewController, from presenter: UIViewController, sourceView: UIView, sourceRect: CGRect) {
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .popover
        if let popover = navigation.popoverPresentationController {
            popover.sourceView = sourceView
            popover.sourceRect = sourceRect
            popover.permittedArrowDirections = [.left, .right, .up, .down]
            let sheet = popover.adaptiveSheetPresentationController
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        var top = presenter
        while let next = top.presentedViewController, !next.isBeingDismissed {
            top = next
        }
        top.present(navigation, animated: true)
    }
}
