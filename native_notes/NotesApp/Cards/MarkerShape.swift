import CoreGraphics
import UIKit

// 暗記マーカーの形（なぞった帯か、ドラッグで引いた四角）。今のアプリの「付箋」の道具（EditorTool.sticker）は
// 四角をドラッグで引いて作り、色は付箋の数で5色を順に回す（addSticker と同じ）。
// どちらで作るかは端末ごとの設定（UserDefaults）。キャンバス（PageCanvasView）はなぞり始めに読む。

/// 暗記マーカーで作る付箋の形。
enum MarkerShapeMode: String, CaseIterable, Sendable {
    /// なぞった帯（今までどおり）。
    case band
    /// ドラッグで引いた四角。
    case rectangle

    static let defaultsKey = "marker.shape"

    var title: String {
        switch self {
        case .band: "なぞって帯にする"
        case .rectangle: "四角で囲む"
        }
    }

    var symbolName: String {
        switch self {
        case .band: "highlighter"
        case .rectangle: "rectangle.dashed"
        }
    }

    static func load(_ defaults: UserDefaults = .standard) -> MarkerShapeMode {
        defaults.string(forKey: defaultsKey).flatMap(MarkerShapeMode.init(rawValue:)) ?? .band
    }

    static func save(_ mode: MarkerShapeMode, _ defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: defaultsKey)
    }

    /// 暗記マーカーのメニューに入れる「形」の選び（選んだら changed を呼ぶ。道具の切り替えは呼ぶ側で）。
    @MainActor
    static func menu(changed: @escaping @MainActor () -> Void) -> UIMenu {
        let current = load()
        return UIMenu(title: "形", options: .displayInline, children: allCases.map { mode in
            UIAction(title: mode.title, image: UIImage(systemName: mode.symbolName),
                     state: mode == current ? .on : .off) { _ in
                save(mode)
                changed()
            }
        })
    }
}

extension MarkerSticker {
    /// 四角の付箋の、いちばん小さい辺（画面の pt。今のアプリの minSize＝10/scale と同じ）。
    static let minRectangleSide: CGFloat = 10

    /// ドラッグの2点（画像座標）から四角の付箋を作る。ページの外にはみ出した分は切る。
    /// 小さすぎる（画面で10pt未満の辺がある）ときは nil。scale は画像座標1つあたりの画面の pt。
    static func rectangle(from a: CGPoint, to b: CGPoint, pageSize: CGSize, scale: CGFloat, color: Int,
                          id: String = NoteID.make()) -> MarkerSticker? {
        guard scale > 0 else { return nil }
        let raw = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        let rect = raw.intersection(CGRect(origin: .zero, size: pageSize))
        guard !rect.isNull, rect.width * scale >= minRectangleSide, rect.height * scale >= minRectangleSide else { return nil }
        return MarkerSticker(id: id, rect: rect, color: color, mask: nil, maskWidth: nil, extra: newRecordFields)
    }

    /// 文字の枠（画像座標）を覆う、横一本の帯（今のアプリの addMarkerStickerForRect と同じ）。
    /// 帯の太さは枠の高さ、両端は高さの 0.3 だけ内側（丸い端が枠からはみ出さないように）。
    static func band(covering rect: CGRect, color: Int, id: String = NoteID.make()) -> MarkerSticker {
        let h = rect.height
        let cy = rect.midY
        var left = rect.minX + h * 0.3
        var right = rect.maxX - h * 0.3
        if right <= left {
            left = rect.midX - 0.5
            right = rect.midX + 0.5
        }
        return band(points: [CGPoint(x: left, y: cy), CGPoint(x: right, y: cy)], width: Double(h), color: color, id: id)
    }
}
