import UIKit

// ホーム（最初のページ）の面を、iPadOS 26 の Liquid Glass（システムのガラスの面）にする（12/20 の頼み）。
// iPadOS 26 より前・Mac では今までの塗りの面のまま。
@MainActor
enum LiquidGlass {
    /// この端末でガラスの面を使えるか。
    static var isAvailable: Bool {
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    /// ガラスの面（角丸）。使えない時は nil。
    static func makeView(cornerRadius: CGFloat, interactive: Bool = false) -> UIVisualEffectView? {
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect()
            effect.isInteractive = interactive
            let view = UIVisualEffectView(effect: effect)
            view.isUserInteractionEnabled = false
            view.layer.cornerRadius = cornerRadius
            view.layer.cornerCurve = .continuous
            view.clipsToBounds = true
            return view
        }
        #endif
        return nil
    }
}
