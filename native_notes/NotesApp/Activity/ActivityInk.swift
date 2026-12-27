import Foundation

/// 線の並びの変わり方を、したことの数に直す（裏のキューで呼ぶ）。
enum ActivityInk {
    /// 変わる前と後の線を比べて、書いた・蛍光ペン・消した・動かした本数を返す。
    ///
    /// 部分消しは、残った線に前の id を1つ引き継ぎ、分かれた分に新しい id を付ける。分かれた分は「書いた」に数えない。
    static func changes(from before: [Stroke], to after: [Stroke]) -> [ActivityKind: Int] {
        // ふつうは最後に1本足しただけなので、前と後ろのそろっている所を飛ばす（同じ線は中の配列を共有しているので、比べるのは安い）。
        var head = 0
        while head < before.count, head < after.count, before[head] == after[head] { head += 1 }
        var oldEnd = before.count, newEnd = after.count
        while oldEnd > head, newEnd > head, before[oldEnd - 1] == after[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }
        if oldEnd == head { return counted(after[head..<newEnd]) }

        let old = Dictionary(before[head..<oldEnd].map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let new = Dictionary(after[head..<newEnd].map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let added = after[head..<newEnd].filter { old[$0.id] == nil }
        let removed = old.values.filter { new[$0.id] == nil }
        var cut = 0, moved = 0
        for (id, stroke) in new {
            guard let was = old[id], was != stroke else { continue }
            if stroke.points.count < was.points.count { cut += 1 } else { moved += 1 }
        }
        var out: [ActivityKind: Int] = [:]
        if cut > 0 {
            out[.erase] = cut + removed.count
        } else if !removed.isEmpty, !added.isEmpty {
            // id が付け直された: 点が減っていれば部分消し、そうでなければ形や場所を変えた。
            let was = removed.reduce(0) { $0 + $1.points.count }, now = added.reduce(0) { $0 + $1.points.count }
            if now < was { out[.erase] = removed.count } else { moved += removed.count }
        } else if !removed.isEmpty {
            out[.erase] = removed.count
        } else {
            out = counted(added[...])
        }
        if moved > 0 { out[.move] = moved }
        return out
    }

    private static func counted(_ strokes: ArraySlice<Stroke>) -> [ActivityKind: Int] {
        var out: [ActivityKind: Int] = [:]
        for stroke in strokes { out[stroke.isMarker ? .marker : .write, default: 0] += 1 }
        return out
    }
}

/// 線の id から分かる、書いた時刻。
///
/// 線の id は、書き終わった時に `NoteID.make()`（時刻のマイクロ秒の36進数＋乱数。今のアプリの newId() も同じ）で付く。
/// だから、記録（ActivityLog）を始める前に書いたページや、ほかの端末で書いて届いたページも、いつ書いたかが分かる。
/// 分かるのは「残っている線を書いた時刻」だけ（消した線・見ただけのページ・カードなどは分からない）。
enum InkClock {
    /// id の頭の10桁（マイクロ秒の36進数。1973〜2085年は10桁）。
    private static let digits = 10

    static func date(ofID id: String) -> Date? {
        var micros: UInt64 = 0
        var count = 0
        for byte in id.utf8 {
            let digit: UInt64
            switch byte {
            case 0x30...0x39: digit = UInt64(byte - 0x30)
            case 0x61...0x7A: digit = UInt64(byte - 0x61 + 10)
            default: return nil // 命令の id（c-2026…）など
            }
            if count < digits { micros = micros * 36 + digit }
            count += 1
        }
        // 後ろの乱数は1〜4桁。
        guard count > digits, count <= digits + 4 else { return nil }
        return Date(timeIntervalSince1970: Double(micros) / 1_000_000)
    }

    /// これより短い間隔で続く id は、まとめて付いたもの。
    static let burstGap: TimeInterval = 0.005
    /// 一度に付いた数がこれを超えたら、本人が書いた線とみなさない（ページの複製・取り込み・解説の書き込み）。
    static let maxBurst = 4

    /// 解説の書き込みなど、機械が作った線（筆圧がどの点も 0.5 で、点ごとの傾き・時刻が無い）。
    static func looksGenerated(_ stroke: Stroke) -> Bool {
        guard stroke.pointDetail == nil, stroke.shape == nil, let pressures = stroke.pressures, pressures.count > 1 else { return false }
        return pressures.allSatisfy { $0 == 0.5 }
    }

    /// その間に本人が書いた線の残っているページを、記録と同じ形で返す。
    static func entries(in documents: [StudyDocument], from: Date, to: Date) -> [ActivityEntry] {
        var out: [ActivityEntry] = []
        // 書けば更新日が進むので、それより前に変わらなくなったノートは見なくてよい。
        for document in documents where document.updatedAt >= from {
            for (index, page) in document.pages.enumerated() {
                var hits: [(at: Date, marker: Bool)] = []
                for stroke in page.strokes {
                    guard let at = date(ofID: stroke.id), at >= from, at < to, !looksGenerated(stroke) else { continue }
                    hits.append((at, stroke.isMarker))
                }
                guard !hits.isEmpty else { continue }
                hits.sort { $0.at < $1.at }
                var entry: ActivityEntry?
                var first = 0
                for i in hits.indices {
                    if i + 1 < hits.count, hits[i + 1].at.timeIntervalSince(hits[i].at) < burstGap { continue }
                    let group = hits[first...i]
                    first = i + 1
                    guard group.count <= maxBurst else { continue }
                    let markers = group.filter(\.marker).count
                    let one = ActivityEntry(
                        start: group.first!.at, end: group.last!.at, note: document.id, title: document.title, page: page.id,
                        number: index + 1, counts: [.write: group.count - markers, .marker: markers].filter { $0.value > 0 })
                    // 間が空いたら、記録と同じく行を分ける。
                    if let current = entry, one.start.timeIntervalSince(current.end) > ActivityLog.mergeGap {
                        out.append(current)
                        entry = one
                    } else if entry != nil {
                        entry?.absorb(one)
                    } else {
                        entry = one
                    }
                }
                if let entry { out.append(entry) }
            }
        }
        return out
    }
}
