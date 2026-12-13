import CoreGraphics
import Foundation
import PDFKit
import UIKit

// 手書きを「PDF の注釈」として書き出し・読み込む部品。
//
// - 書き出し: 線（Stroke）→ ink 注釈、テキストボックス（TextNote）→ freeText 注釈。
//   ほかの iPad のこのアプリ・GoodNotes・ファイルアプリのマークアップ・PDF Expert などで、1本ずつ消したり動かしたりできる。
// - 読み込み: ink・square・circle・line 注釈 → 線、freeText 注釈 → テキストボックス。
//
// 筆圧: PDF の ink 注釈は1本の線に1つの太さしか持てない。筆圧で太さが変わる線は、
// 線の基本の太さ（Stroke.width。PencilKit の点の大きさ）の一定の太さにする（ほかのアプリでは少し見た目が変わる）。
// 蛍光ペン: 色の濃さ（アルファ）を `markerOpacity` 倍にした ink 注釈にする。読み込みでは、
// 濃さが 0.75 より薄い ink 注釈を蛍光ペンとして戻す（GoodNotes・マークアップの蛍光ペンも同じく薄い ink 注釈）。

/// PDF のページの座標（点・y が上向き・回転する前）と、ノートの画像座標（150dpi・左上が原点・y が下向き）の行き来。
///
/// ページの見える範囲は cropBox で、PDF の /Rotate（時計回り）で回して表示する。
/// ノートのページは、その「回した後の見た目」を 150dpi にした大きさ（PDFPageImporter と同じ）。
struct NotePDFCoordinates: Equatable, Sendable {
    /// ページの見える枠（cropBox。ページの座標）。
    var cropBox: CGRect
    /// ページの回転（度・時計回り。90 の倍数）。
    var rotation: Int
    /// ページの左上に当たる、ノートの画像座標（ページの外に広げたページを書き出す時の、ずれの分）。
    var origin: CGPoint

    init(cropBox: CGRect, rotation: Int, origin: CGPoint = .zero) {
        self.cropBox = cropBox.standardized
        self.rotation = rotation
        self.origin = origin
    }

    /// PDFKit のページから作る。
    static func of(_ page: PDFPage, origin: CGPoint = .zero) -> NotePDFCoordinates {
        NotePDFCoordinates(cropBox: page.bounds(for: .cropBox), rotation: page.rotation, origin: origin)
    }

    /// 0・90・180・270 のどれか（90 の倍数でない値は近い方に丸める）。
    var quarterTurn: Int {
        let normalized = ((rotation % 360) + 360) % 360
        return (Int((Double(normalized) / 90).rounded()) % 4) * 90
    }

    /// 回した後の見た目の大きさ（PDF の点）。
    var displaySize: CGSize {
        let turned = quarterTurn == 90 || quarterTurn == 270
        return turned
            ? CGSize(width: cropBox.height, height: cropBox.width)
            : CGSize(width: cropBox.width, height: cropBox.height)
    }

    /// ページの座標 → ノートの画像座標。
    var pageToNote: CGAffineTransform {
        let c = cropBox
        // まず「回した後の見た目」の点（左上が原点・y が下向き）にする。
        let display: CGAffineTransform
        switch quarterTurn {
        case 90:
            // 時計回りに 90 度: X = y - minY、Y = x - minX。
            display = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: -c.minY, ty: -c.minX)
        case 180:
            display = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: c.maxX, ty: -c.minY)
        case 270:
            display = CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: c.maxY, ty: c.maxX)
        default:
            display = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -c.minX, ty: c.maxY)
        }
        let k = CGFloat(NotePageGeometry.pixelsPerPoint)
        return display
            .concatenating(CGAffineTransform(scaleX: k, y: k))
            .concatenating(CGAffineTransform(translationX: origin.x, y: origin.y))
    }

    /// ノートの画像座標 → ページの座標。
    var noteToPage: CGAffineTransform {
        pageToNote.inverted()
    }

    /// 変換で長さが何倍になるか（回転は長さを変えない）。
    static func lengthScale(of transform: CGAffineTransform) -> CGFloat {
        sqrt(abs(transform.a * transform.d - transform.b * transform.c))
    }
}

/// 読み込んだ注釈から作った、1ページ分の線とテキスト（ノートの画像座標）。
struct PDFImportedMarks: Equatable, Sendable {
    var strokes: [Stroke] = []
    var texts: [TextNote] = []

    var isEmpty: Bool { strokes.isEmpty && texts.isEmpty }
}

/// PDF の読み込みで、ほかのアプリの書き込み（注釈）をどうするか。
enum PDFInkImportMode: Sendable, Equatable {
    /// 今までどおり、背景の一部として見せる（消せない）。
    case background
    /// 線・テキストボックスにして、このアプリで消したり直したりできるようにする（背景からは外す）。
    case editable
}

enum NotePDFAnnotations {
    /// 蛍光ペンの ink 注釈の濃さ（線の色の濃さに掛ける）。
    static let markerOpacity: CGFloat = 0.4
    /// これより薄い ink 注釈は、蛍光ペンとして読む。
    static let markerThreshold: CGFloat = 0.75

    // MARK: 書き出し（ノート → 注釈）

    /// 線1本を ink 注釈にする。`noteToPage` はノートの画像座標 → ページの座標。点の無い線は nil。
    static func inkAnnotation(for stroke: Stroke, noteToPage: CGAffineTransform) -> PDFAnnotation? {
        // 今のアプリの図形（四角は2点など）は、画面と同じく輪郭の点の並びにする（InkBridge と同じ）。
        let isShape = stroke.shape != nil && stroke.points.count >= 2
        let notePoints = isShape ? StrokeShapeGeometry.densePolyline(stroke) : stroke.points
        let points = notePoints.map { $0.applying(noteToPage) }
        guard let first = points.first else { return nil }
        // 筆圧は使わず、線の基本の太さで一定にする（PDF の ink 注釈は1本1つの太さ）。
        let lineWidth = max(CGFloat(stroke.width) * NotePDFCoordinates.lengthScale(of: noteToPage), 0.1)

        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points {
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }
        let bounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            .insetBy(dx: -lineWidth, dy: -lineWidth)

        let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        // ink 注釈の線は「注釈の枠の左下からの座標」で渡す（PDFKit が書く時にページの座標に戻す）。
        let path = UIBezierPath()
        path.move(to: CGPoint(x: first.x - bounds.minX, y: first.y - bounds.minY))
        if points.count == 1 {
            // 点だけの線（タップした点）も見えるよう、ごく短い線にする。
            path.addLine(to: CGPoint(x: first.x - bounds.minX + 0.01, y: first.y - bounds.minY))
        } else {
            for point in points.dropFirst() {
                path.addLine(to: CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY))
            }
        }
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        annotation.add(path)

        let border = PDFBorder()
        border.lineWidth = lineWidth
        annotation.border = border
        let color = InkBridge.uiColor(stroke.color)
        if stroke.isMarker {
            let alpha = ARGB.components(stroke.color).alpha
            annotation.color = color.withAlphaComponent(max(0.05, alpha * markerOpacity))
        } else {
            annotation.color = color
        }
        return annotation
    }

    /// テキストボックスを freeText 注釈にする。回した箱・空の箱は nil（回した箱は、呼ぶ側で絵として描く）。
    static func freeTextAnnotation(for note: TextNote, noteToPage: CGAffineTransform) -> PDFAnnotation? {
        guard note.rotation == 0, !note.text.isEmpty, note.rect.width > 0, note.rect.height > 0 else { return nil }
        let bounds = note.rect.applying(noteToPage).standardized
        let scale = NotePDFCoordinates.lengthScale(of: noteToPage)
        let annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
        annotation.contents = note.text
        annotation.font = freeTextFont(for: note, scale: scale)
        annotation.fontColor = InkBridge.uiColor(note.color)
        annotation.alignment = switch note.align {
        case 1: .center
        case 2: .right
        default: .left
        }
        // 背景色の箱は背景色を付ける。枠線は付けない（枠線の箱も、文字だけになる）。
        annotation.color = note.boxStyle == 1 ? InkBridge.uiColor(note.boxColor) : .clear
        let border = PDFBorder()
        border.lineWidth = 0
        annotation.border = border
        return annotation
    }

    /// freeText の文字の形。フォントを決めていない箱は、ほかのアプリでも日本語が出やすいヒラギノ角ゴにする
    /// （システムのフォントの名前は、ほかのアプリで見つからないことがある）。
    static func freeTextFont(for note: TextNote, scale: CGFloat) -> UIFont {
        let size = max(CGFloat(note.fontSize) * scale, 1)
        if note.fontFamily.isEmpty, let font = UIFont(name: note.bold ? "HiraginoSans-W6" : "HiraginoSans-W3", size: size) {
            return font
        }
        let attributes = TextNoteDrawing.attributes(for: note, scale: scale)
        return (attributes[.font] as? UIFont) ?? UIFont.systemFont(ofSize: size)
    }

    // MARK: 読み込み（注釈 → ノート）

    /// 注釈の種類（"/Ink" や "Ink" を "ink" にそろえる）。
    static func subtype(of annotation: PDFAnnotation) -> String {
        var type = annotation.type ?? ""
        if type.hasPrefix("/") { type.removeFirst() }
        return type.lowercased()
    }

    /// 線・テキストにできる注釈か。
    static func isConvertible(_ annotation: PDFAnnotation) -> Bool {
        guard annotation.shouldDisplay else { return false }
        switch subtype(of: annotation) {
        case "ink":
            return !(annotation.paths ?? []).isEmpty
        case "freetext":
            return !(annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "square", "circle":
            // 塗りつぶした図形は、線にすると形が変わるので背景のまま。
            return !hasFill(annotation)
        case "line":
            return true
        default:
            return false
        }
    }

    /// 1つの注釈を、ノートの線・テキストにする。できない注釈は nil。
    static func marks(from annotation: PDFAnnotation, coordinates: NotePDFCoordinates) -> PDFImportedMarks? {
        guard isConvertible(annotation) else { return nil }
        let toNote = coordinates.pageToNote
        let scale = NotePDFCoordinates.lengthScale(of: toNote)
        let bounds = annotation.bounds.standardized
        let lineWidth = max(annotation.border?.lineWidth ?? 1, 0.25)
        var result = PDFImportedMarks()

        switch subtype(of: annotation) {
        case "ink":
            let lines = (annotation.paths ?? []).flatMap { polylines(of: $0.cgPath) }
            let offset = pathOffset(for: lines.flatMap { $0 }, bounds: bounds, tolerance: lineWidth + 2)
            for line in lines where !line.isEmpty {
                let points = line.map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y).applying(toNote) }
                result.strokes.append(stroke(points: points, color: annotation.color, lineWidth: lineWidth * scale))
            }
        case "square":
            let r = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
            let corners = [
                CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY),
                CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.minY),
            ]
            result.strokes.append(stroke(points: corners.map { $0.applying(toNote) }, color: annotation.color,
                                        lineWidth: lineWidth * scale, solid: true))
        case "circle":
            let r = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
            let steps = 48
            let points = (0...steps).map { step -> CGPoint in
                let angle = Double(step) / Double(steps) * 2 * .pi
                return CGPoint(x: r.midX + r.width / 2 * CGFloat(cos(angle)),
                               y: r.midY + r.height / 2 * CGFloat(sin(angle)))
            }
            result.strokes.append(stroke(points: points.map { $0.applying(toNote) }, color: annotation.color,
                                        lineWidth: lineWidth * scale, solid: true))
        case "line":
            let ends = [annotation.startPoint, annotation.endPoint]
            let offset = pathOffset(for: ends, bounds: bounds, tolerance: lineWidth + 2)
            let points = ends.map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y).applying(toNote) }
            result.strokes.append(stroke(points: points, color: annotation.color, lineWidth: lineWidth * scale, solid: true))
        case "freetext":
            let rect = bounds.applying(toNote).standardized
            let fontSize = Double((annotation.font?.pointSize ?? 12) * scale)
            var note = TextNote(
                id: NoteID.make(),
                rect: rect,
                text: annotation.contents ?? "",
                color: InkBridge.argb(from: annotation.fontColor ?? .black),
                fontSize: max(fontSize, 4)
            )
            note.align = switch annotation.alignment {
            case .center: 1
            case .right: 2
            default: 0
            }
            if let name = annotation.font?.fontName,
               name.contains("W6") || name.localizedCaseInsensitiveContains("bold") {
                note.bold = true
            }
            if annotation.color.cgColor.alpha > 0.05 {
                note.boxStyle = 1
                note.boxColor = InkBridge.argb(from: annotation.color.withAlphaComponent(1))
            }
            result.texts.append(note)
        default:
            return nil
        }
        return result.isEmpty ? nil : result
    }

    /// ページの中の、線・テキストにできる注釈の数。
    static func convertibleCount(in page: PDFPage) -> Int {
        page.annotations.filter(isConvertible).count
    }

    /// PDF の中の、線・テキストにできる注釈の数。読めない・鍵のかかった PDF は 0。
    static func convertibleCount(in document: PDFDocument) -> Int {
        guard !document.isLocked else { return 0 }
        var count = 0
        for index in 0..<document.pageCount {
            if let page = document.page(at: index) { count += convertibleCount(in: page) }
        }
        return count
    }

    /// ファイルの PDF の、線・テキストにできる注釈の数（ファイルアプリの外のファイルも読む）。
    static func convertibleCount(url: URL) -> Int {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        guard let document = PDFDocument(url: url) else { return 0 }
        return convertibleCount(in: document)
    }

    /// 書き込み（注釈）を取り出して線・テキストにし、取り出した注釈を除いた PDF を `destination` に書く。
    /// 戻り値は「PDF のページ番号（0始まり）→ そのページの線・テキスト」。取り出す注釈が無い・書けない時は nil
    /// （呼ぶ側は元の PDF をそのまま使う）。ほかの注釈（リンク・フォーム・メモなど）は背景の一部として残す。
    static func extractAndStrip(source: URL, destination: URL) -> [Int: PDFImportedMarks]? {
        guard let document = PDFDocument(url: source), !document.isLocked else { return nil }
        var result: [Int: PDFImportedMarks] = [:]
        var removed = false
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let coordinates = NotePDFCoordinates.of(page)
            var pageMarks = PDFImportedMarks()
            for annotation in page.annotations {
                guard let found = Self.marks(from: annotation, coordinates: coordinates) else { continue }
                pageMarks.strokes += found.strokes
                pageMarks.texts += found.texts
                // 吹き出し（ポップアップ）も一緒に外す。
                if let popup = annotation.popup {
                    page.removeAnnotation(popup)
                }
                page.removeAnnotation(annotation)
                removed = true
            }
            if !pageMarks.isEmpty { result[index] = pageMarks }
        }
        guard removed, document.write(to: destination) else { return nil }
        return result
    }

    // MARK: 部品

    /// 図形に塗りがあるか。
    private static func hasFill(_ annotation: PDFAnnotation) -> Bool {
        guard let interior = annotation.interiorColor else { return false }
        return interior.cgColor.alpha > 0.01
    }

    /// 読んだ注釈の色・太さから線を作る。薄い色の ink 注釈は蛍光ペンにする（`solid` の図形はしない）。
    private static func stroke(points: [CGPoint], color: UIColor, lineWidth: CGFloat, solid: Bool = false) -> Stroke {
        let alpha = color.cgColor.alpha
        let isMarker = !solid && alpha < markerThreshold
        var argb = InkBridge.argb(from: color)
        if isMarker {
            // 書き出しで薄くした分を戻す（PencilKit の蛍光ペンは、それ自体が透けて描かれる）。
            let restored = Int((min(1, alpha / markerOpacity) * 255).rounded())
            argb = (argb & 0x00FF_FFFF) | (restored << 24)
        }
        return Stroke(
            id: NoteID.make(),
            color: argb,
            width: Double(max(lineWidth, 0.5)),
            isMarker: isMarker,
            points: points,
            pressures: nil,
            kind: nil
        )
    }

    /// ink・line 注釈の点が「注釈の枠の左下からの座標」か「ページの座標」かを見分け、ページの座標にするためのずれを返す。
    /// PDFKit は前者で返すが、作ったアプリや OS の版によっては後者のこともあるので、枠に収まる方を選ぶ。
    static func pathOffset(for points: [CGPoint], bounds: CGRect, tolerance: CGFloat) -> CGPoint {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points {
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }
        let used = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let absolute = bounds.insetBy(dx: -tolerance, dy: -tolerance)
        let relative = CGRect(origin: .zero, size: bounds.size).insetBy(dx: -tolerance, dy: -tolerance)
        if !absolute.contains(used), relative.contains(used) {
            return bounds.origin
        }
        return .zero
    }

    /// パスを折れ線の並びにする（移動ごとに別の線。曲線は細かい折れ線にする）。
    static func polylines(of path: CGPath) -> [[CGPoint]] {
        let collector = PolylineCollector()
        path.applyWithBlock { pointer in
            collector.add(pointer.pointee)
        }
        return collector.finish()
    }
}

/// CGPath の要素を集める（applyWithBlock の中から書き込むための入れ物）。
private final class PolylineCollector: @unchecked Sendable {
    private var lines: [[CGPoint]] = []
    private var current: [CGPoint] = []
    private static let curveSteps = 8

    func add(_ element: CGPathElement) {
        switch element.type {
        case .moveToPoint:
            if !current.isEmpty { lines.append(current) }
            current = [element.points[0]]
        case .addLineToPoint:
            current.append(element.points[0])
        case .addQuadCurveToPoint:
            let start = current.last ?? element.points[0]
            let control = element.points[0]
            let end = element.points[1]
            for step in 1...Self.curveSteps {
                let t = CGFloat(step) / CGFloat(Self.curveSteps)
                let u = 1 - t
                current.append(CGPoint(
                    x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                    y: u * u * start.y + 2 * u * t * control.y + t * t * end.y
                ))
            }
        case .addCurveToPoint:
            let start = current.last ?? element.points[0]
            let c1 = element.points[0]
            let c2 = element.points[1]
            let end = element.points[2]
            for step in 1...Self.curveSteps {
                let t = CGFloat(step) / CGFloat(Self.curveSteps)
                let u = 1 - t
                let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                current.append(CGPoint(
                    x: a * start.x + b * c1.x + c * c2.x + d * end.x,
                    y: a * start.y + b * c1.y + c * c2.y + d * end.y
                ))
            }
        case .closeSubpath:
            if let first = current.first, current.count > 1 { current.append(first) }
        @unknown default:
            break
        }
    }

    func finish() -> [[CGPoint]] {
        if !current.isEmpty {
            lines.append(current)
            current = []
        }
        return lines
    }
}
