import CoreGraphics
import Foundation

// AI に、ページで暗記マーカーを引くとよい所を選んでもらう（今のアプリの marker_suggestion_service.dart）。
// 位置は AI の座標ではなく、端末で読み取った文字の位置（PageTextLayout）から求める。AI が選ぶのは
// 「どの行のどの文字列か」だけなので、枠がずれにくい。行が見つからなければ AI の枠（0〜1）を使う。

/// AI が出した暗記マーカーの候補1つ。枠はページの画像座標。
struct MarkerSuggestion: Equatable, Identifiable, Sendable {
    var id: String
    var rect: CGRect
    /// 隠す文字列（読み取った文字。数式などでは空）。
    var text: String
    var reason: String
    /// 1（必ず覚える）〜3（余裕があれば）。
    var priority: Int
}

extension PageTextLayout {
    /// line 行の中で text に当たる部分の枠。見つからなければ nil（Dart の PageTextLayout.locate）。
    /// 全角・半角、大文字・小文字、空白の違いは無視する。
    func locate(line: Int, text: String) -> CGRect? {
        guard line >= 0, line < lines.count else { return nil }
        let l = lines[line]
        let glyphs = l.glyphs
        let target = SearchText.normalize(text)
        guard !target.isEmpty, l.chars.count == glyphs.count else { return nil }
        for i in glyphs.indices where !SearchText.normalize(glyphs[i]).isEmpty {
            var joined = ""
            for j in i..<glyphs.count {
                joined += SearchText.normalize(glyphs[j])
                if joined == target {
                    return l.chars[i...j].reduce(CGRect.null) { $0.union($1) }
                }
                if joined.count >= target.count { break }
            }
        }
        return nil
    }
}

enum MarkerSuggestions {
    /// 一度に頼む候補の数（今のアプリと同じ12）。
    static let maxCount = 12

    /// 依頼の中身（ページの絵・読み取った行・今ある付箋の枠）。
    static func request(page: StudyPage, jpeg: Data, title: String, layout: PageTextLayout?) -> AIMarkerSuggestionRequest {
        let lines = layout?.lines ?? []
        return AIMarkerSuggestionRequest(
            image: jpeg,
            title: title,
            max: maxCount,
            lines: lines.enumerated().map { i, line in
                AIMarkerSuggestionRequest.Line(id: i, text: line.text, box: AIStudyPages.normalized(line.bounds, page: page))
            },
            existing: page.stickers.map { AIStudyPages.normalized($0.rect, page: page) }
        )
    }

    /// サーバーの答えを、ページの上の枠つきの候補にする（MarkerSuggestionService.parse と同じ）。
    /// 今ある付箋や、先に選んだ候補と半分より多く重なるものは捨てる。
    static func parse(_ response: JSONValue, page: StudyPage, layout: PageTextLayout?,
                      makeID: (Int) -> String = { "\(NoteID.make())-\($0)" }) -> [MarkerSuggestion] {
        var result: [MarkerSuggestion] = []
        guard let raw = response.objectValue?["suggestions"]?.arrayValue else { return result }
        for item in raw {
            guard let o = item.objectValue else { continue }
            let text = o["text"]?.stringValue ?? ""
            var rect: CGRect?
            if let line = o["line"]?.intValue, let layout, let found = layout.locate(line: line, text: text) {
                // 文字にぴったりだと端が見えるので、文字の高さに応じて少し広げる。
                let pad = found.height * 0.12
                rect = found.insetBy(dx: -pad, dy: -pad)
            }
            if rect == nil, let box = o["box"]?.arrayValue, box.count >= 4 {
                let v = box.prefix(4).map { $0.numberValue ?? 0 }
                rect = CGRect(x: v[0] * page.imageWidth, y: v[1] * page.imageHeight,
                              width: v[2] * page.imageWidth, height: v[3] * page.imageHeight)
            }
            guard let r = rect, r.width >= 2, r.height >= 2 else { continue }
            if page.stickers.contains(where: { overlapRatio($0.rect, r) > 0.5 })
                || result.contains(where: { overlapRatio($0.rect, r) > 0.5 }) {
                continue
            }
            let priority = min(max(o["priority"]?.intValue ?? 2, 1), 3)
            result.append(MarkerSuggestion(id: makeID(result.count), rect: r, text: text,
                                           reason: o["reason"]?.stringValue ?? "", priority: priority))
        }
        return result
    }

    /// 小さいほうの枠の面積に対する重なりの割合。
    static func overlapRatio(_ a: CGRect, _ b: CGRect) -> Double {
        let i = a.intersection(b)
        guard !i.isNull, i.width > 0, i.height > 0 else { return 0 }
        let smaller = min(a.width * a.height, b.width * b.height)
        return smaller <= 0 ? 0 : Double(i.width * i.height / smaller)
    }

    /// 枠（文字の範囲）を覆う、横一本の暗記マーカーの帯（DocumentController.addMarkerStickerForRect と同じ）。
    static func band(for rect: CGRect, color: Int = MarkerPalette.defaultColor, id: String = NoteID.make()) -> MarkerSticker {
        let h = rect.height
        let cy = rect.midY
        var left = rect.minX + h * 0.3
        var right = rect.maxX - h * 0.3
        if right <= left {
            left = rect.midX - 0.5
            right = rect.midX + 0.5
        }
        return MarkerSticker.band(points: [CGPoint(x: left, y: cy), CGPoint(x: right, y: cy)],
                                  width: Double(h), color: color, id: id)
    }

    /// ページの絵を作り、AI に候補を尋ねる。layout は読み取った文字（無ければ AI の枠だけを使う）。
    static func suggest(page: StudyPage, title: String, layout: PageTextLayout?,
                        transport: any AIStudyTransport, imaging: any AIStudyPageImaging) async throws -> [MarkerSuggestion] {
        guard transport.isConfigured else { throw AIStudyError.notConfigured }
        guard let jpeg = await imaging.jpegs(for: [page]).first else { throw AIStudyError.noImages }
        let response = try await transport.markerSuggestions(request(page: page, jpeg: jpeg, title: title, layout: layout))
        return parse(response, page: page, layout: layout)
    }
}

/// ページごとの、まだ選んでいない候補（DocumentController の _markerSuggestions と同じ扱い）。
/// 採用すると帯の付箋を返すので、呼ぶ側がページの stickers に足す（元に戻す対応は呼ぶ側で）。
struct MarkerSuggestionList: Equatable, Sendable {
    private(set) var byPage: [String: [MarkerSuggestion]] = [:]

    func suggestions(for pageID: String) -> [MarkerSuggestion] { byPage[pageID] ?? [] }

    var isEmpty: Bool { byPage.isEmpty }

    mutating func set(_ list: [MarkerSuggestion], for pageID: String) {
        byPage[pageID] = list.isEmpty ? nil : list
    }

    mutating func reject(_ id: String, on pageID: String) {
        guard var list = byPage[pageID] else { return }
        list.removeAll { $0.id == id }
        byPage[pageID] = list.isEmpty ? nil : list
    }

    /// 1つ採用して、その帯の付箋を返す（見つからなければ nil）。
    mutating func accept(_ id: String, on pageID: String, color: Int = MarkerPalette.defaultColor) -> MarkerSticker? {
        guard var list = byPage[pageID], let i = list.firstIndex(where: { $0.id == id }) else { return nil }
        let s = list.remove(at: i)
        byPage[pageID] = list.isEmpty ? nil : list
        return MarkerSuggestions.band(for: s.rect, color: color)
    }

    /// そのページの候補を全部採用して、帯の付箋を返す。
    mutating func acceptAll(on pageID: String, color: Int = MarkerPalette.defaultColor) -> [MarkerSticker] {
        let list = byPage.removeValue(forKey: pageID) ?? []
        return list.map { MarkerSuggestions.band(for: $0.rect, color: color) }
    }
}
