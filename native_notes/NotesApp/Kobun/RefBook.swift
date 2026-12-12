import CoreGraphics
import Foundation

// 参考書のページを、本のページ番号で選んで貼るための仕組み（今のアプリの lib/data/ref_book.dart と同じ）。
// 参考書は「PDF を取り込んだノート」。ページ番号を文字認識で読み、本のページ ↔ PDF のページの対応表をつくる。
// 保存の形（kv `refBooks` = {"books": [...], "updated": "..."}）も今のアプリと同じ。

/// ページが見開き（本の2ページぶん）かどうか。横長なら見開きとみなす。
func refBookPageIsSpread(width: Double, height: Double) -> Bool {
    height > 0 && width / height > 1.1
}

/// 文字認識した1行（位置は0〜1、上と左が0）。
struct RefBookOCRBox: Equatable, Sendable {
    var text: String
    var left: Double
    var top: Double
    var width: Double
    var height: Double

    var centerX: Double { left + width / 2 }
    var centerY: Double { top + height / 2 }
}

/// 1ページ（PDF の1ページ）から読み取った、印刷のページ番号。
struct RefBookPrintedNumbers: Equatable, Sendable {
    var left: Int?
    var right: Int?
    /// 見開きでないページの番号。
    var whole: Int?

    init(left: Int? = nil, right: Int? = nil, whole: Int? = nil) {
        self.left = left
        self.right = right
        self.whole = whole
    }
}

enum RefBookPageNumbers {
    /// 「12」「- 12 -」「１２」のような、数字だけの行をページ番号として読む（1〜9999）。
    static func parse(_ raw: String) -> Int? {
        var half = ""
        for u in raw.unicodeScalars {
            if u.value >= 0xFF10 && u.value <= 0xFF19, let d = Unicode.Scalar(u.value - 0xFF10 + 0x30) {
                half.unicodeScalars.append(d)
            } else {
                half.unicodeScalars.append(u)
            }
        }
        let decoration = CharacterSet(charactersIn: "-–—‐ー・").union(.whitespaces)
        let core = half.trimmingCharacters(in: decoration)
        guard (1...4).contains(core.count), core.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(core) else { return nil }
        return n >= 1 ? n : nil
    }

    /// ページの上下の端に近い、単独の数字を、印刷されたページ番号として拾う。
    /// 見開きなら、`split`（0〜1）の左右それぞれの半分から1つずつ。
    static func detect(_ boxes: [RefBookOCRBox], spread: Bool, split: Double = 0.5) -> RefBookPrintedNumbers {
        func best(_ list: [RefBookOCRBox]) -> Int? {
            var value: Int?
            var bestEdge = 2.0
            for b in list {
                guard let n = parse(b.text) else { continue }
                let y = b.centerY
                let edge = y < 0.5 ? y : 1 - y
                if edge > 0.12 { continue }
                if edge < bestEdge {
                    bestEdge = edge
                    value = n
                }
            }
            return value
        }
        if !spread { return RefBookPrintedNumbers(whole: best(boxes)) }
        return RefBookPrintedNumbers(
            left: best(boxes.filter { $0.centerX < split }),
            right: best(boxes.filter { $0.centerX >= split })
        )
    }
}

/// 本のページが載っているところ: PDF のページ（1から）と、見開きのどちら側か。
struct RefBookLocation: Hashable, Sendable, CustomStringConvertible {
    static let whole = 0
    static let left = 1
    static let right = 2

    var pdfPage: Int
    /// 0 = ページ全体、1 = 見開きの左、2 = 見開きの右。
    var side: Int

    init(_ pdfPage: Int, _ side: Int) {
        self.pdfPage = pdfPage
        self.side = side
    }

    var description: String { "p\(pdfPage)/\(side)" }

    static func sideLabel(_ side: Int) -> String {
        switch side {
        case Self.left: "左"
        case Self.right: "右"
        default: "全体"
        }
    }
}

/// 読む順に並べた、すべての「半ページ」。見開きは左右2つ（右開きの本は右→左）、そうでなければ1つ。
func refBookHalfSequence(_ spreads: [Bool], rtl: Bool = false) -> [RefBookLocation] {
    var out: [RefBookLocation] = []
    for (i, spread) in spreads.enumerated() {
        if spread {
            if rtl {
                out.append(RefBookLocation(i + 1, RefBookLocation.right))
                out.append(RefBookLocation(i + 1, RefBookLocation.left))
            } else {
                out.append(RefBookLocation(i + 1, RefBookLocation.left))
                out.append(RefBookLocation(i + 1, RefBookLocation.right))
            }
        } else {
            out.append(RefBookLocation(i + 1, RefBookLocation.whole))
        }
    }
    return out
}

/// 対応表の1行: 本の bookPage ページは、PDF の pdfPage ページ目の side。
/// JSON では [本のページ, PDFのページ, 側, 印]（印は 1=推定 | 2=手で直した）。
struct RefBookEntry: Equatable, Sendable {
    var bookPage: Int
    var pdfPage: Int
    var side: Int
    /// 読み取れなかったので、前後から推定したもの。
    var estimated = false
    /// 手で直したもの（読み取りより優先する）。
    var manual = false

    var location: RefBookLocation { RefBookLocation(pdfPage, side) }

    init(_ bookPage: Int, _ pdfPage: Int, _ side: Int, estimated: Bool = false, manual: Bool = false) {
        self.bookPage = bookPage
        self.pdfPage = pdfPage
        self.side = side
        self.estimated = estimated
        self.manual = manual
    }

    init?(list: [Any]) {
        guard list.count >= 3, let b = RefBookJSON.int(list[0]), let p = RefBookJSON.int(list[1]), let s = RefBookJSON.int(list[2]) else { return nil }
        let flags = list.count > 3 ? (RefBookJSON.int(list[3]) ?? 0) : 0
        self.init(b, p, s, estimated: flags & 1 != 0, manual: flags & 2 != 0)
    }

    var list: [Any] { [bookPage, pdfPage, side, (estimated ? 1 : 0) | (manual ? 2 : 0)] }
}

/// PDF の1ページを読んだ結果（対応表づくりの入力）。
struct RefBookPageRead: Equatable, Sendable {
    var pdfPage: Int
    var spread: Bool
    var numbers: RefBookPrintedNumbers
}

enum RefBookTable {
    /// 読み取った番号から対応表をつくる。
    /// - 読めなかった半ページは、前後の読めたページから、1ずつ増やして（減らして）推定する。
    /// - 番号が飛んでいるところ（抜けたページ）は、そのまま「なし」にする。
    /// - 見開きの左右の番号の大小で、右開きの本か（rtl）も決める。
    static func build(_ reads: [RefBookPageRead]) -> (entries: [RefBookEntry], rtl: Bool) {
        var ltrVotes = 0, rtlVotes = 0
        for r in reads {
            guard r.spread, let l = r.numbers.left, let rr = r.numbers.right else { continue }
            if l > rr { rtlVotes += 1 } else if l < rr { ltrVotes += 1 }
        }
        let rtl = rtlVotes > ltrVotes

        var slots: [(at: RefBookLocation, value: Int?)] = []
        for r in reads {
            let sides = r.spread
                ? (rtl ? [RefBookLocation.right, RefBookLocation.left] : [RefBookLocation.left, RefBookLocation.right])
                : [RefBookLocation.whole]
            for s in sides {
                let v: Int? = switch s {
                case RefBookLocation.left: r.numbers.left
                case RefBookLocation.right: r.numbers.right
                default: r.numbers.whole
                }
                slots.append((RefBookLocation(r.pdfPage, s), v))
            }
        }

        var values = slots.map(\.value)
        var estimated = [Bool](repeating: false, count: slots.count)
        var i = 0
        while i < slots.count {
            if values[i] != nil {
                i += 1
                continue
            }
            var j = i
            while j < slots.count && values[j] == nil { j += 1 }
            let run = j - i
            let prev = i > 0 ? values[i - 1] : nil
            let next = j < slots.count ? values[j] : nil
            var start: Int?
            if let prev, let next {
                // 間に入る番号の数が、読めなかった半ページの数に足りるときだけ、前から数える。
                if prev + run < next { start = prev + 1 }
            } else if let prev {
                start = prev + 1
            } else if let next, next - run >= 1 {
                start = next - run
            }
            if let start {
                for k in 0..<run {
                    values[i + k] = start + k
                    estimated[i + k] = true
                }
            }
            i = j
        }

        var entries: [RefBookEntry] = []
        for k in slots.indices {
            if let v = values[k] {
                entries.append(RefBookEntry(v, slots[k].at.pdfPage, slots[k].at.side, estimated: estimated[k]))
            }
        }
        return (entries, rtl)
    }
}

/// 予備の対応: 本の bookPage ページ = PDF の pdfPage ページ目の side。
/// 読み取りがうまくいかない本のために、手で1組入れる（以降は、そこから半ページずつ数える）。
struct RefBookAnchor: Equatable, Sendable {
    var bookPage: Int
    var pdfPage: Int
    var side: Int = 0

    init(_ bookPage: Int, _ pdfPage: Int, _ side: Int = 0) {
        self.bookPage = bookPage
        self.pdfPage = pdfPage
        self.side = side
    }

    init(map: [String: Any]) {
        self.init(RefBookJSON.int(map["book"]) ?? 1, RefBookJSON.int(map["pdf"]) ?? 1, RefBookJSON.int(map["side"]) ?? 0)
    }

    var map: [String: Any] {
        var m: [String: Any] = ["book": bookPage, "pdf": pdfPage]
        if side != 0 { m["side"] = side }
        return m
    }
}

/// 登録した参考書1冊。noteId は、PDF を取り込んだノート。
struct RefBook: Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var noteId: String
    /// 見開きの左右を分ける位置（ページの左から何%か）。
    var splitPercent: Double = 50
    /// 右開き（縦書き）の本か。見開きでは右のページが先。
    var rtl = false
    /// ページ番号の読み取りでつくった対応表と、手で直した行。
    var entries: [RefBookEntry] = []
    /// 予備の対応（読み取りがうまくいかない本用）。
    var anchors: [RefBookAnchor] = []

    var split: Double { splitPercent / 100 }
    var hasTable: Bool { entries.contains { !$0.manual } }

    init(id: String, name: String, noteId: String, splitPercent: Double = 50, rtl: Bool = false, entries: [RefBookEntry] = [], anchors: [RefBookAnchor] = []) {
        self.id = id
        self.name = name
        self.noteId = noteId
        self.splitPercent = splitPercent
        self.rtl = rtl
        self.entries = entries
        self.anchors = anchors
    }

    init(map m: [String: Any]) {
        id = m["id"] as? String ?? ""
        name = m["name"] as? String ?? ""
        noteId = m["noteId"] as? String ?? ""
        splitPercent = RefBookJSON.double(m["split"]) ?? 50
        // 今のアプリと同じく、true のときだけ右開き（1 などの数は右開きにしない）。
        rtl = RefBookJSON.isTrue(m["rtl"])
        entries = (m["entries"] as? [Any] ?? []).compactMap { ($0 as? [Any]).flatMap(RefBookEntry.init(list:)) }
        anchors = (m["anchors"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).map(RefBookAnchor.init(map:)) }
    }

    var map: [String: Any] {
        var m: [String: Any] = [
            "id": id,
            "name": name,
            "noteId": noteId,
            "split": splitPercent,
            "entries": entries.map(\.list),
            "anchors": anchors.map(\.map),
        ]
        if rtl { m["rtl"] = true }
        return m
    }

    private var autoEntries: [RefBookEntry] { entries.filter { !$0.manual } }

    /// 本の bookPage ページがある場所。手で直した行、読み取りの対応表、予備の対応の順に使う。
    /// 無ければ nil（抜けているページ・PDF にないページ）。spreads は PDF の各ページが見開きか。
    func locate(_ bookPage: Int, spreads: [Bool]) -> RefBookLocation? {
        if let e = entries.first(where: { $0.manual && $0.bookPage == bookPage }) {
            return inRange(e.location, spreads)
        }
        let auto = autoEntries
        if let e = auto.first(where: { $0.bookPage == bookPage }) {
            return inRange(e.location, spreads)
        }
        if let lo = auto.map(\.bookPage).min(), let hi = auto.map(\.bookPage).max(), bookPage >= lo && bookPage <= hi {
            // 表の範囲の中で見つからない = 抜けているページ。
            return nil
        }
        return fromAnchors(bookPage, spreads: spreads)
    }

    /// 本の bookPage ページは、対応表の範囲の中で抜けているページか。
    func isGap(_ bookPage: Int, spreads: [Bool]) -> Bool {
        if entries.contains(where: { $0.bookPage == bookPage && $0.manual }) { return false }
        let auto = autoEntries
        guard !auto.isEmpty, !auto.contains(where: { $0.bookPage == bookPage }),
              let lo = auto.map(\.bookPage).min(), let hi = auto.map(\.bookPage).max()
        else { return false }
        return bookPage >= lo && bookPage <= hi
    }

    private func inRange(_ l: RefBookLocation, _ spreads: [Bool]) -> RefBookLocation? {
        l.pdfPage >= 1 && l.pdfPage <= spreads.count ? l : nil
    }

    private func fromAnchors(_ bookPage: Int, spreads: [Bool]) -> RefBookLocation? {
        guard !anchors.isEmpty else { return nil }
        let seq = refBookHalfSequence(spreads, rtl: rtl)
        let sorted = anchors.sorted { $0.bookPage < $1.bookPage }
        var use = sorted[0]
        for a in sorted where a.bookPage <= bookPage { use = a }
        guard let start = seq.firstIndex(where: { $0.pdfPage == use.pdfPage && (use.side == 0 || $0.side == use.side) }) else { return nil }
        let index = start + (bookPage - use.bookPage)
        return index >= 0 && index < seq.count ? seq[index] : nil
    }

    /// from から半ページ delta 動かした場所（範囲の外は nil）。
    func shifted(_ from: RefBookLocation, by delta: Int, spreads: [Bool]) -> RefBookLocation? {
        let seq = refBookHalfSequence(spreads, rtl: rtl)
        guard let i = seq.firstIndex(of: from) else { return nil }
        let k = i + delta
        return k >= 0 && k < seq.count ? seq[k] : nil
    }

    /// 本の bookPage ページを at に直した対応表（手で直した行を置き換える）。
    func withManual(_ bookPage: Int, at: RefBookLocation) -> [RefBookEntry] {
        var list = entries.filter { !($0.manual && $0.bookPage == bookPage) }
        list.append(RefBookEntry(bookPage, at.pdfPage, at.side, manual: true))
        return Self.sortedByPage(list)
    }

    /// 本のページ順（同じページは元の順のまま）。
    static func sortedByPage(_ list: [RefBookEntry]) -> [RefBookEntry] {
        list.enumerated().sorted { a, b in
            a.element.bookPage != b.element.bookPage ? a.element.bookPage < b.element.bookPage : a.offset < b.offset
        }.map(\.element)
    }

    /// 対応表の画面に出す行（手で直した行を優先して、本のページごとに1行）。
    var tableRows: [RefBookEntry] {
        var byPage: [Int: RefBookEntry] = [:]
        for e in entries {
            if let cur = byPage[e.bookPage], cur.manual || !e.manual { continue }
            byPage[e.bookPage] = e
        }
        return byPage.values.sorted { $0.bookPage < $1.bookPage }
    }

    static func == (a: RefBook, b: RefBook) -> Bool {
        a.id == b.id && a.name == b.name && a.noteId == b.noteId && a.splitPercent == b.splitPercent
            && a.rtl == b.rtl && a.entries == b.entries && a.anchors == b.anchors
    }

    /// 新しい id（Dart の microsecondsSinceEpoch の36進数と同じ形）。
    static func newId() -> String {
        String(UInt64(Date().timeIntervalSince1970 * 1_000_000), radix: 36)
    }
}

/// JSON（JSONSerialization の値）の数の読み方。
enum RefBookJSON {
    static func int(_ v: Any?) -> Int? {
        if let n = v as? Int { return n }
        if let n = v as? Double { return Int(n) }
        if let n = v as? NSNumber { return n.intValue }
        return nil
    }

    static func double(_ v: Any?) -> Double? {
        if let n = v as? Double { return n }
        if let n = v as? Int { return Double(n) }
        if let n = v as? NSNumber { return n.doubleValue }
        return nil
    }

    /// Dart の `v == true`（真偽の true だけ。数の 1 は false）。
    static func isTrue(_ v: Any?) -> Bool {
        guard let n = v as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID() && n.boolValue
    }

    /// 同期の JSON の値 → UserDefaults・JSONSerialization の値（整数の数は Int にする）。null は NSNull。
    static func foundation(_ v: JSONValue) -> Any {
        switch v {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n):
            if n.isFinite, n == n.rounded(), abs(n) < 9e15 { return Int(n) }
            return n
        case .string(let s): return s
        case .array(let a): return a.map { foundation($0) }
        case .object(let o): return o.mapValues { foundation($0) }
        }
    }

    /// UserDefaults・JSONSerialization の値 → 同期の JSON の値。読めない値は null。
    static func json(_ v: Any) -> JSONValue {
        if let s = v as? String { return .string(s) }
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        }
        if let a = v as? [Any] { return .array(a.map { json($0) }) }
        if let o = v as? [String: Any] { return .object(o.mapValues { json($0) }) }
        return .null
    }
}
