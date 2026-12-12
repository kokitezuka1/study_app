import UIKit

/// ドットのテーマ（黒）の色と大きさ。黒に近い背景、つや消しの角丸タイル、点の数字、強調は赤橙の1色だけ。
/// 色は固定（ライト・ダークで変えない。テーマを使う時はウインドウごとダークにする）。
enum DotTheme {
    /// いまドットのテーマか（設定のテーマで選ぶ）。
    @MainActor static var isOn: Bool { ThemeService.shared.preferences.style == .dot }

    /// 強調の色（赤橙 #FF5A36）。この1色だけを使う。
    static var accent: UIColor { UIColor(red: 1, green: 0x5A / 255, blue: 0x36 / 255, alpha: 1) }
    /// 画面の背景（#0A0A0B）。
    static var background: UIColor { UIColor(red: 0x0A / 255, green: 0x0A / 255, blue: 0x0B / 255, alpha: 1) }
    /// タイルの面（#1C1C1D）。
    static var tile: UIColor { UIColor(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1D / 255, alpha: 1) }
    /// 少し持ち上げた面（吹き出し・選んだ行。#262628）。
    static var tileRaised: UIColor { UIColor(red: 0x26 / 255, green: 0x26 / 255, blue: 0x28 / 255, alpha: 1) }
    /// 点の白（ふつうの点・数字）。
    static var dotNeutral: UIColor { UIColor(white: 0.92, alpha: 1) }
    /// 消えている点（輪・棒の地）。
    static var dotDim: UIColor { UIColor(white: 1, alpha: 0.16) }
    /// 文字（白）。
    static var text: UIColor { UIColor(white: 0.94, alpha: 1) }
    /// 小さな見出し・説明の灰色。
    static var textSecondary: UIColor { UIColor(white: 1, alpha: 0.5) }
    /// タイルの縁の細い線。
    static var hairline: UIColor { UIColor(white: 1, alpha: 0.07) }

    /// タイルの角の丸み（連続した角丸）。
    static let tileCornerRadius: CGFloat = 22
    /// 点の直径 ÷ 点の間隔。
    static let dotRatio: CGFloat = 0.74
}

/// 番号つきの小さな見出し（「01 ・ノート」）。番号は点、名前はシステムの文字（日本語はそのまま）。
enum DotHeading {
    /// 2桁の番号（1 → "01"）。100 以上はそのまま。
    static func number(_ index: Int) -> String {
        (0..<100).contains(index) ? String(format: "%02d", index) : String(index)
    }

    /// リストの見出し用（点は描けないので、番号は等幅の数字）。
    static func attributed(number: Int, title: String, color: UIColor = DotTheme.textSecondary) -> NSAttributedString {
        let result = NSMutableAttributedString(string: Self.number(number) + "  ・", attributes: [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: color,
            .kern: 1.0,
        ])
        result.append(NSAttributedString(string: title.uppercased(), attributes: [
            .font: UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13, weight: .semibold)),
            .foregroundColor: color,
            .kern: 1.2,
        ]))
        return result
    }
}
