import CoreGraphics
import Foundation
import UIKit

// 「囲んで質問」の形と、囲んだ線からページの枠を決める計算（純粋な関数。単体テストする）。
//
// 流れ: 編集画面の上に CircleAskOverlayView を重ね、指かペンシルで囲む → 囲んだ点を host にページの座標へ
// 直してもらう（CircleAskPageHit）→ ここでページと枠（CircleAskRegion）を決める → 切り抜いて AI に聞く。

// MARK: - 編集画面とのやり取り

/// 「囲んで質問」が、開いているノートとやり取りするための口（編集画面が持つ）。
@MainActor
protocol CircleAskHost: AnyObject, Sendable {
    /// 開いているノートの id（会話の鍵に使う）。
    var circleAskNoteID: String { get }
    /// 重ねた面（view）の上の点を、ページの上の点（ページの画像座標）に直す。ページの外なら nil。
    /// ページの縁から少し外れた点（ページのすき間）は、近いページの点として返してよい（後で枠に収める）。
    func circleAskLocate(_ point: CGPoint, in view: UIView) -> CircleAskPageHit?
    /// ページの大きさ（画像座標）。無いページなら nil。
    func circleAskPageSize(pageID: String) -> CGSize?
    /// ページの枠（画像座標）の中を描いた絵。長い辺は maxPixel ピクセルまで。
    /// 背景（写真・PDF）・貼った画像・手書き・テキストボックスを重ねる。`CircleAskPageRenderer` を使えばよい。
    func circleAskPageImage(pageID: String, rect: CGRect, maxPixel: Int) async -> CircleAskImageBox?
    /// 枠の中にある文字（テキストボックスと、もう読んである手書き・印刷の文字）。`CircleAskText.collect` を使えばよい。
    func circleAskTextInRect(pageID: String, rect: CGRect) -> String
    /// ページの前後の文脈（ノート名・ページ番号・ページ全体の文字）。`CircleAskText.pageContext` を使えばよい。
    func circleAskPageContext(pageID: String) -> CircleAskPageContext
    /// 答えを、枠の横にテキストボックスとして貼る（元に戻せるように）。貼れたら true。
    func circleAskInsertTextBox(pageID: String, nextTo rect: CGRect, text: String) -> Bool
    /// 答えを、枠の横に「しまえる付箋」として貼る（見出しは質問、しまった形で置く）。貼れたら true。
    func circleAskInsertFoldingSticky(pageID: String, nextTo rect: CGRect, title: String, text: String) -> Bool
    /// 答えをカードにして単語帳に入れる。
    func circleAskAddCard(front: String, back: String, pageID: String) async throws
    /// 吹き出し（iPad）・シート（iPhone）を出す画面。
    var circleAskPresenter: UIViewController { get }
}

// MARK: - 形

/// 重ねた面の1点を、ページの上に直したもの。
struct CircleAskPageHit: Equatable, Sendable {
    var pageID: String
    /// ページの画像座標（左上が原点・y が下向き）。
    var point: CGPoint
    /// ページの大きさ（画像座標）。
    var pageSize: CGSize
}

/// 囲んだ所（ページと、ページの画像座標の枠）。
struct CircleAskRegion: Equatable, Sendable {
    var pageID: String
    /// 切り抜く枠（少し余白を足し、ページに収めたもの）。
    var rect: CGRect
    /// 囲んだ線（ページの画像座標）。閉じていない線（下線・なぞり）や、投げ縄の枠から来たときは空。
    var polygon: [CGPoint]
    var pageSize: CGSize
}

/// CGImage を裏のキューとやり取りするための箱。
struct CircleAskImageBox: @unchecked Sendable {
    let image: CGImage
}

/// 囲んだページの前後の文脈。
struct CircleAskPageContext: Equatable, Sendable {
    var noteTitle: String
    var subject: String
    /// 1から。
    var pageNumber: Int
    var pageCount: Int
    /// ページ全体の文字（印刷・手書きを読んだもの、テキストボックス）。長ければ後で切る。
    var pageText: String

    static let empty = CircleAskPageContext(noteTitle: "", subject: "", pageNumber: 1, pageCount: 1, pageText: "")
}

// MARK: - 囲んだ線の計算

enum CircleAskGeometry {
    /// 枠に足す余白（ページの幅に対する割合）。
    static let paddingFraction: CGFloat = 0.02
    /// 余白の最小（画像座標）。
    static let minimumPadding: CGFloat = 8
    /// 枠の短い辺の最小（ページの幅に対する割合）。小さすぎる切り抜きは AI が読めない。
    static let minimumSideFraction: CGFloat = 0.08
    /// タップとみなす動きの長さ（画面の pt）。
    static let tapLength: CGFloat = 12
    /// 囲みとして受け付ける最短の線の長さと、枠の長い辺（画面の pt）。
    static let minimumLoopLength: CGFloat = 40
    static let minimumLoopSide: CGFloat = 28
    /// 始めと終わりがこの割合（枠の対角線に対して）より近ければ、閉じた囲みとみなす。
    static let closedFraction: CGFloat = 0.35

    /// 点の並びを囲む最小の枠。点が無ければ .null。
    nonisolated static func boundingRect(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 線の長さ（点をつないだ長さ）。
    nonisolated static func pathLength(_ points: [CGPoint]) -> CGFloat {
        guard points.count > 1 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<points.count {
            total += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        return total
    }

    /// ほとんど動かさずに離した（＝タップ）。
    nonisolated static func isTap(_ points: [CGPoint]) -> Bool {
        let box = boundingRect(points)
        guard !box.isNull else { return true }
        return pathLength(points) < tapLength && max(box.width, box.height) < tapLength
    }

    /// 囲み（または下線・なぞり）として使える長さ・大きさか（画面の pt）。
    nonisolated static func isUsableLoop(_ points: [CGPoint]) -> Bool {
        let box = boundingRect(points)
        guard !box.isNull, points.count >= 3 else { return false }
        return pathLength(points) >= minimumLoopLength && max(box.width, box.height) >= minimumLoopSide
    }

    /// 始めと終わりが近い（閉じた囲み）か。下線・なぞりは false。
    nonisolated static func isClosedLoop(_ points: [CGPoint]) -> Bool {
        guard points.count >= 4, let first = points.first, let last = points.last else { return false }
        let box = boundingRect(points)
        let diagonal = hypot(box.width, box.height)
        guard diagonal > 0, box.width > 0, box.height > 0 else { return false }
        // 細長すぎる（ほぼ線）ものは囲みではない。
        guard min(box.width, box.height) >= diagonal * 0.12 else { return false }
        return hypot(last.x - first.x, last.y - first.y) <= diagonal * closedFraction
    }

    /// いちばん多くの点が乗ったページ（同じ数なら先に出てきたページ）。
    nonisolated static func dominantPage(_ hits: [CircleAskPageHit]) -> String? {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for hit in hits {
            if counts[hit.pageID] == nil { order.append(hit.pageID) }
            counts[hit.pageID, default: 0] += 1
        }
        var best: String?
        var bestCount = 0
        for id in order {
            let count = counts[id] ?? 0
            if count > bestCount {
                best = id
                bestCount = count
            }
        }
        return best
    }

    /// 点をページの中に収める。
    nonisolated static func clamp(_ point: CGPoint, to size: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), size.width), y: min(max(point.y, 0), size.height))
    }

    /// 枠をページの中に収める。はみ出した分は切らずに内側へずらし、ページより大きければページの大きさにする。
    nonisolated static func clamp(_ rect: CGRect, to size: CGSize) -> CGRect {
        guard !rect.isNull, size.width > 0, size.height > 0 else { return .null }
        var r = rect.standardized
        r.size.width = min(r.width, size.width)
        r.size.height = min(r.height, size.height)
        r.origin.x = min(max(r.minX, 0), size.width - r.width)
        r.origin.y = min(max(r.minY, 0), size.height - r.height)
        return r
    }

    /// 余白を足し、短すぎる辺を広げ、ページに収めた枠。
    nonisolated static func padded(_ rect: CGRect, pageSize: CGSize) -> CGRect {
        guard !rect.isNull, pageSize.width > 0, pageSize.height > 0 else { return .null }
        let pad = max(minimumPadding, pageSize.width * paddingFraction)
        var r = rect.standardized.insetBy(dx: -pad, dy: -pad)
        let minSide = min(pageSize.width * minimumSideFraction, pageSize.width, pageSize.height)
        if r.width < minSide { r = r.insetBy(dx: -(minSide - r.width) / 2, dy: 0) }
        if r.height < minSide { r = r.insetBy(dx: 0, dy: -(minSide - r.height) / 2) }
        return clamp(r, to: pageSize)
    }

    /// 囲んだ点（ページに直したもの）から、ページと枠を決める。点の乗ったページが無ければ nil。
    nonisolated static func region(from hits: [CircleAskPageHit]) -> CircleAskRegion? {
        guard let pageID = dominantPage(hits) else { return nil }
        let onPage = hits.filter { $0.pageID == pageID }
        guard onPage.count >= 2, let size = onPage.first?.pageSize, size.width > 0, size.height > 0 else { return nil }
        let points = onPage.map { clamp($0.point, to: size) }
        let bounds = boundingRect(points)
        guard !bounds.isNull, max(bounds.width, bounds.height) >= 1 else { return nil }
        let rect = padded(bounds, pageSize: size)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return nil }
        return CircleAskRegion(pageID: pageID, rect: rect, polygon: isClosedLoop(points) ? points : [], pageSize: size)
    }

    /// 投げ縄などで選んだ枠から（線は無し）。
    nonisolated static func region(pageID: String, rect: CGRect, pageSize: CGSize) -> CircleAskRegion? {
        let r = padded(rect, pageSize: pageSize)
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return nil }
        return CircleAskRegion(pageID: pageID, rect: r, polygon: [], pageSize: pageSize)
    }

    /// ページの画像座標の線を、切り抜いた絵（crop の枠を size ピクセルにしたもの）の座標へ。
    nonisolated static func pixelPolygon(_ polygon: [CGPoint], crop: CGRect, size: CGSize) -> [CGPoint] {
        guard crop.width > 0, crop.height > 0 else { return [] }
        let sx = size.width / crop.width, sy = size.height / crop.height
        return polygon.map { CGPoint(x: ($0.x - crop.minX) * sx, y: ($0.y - crop.minY) * sy) }
    }

    /// 切り抜く絵の倍率（画像座標1あたりのピクセル）。長い辺を maxPixel まで、ただし maxScale 倍まで。
    nonisolated static func renderScale(for rect: CGRect, maxPixel: Int, maxScale: CGFloat = 4) -> CGFloat {
        let longest = max(rect.width, rect.height)
        guard longest > 0, maxPixel > 0 else { return 1 }
        return min(maxScale, CGFloat(maxPixel) / longest)
    }

    /// 答えを貼るテキストボックスの置き場所（画像座標）。右に空きがあれば右、なければ左、それも無ければ下（下が無ければ上）。
    /// 高さは1行分（貼る側で文字に合わせて伸ばす）。
    nonisolated static func textBoxRect(nextTo region: CGRect, pageSize: CGSize, fontSize: Double) -> CGRect {
        let gap = max(8, pageSize.width * 0.015)
        let lineHeight = CGFloat(TextNoteGeometry.singleLineHeight(fontSize: fontSize))
        let minWidth = max(CGFloat(TextNoteGeometry.minWidth(fontSize: fontSize)), pageSize.width * 0.25)
        let preferred = min(max(pageSize.width * 0.38, minWidth), pageSize.width)
        let right = pageSize.width - region.maxX - gap
        if right >= minWidth {
            let width = min(preferred, right)
            let y = min(max(0, region.minY), max(0, pageSize.height - lineHeight))
            return CGRect(x: region.maxX + gap, y: y, width: width, height: lineHeight)
        }
        let left = region.minX - gap
        if left >= minWidth {
            let width = min(preferred, left)
            let y = min(max(0, region.minY), max(0, pageSize.height - lineHeight))
            return CGRect(x: region.minX - gap - width, y: y, width: width, height: lineHeight)
        }
        let width = min(max(region.width, preferred), pageSize.width)
        let x = min(max(0, region.minX), max(0, pageSize.width - width))
        var y = region.maxY + gap
        if y + lineHeight > pageSize.height {
            y = region.minY - gap - lineHeight
        }
        y = min(max(0, y), max(0, pageSize.height - lineHeight))
        return CGRect(x: x, y: y, width: width, height: lineHeight)
    }
}

// MARK: - 枠の中の文字

enum CircleAskText {
    /// ページの文脈の文字の上限（文字数）。
    static let pageTextLimit = 4000

    /// 枠の中にある文字。テキストボックス（枠と重なるもの）と、読んである文字の配置のうち枠の中の文字。
    nonisolated static func collect(page: StudyPage, rect: CGRect, layout: PageTextLayout?) -> String {
        var parts: [String] = []
        let notes = page.textNotes
            .filter { note in
                let text = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return false }
                let overlap = note.rect.intersection(rect)
                guard !overlap.isNull, note.rect.width > 0, note.rect.height > 0 else { return false }
                let center = CGPoint(x: note.rect.midX, y: note.rect.midY)
                return rect.contains(center) || overlap.width * overlap.height >= note.rect.width * note.rect.height * 0.3
            }
            .sorted { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }
        for note in notes {
            parts.append(note.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let layout {
            for line in layout.lines where line.bounds.intersects(rect) {
                var text = ""
                for (glyph, box) in zip(line.glyphs, line.chars) where rect.contains(CGPoint(x: box.midX, y: box.midY)) {
                    text += glyph
                }
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { parts.append(trimmed) }
            }
        }
        return parts.joined(separator: "\n")
    }

    /// ページの文脈（ノート名・ページ番号・ページ全体の文字）。
    nonisolated static func pageContext(document: StudyDocument, pageID: String, layout: PageTextLayout?) -> CircleAskPageContext {
        guard let index = document.pages.firstIndex(where: { $0.id == pageID }) else {
            return CircleAskPageContext(noteTitle: document.title, subject: document.subject,
                                        pageNumber: 1, pageCount: max(1, document.pages.count), pageText: "")
        }
        let page = document.pages[index]
        var texts: [String] = []
        if let layout, !layout.isEmpty {
            texts.append(layout.fullText)
        } else if let stored = page.extractedText, !stored.isEmpty {
            texts.append(stored)
        }
        let boxes = page.textNotes.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !boxes.isEmpty { texts.append(boxes.joined(separator: "\n")) }
        let joined = texts.joined(separator: "\n")
        return CircleAskPageContext(
            noteTitle: document.title,
            subject: document.subject,
            pageNumber: index + 1,
            pageCount: document.pages.count,
            pageText: String(joined.prefix(pageTextLimit))
        )
    }
}
