import CoreGraphics
import UIKit

// 「囲んで選ぶ」の設定（今のアプリの lasso_settings.dart と同じ: 形は自由線か四角、選ぶものは手書き・画像・テキスト。
// このアプリでは暗記マーカーも選べるので、それも足す）と、選んだものの色の変更（今のアプリの recolorSelection）。

/// 囲んで選ぶもの。
enum LassoPickKind: String, CaseIterable, Sendable {
    case strokes, images, texts, stickers

    var label: String {
        switch self {
        case .strokes: "手書き"
        case .images: "画像"
        case .texts: "テキスト"
        case .stickers: "暗記マーカー"
        }
    }

    var symbolName: String {
        switch self {
        case .strokes: "scribble"
        case .images: "photo"
        case .texts: "textformat"
        case .stickers: "rectangle.fill"
        }
    }
}

/// 囲んで選ぶの設定（この端末だけ。キーは今のアプリの writing の名前に合わせる）。
struct LassoSettings: Equatable, Sendable {
    /// 四角で囲む（false なら自由線）。
    var rectangle = false
    var picks: Set<LassoPickKind> = Set(LassoPickKind.allCases)

    static let rectangleKey = "notes.lasso.rect"
    static func pickKey(_ kind: LassoPickKind) -> String { "notes.lasso.pick.\(kind.rawValue)" }

    init(rectangle: Bool = false, picks: Set<LassoPickKind> = Set(LassoPickKind.allCases)) {
        self.rectangle = rectangle
        self.picks = picks
    }

    func includes(_ kind: LassoPickKind) -> Bool { picks.contains(kind) }

    /// 選ぶものを切り替える。全部外すと何も選べなくなるので、最後の1つは外さない（今のアプリと同じ）。
    mutating func toggle(_ kind: LassoPickKind) {
        if picks.contains(kind) {
            guard picks.count > 1 else { return }
            picks.remove(kind)
        } else {
            picks.insert(kind)
        }
    }

    static func load(_ defaults: UserDefaults = .standard) -> LassoSettings {
        var settings = LassoSettings(rectangle: defaults.bool(forKey: rectangleKey))
        settings.picks = Set(LassoPickKind.allCases.filter { defaults.object(forKey: pickKey($0)) as? Bool ?? true })
        if settings.picks.isEmpty { settings.picks = Set(LassoPickKind.allCases) }
        return settings
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(rectangle, forKey: Self.rectangleKey)
        for kind in LassoPickKind.allCases {
            defaults.set(picks.contains(kind), forKey: Self.pickKey(kind))
        }
    }

    /// ドラッグの2点を対角にする四角（囲みの多角形）。
    static func rectanglePolygon(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        let minX = min(a.x, b.x), maxX = max(a.x, b.x), minY = min(a.y, b.y), maxY = max(a.y, b.y)
        return [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY), CGPoint(x: maxX, y: maxY), CGPoint(x: minX, y: maxY)]
    }

    /// なぞった点から、囲みの多角形（四角のときは最初と最後の点を対角にした四角）。
    func polygon(from points: [CGPoint]) -> [CGPoint] {
        guard rectangle, let first = points.first, let last = points.last else { return points }
        return Self.rectanglePolygon(from: first, to: last)
    }
}

/// 選んだものの色を変える決まり（テストで確かめる）。
enum SelectionRecolor {
    /// 新しい色に、元の色の透明度を残す（濃さを下げたペン・半透明の線の見え方を保つ）。
    static func color(_ newColor: Int, keepingAlphaOf old: Int) -> Int {
        (old & 0xFF00_0000) | (newColor & 0x00FF_FFFF)
    }

    /// 色の変更のメニューに並べる色（ペンの設定の色の並び）。
    static var paletteColors: [Int] { PenPalette.colors }
}

/// 色を作る画面（UIColorPickerViewController）で決めた色を、閉じた時に1回だけ渡す。
@MainActor
final class ColorPickRelay: NSObject, UIColorPickerViewControllerDelegate {
    private let initial: Int
    private let onPick: @MainActor (Int) -> Void

    init(initial: Int, onPick: @escaping @MainActor (Int) -> Void) {
        self.initial = initial
        self.onPick = onPick
        super.init()
    }

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        let argb = InkBridge.argb(from: viewController.selectedColor)
        // 色を変えずに閉じたときは何もしない。
        guard argb != initial else { return }
        onPick(argb)
    }
}
