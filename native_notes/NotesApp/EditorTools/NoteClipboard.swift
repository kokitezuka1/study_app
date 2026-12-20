import CoreGraphics
import Foundation
import PencilKit
import UIKit
import UniformTypeIdentifiers

// 選んだもの（手書き・画像・テキスト・暗記マーカー）のコピーと貼り付け（今のアプリの state/note_clipboard.dart と
// DocumentController の copySelection・pasteClipboard と同じ決まり）。
//
// - 選び方: 手書きは1点でも囲みの中に入っているもの、画像・テキスト・付箋は枠の中心が囲みの中に入っているもの。
// - クリップボード: システムのクリップボード（UIPasteboard）に、このアプリの形（JSON）と、選んだ所の PNG の両方を入れる。
//   ページ・ノート・ウインドウをまたいで貼れ、ほかのアプリには PNG が貼れる。
// - 貼る場所: 元の位置から少しずらす（同じ所へ続けて貼るほど、少しずつずれる）。ページより大きければ縮める。
//   ページの外にはみ出さないよう寄せる。中の id はすべて新しくする。

/// コピーした中身（画像座標）。`bounds` はコピーした時の外接矩形。
struct NoteClipboardContent: Codable, Equatable, Sendable {
    var strokes: [Stroke] = []
    var images: [ImageNote] = []
    var texts: [TextNote] = []
    var stickers: [MarkerSticker] = []
    var bounds: CGRect = .zero

    var isEmpty: Bool { strokes.isEmpty && images.isEmpty && texts.isEmpty && stickers.isEmpty }

    /// いくつ選んだか（メニューの見出し用）。
    var count: Int { strokes.count + images.count + texts.count + stickers.count }
}

/// ページの中で選んだもの（ページの配列の位置）。
struct NoteSelection: Equatable, Sendable {
    var strokeIndices: [Int] = []
    var imageIDs: [String] = []
    var textIDs: [String] = []
    var stickerIDs: [String] = []

    var isEmpty: Bool { strokeIndices.isEmpty && imageIDs.isEmpty && textIDs.isEmpty && stickerIDs.isEmpty }
}

enum NoteClipboard {
    /// このアプリの形のクリップボードの種類。
    static let pasteboardType = "com.printnote.notes.selection"

    // MARK: 選ぶ

    /// 囲み（画像座標の多角形）で選ぶ。囲みの点が3つ未満なら何も選ばない。
    /// - picks: 選ぶものの種類（囲んで選ぶの設定。LassoSettings.swift）。
    static func select(in page: StudyPage, polygon: [CGPoint],
                       picks: Set<LassoPickKind> = Set(LassoPickKind.allCases)) -> NoteSelection {
        guard polygon.count >= 3 else { return NoteSelection() }
        var selection = NoteSelection()
        for (index, stroke) in page.strokes.enumerated() where picks.contains(.strokes) {
            // 図形（2点で決まる線）は、描いた輪郭の点で調べる。
            let outline = stroke.shape != nil && stroke.points.count >= 2
                ? StrokeShapeGeometry.densePolyline(stroke, imageWidth: page.imageWidth) : stroke.points
            if outline.contains(where: { pointInPolygon(polygon, $0) }) {
                selection.strokeIndices.append(index)
            }
        }
        if picks.contains(.images) {
            selection.imageIDs = page.imageNotes.filter { pointInPolygon(polygon, center($0.rect)) }.map(\.id)
        }
        if picks.contains(.texts) {
            selection.textIDs = page.textNotes.filter { pointInPolygon(polygon, center($0.rect)) }.map(\.id)
        }
        if picks.contains(.stickers) {
            selection.stickerIDs = page.stickers.filter { pointInPolygon(polygon, center($0.rect)) }.map(\.id)
        }
        return selection
    }

    /// 選んだものの中身（コピー）。外接矩形も計る。
    static func content(of selection: NoteSelection, in page: StudyPage) -> NoteClipboardContent {
        var content = NoteClipboardContent()
        content.strokes = selection.strokeIndices.filter { page.strokes.indices.contains($0) }.map { page.strokes[$0] }
        content.images = page.imageNotes.filter { selection.imageIDs.contains($0.id) }
        content.texts = page.textNotes.filter { selection.textIDs.contains($0.id) }
        content.stickers = page.stickers.filter { selection.stickerIDs.contains($0.id) }
        content.bounds = bounds(of: content)
        return content
    }

    /// 中身の外接矩形（線は太さの半分だけ広げる）。何も無ければ .zero。
    static func bounds(of content: NoteClipboardContent) -> CGRect {
        var rects: [CGRect] = []
        for stroke in content.strokes {
            let outline = stroke.shape != nil && stroke.points.count >= 2
                ? StrokeShapeGeometry.polyline(stroke).points : stroke.points
            guard !outline.isEmpty else { continue }
            let half = CGFloat(stroke.width) / 2
            rects.append(MarkerSticker.pointsBounds(outline).insetBy(dx: -half, dy: -half))
        }
        rects += content.images.map(\.rect)
        rects += content.texts.map(\.rect)
        rects += content.stickers.map(\.rect)
        guard var result = rects.first else { return .zero }
        for rect in rects.dropFirst() { result = result.union(rect) }
        return result
    }

    // MARK: 貼る

    /// 貼る位置を決め、中身を写す（id は新しく、位置と大きさは貼る所に合わせる）。
    /// - center: 貼る中心（画像座標）。nil なら元の位置から少しずらす。
    /// - step: 同じ所へ続けて貼った回数（0 から）。ずらす量に使う。
    static func placed(_ content: NoteClipboardContent, pageSize: CGSize, center: CGPoint?, step: Int,
                       makeID: () -> String = NoteID.make) -> NoteClipboardContent {
        let source = content.bounds
        let board = CGRect(origin: .zero, size: pageSize)
        // ページより大きいものは、ページの9割に収まるよう縮める（今のアプリと同じ）。
        let fit = min(1,
                      source.width > 0 ? board.width * 0.9 / source.width : 1,
                      source.height > 0 ? board.height * 0.9 / source.height : 1)
        let unit = pageSize.width * 0.025
        let shift = unit * CGFloat(center == nil ? step + 1 : step)
        let base = center ?? CGPoint(x: source.midX, y: source.midY)
        let target = CGPoint(x: base.x + shift, y: base.y + shift)
        var placedRect = CGRect(x: target.x - source.width * fit / 2, y: target.y - source.height * fit / 2,
                                width: source.width * fit, height: source.height * fit)
        // ページの外にはみ出す分だけ寄せる。
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if placedRect.minX < board.minX { dx = board.minX - placedRect.minX } else if placedRect.maxX > board.maxX { dx = board.maxX - placedRect.maxX }
        if placedRect.minY < board.minY { dy = board.minY - placedRect.minY } else if placedRect.maxY > board.maxY { dy = board.maxY - placedRect.maxY }
        placedRect = placedRect.offsetBy(dx: dx, dy: dy)

        let sourceCenter = CGPoint(x: source.midX, y: source.midY)
        let placedCenter = CGPoint(x: placedRect.midX, y: placedRect.midY)
        func mapPoint(_ p: CGPoint) -> CGPoint {
            CGPoint(x: placedCenter.x + (p.x - sourceCenter.x) * fit, y: placedCenter.y + (p.y - sourceCenter.y) * fit)
        }
        func mapRect(_ r: CGRect) -> CGRect {
            let c = mapPoint(CGPoint(x: r.midX, y: r.midY))
            return CGRect(x: c.x - r.width * fit / 2, y: c.y - r.height * fit / 2, width: r.width * fit, height: r.height * fit)
        }

        var out = NoteClipboardContent()
        out.strokes = content.strokes.map { stroke in
            var copy = stroke
            copy.id = makeID()
            copy.points = stroke.points.map(mapPoint)
            copy.width = stroke.width * Double(fit)
            return copy
        }
        out.images = content.images.map { note in
            var copy = note
            copy.id = makeID()
            copy.rect = mapRect(note.rect)
            return copy
        }
        out.texts = content.texts.map { note in
            var copy = note
            copy.id = makeID()
            copy.rect = mapRect(note.rect)
            copy.fontSize = note.fontSize * Double(fit)
            return copy
        }
        out.stickers = content.stickers.map { sticker in
            var copy = sticker
            copy.id = makeID()
            copy.rect = mapRect(sticker.rect)
            copy.mask = sticker.mask?.map { CGPoint(x: $0.x * fit, y: $0.y * fit) }
            copy.maskWidth = sticker.maskWidth.map { $0 * Double(fit) }
            // 貼った付箋は、新しく作った付箋と同じく復習の記録を持たない。
            copy.extra = MarkerSticker.newRecordFields
            return copy
        }
        out.bounds = placedRect
        return out
    }

    /// 選んだものを除いた後の、ページの中身（切り取り・削除）。
    static func removing(_ selection: NoteSelection, from page: StudyPage) -> StudyPage {
        var page = page
        let strokes = Set(selection.strokeIndices)
        page.strokes = page.strokes.enumerated().filter { !strokes.contains($0.offset) }.map(\.element)
        page.imageNotes.removeAll { selection.imageIDs.contains($0.id) }
        page.textNotes.removeAll { selection.textIDs.contains($0.id) }
        page.stickers.removeAll { selection.stickerIDs.contains($0.id) }
        return page
    }

    // MARK: 幾何

    static func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

    /// 点が多角形の中にあるか（偶奇の規則）。
    static func pointInPolygon(_ polygon: [CGPoint], _ point: CGPoint) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let a = polygon[i], b = polygon[j]
            if (a.y > point.y) != (b.y > point.y) {
                let x = (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x
                if point.x < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    // MARK: システムのクリップボード

    static func encode(_ content: NoteClipboardContent) -> Data? {
        try? JSONEncoder().encode(content)
    }

    static func decode(_ data: Data) -> NoteClipboardContent? {
        try? JSONDecoder().decode(NoteClipboardContent.self, from: data)
    }

    /// システムのクリップボードに入れる（このアプリの形と、あれば PNG）。
    @MainActor
    static func write(_ content: NoteClipboardContent, png: Data?) {
        guard let data = encode(content) else { return }
        var item: [String: Any] = [pasteboardType: data]
        if let png { item[UTType.png.identifier] = png }
        UIPasteboard.general.setItems([item])
    }

    /// 画像だけを入れる（「画像としてコピー」）。
    @MainActor
    static func writeImage(png: Data) {
        UIPasteboard.general.setItems([[UTType.png.identifier: png]])
    }

    /// このアプリの形の中身（無ければ nil）。
    @MainActor
    static func read() -> NoteClipboardContent? {
        guard UIPasteboard.general.contains(pasteboardTypes: [pasteboardType]),
              let data = UIPasteboard.general.data(forPasteboardType: pasteboardType) else { return nil }
        return decode(data)
    }

    /// PencilKit の投げ縄で「コピー」した線（PencilKit の形 com.apple.drawing）。
    nonisolated static var pencilKitType: String { PKAppleDrawingTypeIdentifier as String }

    /// PencilKit の投げ縄でコピーした線を、このアプリの形にして読む（ノートをまたいで貼るため）。
    /// 線の座標はコピーした時のキャンバスの座標なので、貼るページの inkScale で画像の座標に直す。
    @MainActor
    static func readPencilKitDrawing(inkScale: CGFloat) -> NoteClipboardContent? {
        guard inkScale > 0, UIPasteboard.general.contains(pasteboardTypes: [pencilKitType]),
              let data = UIPasteboard.general.data(forPasteboardType: pencilKitType),
              let drawing = try? PKDrawing(data: data), !drawing.strokes.isEmpty else { return nil }
        let scaled = drawing.transformed(using: CGAffineTransform(scaleX: 1 / inkScale, y: 1 / inkScale))
        var strokes: [Stroke] = []
        for pk in scaled.strokes {
            for var stroke in InkBridge.strokes(from: pk) {
                stroke.id = NoteID.make()
                strokes.append(stroke)
            }
        }
        guard !strokes.isEmpty else { return nil }
        var content = NoteClipboardContent()
        content.strokes = strokes
        content.bounds = scaled.bounds
        return content
    }

    /// 貼れるものがありそうか（中身は読まない。メニューを出すかの判断だけ）。
    @MainActor
    static var hasPastableContent: Bool {
        UIPasteboard.general.contains(pasteboardTypes: [pasteboardType, pencilKitType]) || UIPasteboard.general.hasImages
    }
}

/// 同じ所へ続けて貼った回数を数える（今のアプリの NoteClipboard.nextPasteStep と同じ）。
@MainActor
final class NoteClipboardPasteCounter {
    static let shared = NoteClipboardPasteCounter()
    private var lastKey: String?
    private var count = 0

    func nextStep(key: String) -> Int {
        count = key == lastKey ? count + 1 : 0
        lastKey = key
        return count
    }

    func reset() {
        lastKey = nil
        count = 0
    }
}
