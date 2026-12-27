import Foundation

// 作ってもらった声（1つの文の WAV）と、文の中の位置を合わせる。
//
// 声と一緒に「この語は何秒」は届かないので、音から測る: 黙っている所（句読点の間）を見つけて文の区切りと合わせ、
// 区切りと区切りの間は、読むのにかかる長さの割合で分ける。

/// 文1つ分の声。
struct ExplainClip: Sendable, Equatable {
    /// 音の全体（WAV）。
    var data: Data
    /// 長さ（秒）。
    var duration: Double
    /// 時刻と、そこまでに話し終えた位置（UTF-16）。時刻も位置も、だんだん大きくなる。
    var marks: [Mark]

    struct Mark: Sendable, Equatable {
        var time: Double
        var offset: Int
    }

    init?(wav data: Data, text: String) {
        guard let sound = ExplainWave(data), sound.duration > 0.05 else { return nil }
        self.data = data
        duration = sound.duration
        marks = ExplainAlign.marks(text: text, spans: sound.voicedSpans())
    }

    /// 始めから `time` 秒の時に、文のどこまで来たか。
    func offset(at time: Double) -> Int {
        var low = 0, high = marks.count
        while low < high {
            let mid = (low + high) / 2
            if marks[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? marks[low - 1].offset : 0
    }
}

/// WAV（16ビット）の中身。
struct ExplainWave {
    let rate: Double
    /// 10ミリ秒ごとの大きさ。
    let levels: [Double]
    let duration: Double

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        func u32(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24 }
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func tag(_ i: Int) -> String { String(decoding: bytes[i..<(i + 4)], as: UTF8.self) }
        guard bytes.count > 44, tag(0) == "RIFF", tag(8) == "WAVE" else { return nil }
        var at = 12, channels = 0, rate = 0
        var body: Range<Int>?
        while at + 8 <= bytes.count, body == nil {
            let size = u32(at + 4), start = at + 8
            switch tag(at) {
            case "fmt ":
                guard start + 16 <= bytes.count, [1, 0xFFFE].contains(u16(start)), u16(start + 14) == 16 else { return nil }
                channels = u16(start + 2)
                rate = u32(start + 4)
            case "data":
                // 長さが書かれていない（0 や、大きすぎる数の）WAV は、終わりまでを音とみる。
                body = start..<(size > 0 && size <= bytes.count - start ? start + size : bytes.count)
            default: break
            }
            // 次のかたまりは偶数の位置から。
            at = start + size + size % 2
        }
        guard let body, (1...2).contains(channels), (8000...96000).contains(rate) else { return nil }
        let frame = channels * 2, count = body.count / frame
        let window = max(1, rate / 100)
        var levels: [Double] = []
        levels.reserveCapacity(count / window + 1)
        var i = 0
        while i < count {
            let end = min(i + window, count)
            var sum = 0.0
            for f in i..<end {
                let v = Double(Int16(truncatingIfNeeded: u16(body.lowerBound + f * frame)))
                sum += v * v
            }
            levels.append((sum / Double(end - i)).squareRoot())
            i = end
        }
        self.rate = Double(rate)
        self.levels = levels
        duration = Double(count) / Double(rate)
    }

    /// 声の出ている区間（秒）。`gap` 秒より短い切れ目（「っ」など）は、つながっているとみる。
    func voicedSpans(gap: Double = 0.12) -> [ClosedRange<Double>] {
        // ふつうの声の大きさ（上から1割の所）に比べて、とても小さければ黙っている。
        let loud = levels.sorted(by: >)
        guard !loud.isEmpty else { return [] }
        let limit = max(loud[loud.count / 10] * 0.05, 30)
        var out: [ClosedRange<Double>] = []
        for (i, level) in levels.enumerated() where level > limit {
            let start = Double(i) / 100, end = min(Double(i + 1) / 100, duration)
            if let last = out.last, start - last.upperBound < gap {
                out[out.count - 1] = last.lowerBound...max(end, last.upperBound)
            } else {
                out.append(start...max(start, end))
            }
        }
        return out
    }
}

enum ExplainAlign {
    /// 1文字を読む長さの割合（かな1つを1とする）。0 は、声にならない記号。
    static func weight(_ character: Character) -> Double {
        guard let v = character.unicodeScalars.first?.value else { return 0 }
        switch v {
        case 0x3041, 0x3043, 0x3045, 0x3047, 0x3049, 0x3083, 0x3085, 0x3087, 0x308E,
             0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9, 0x30E3, 0x30E5, 0x30E7, 0x30EE:
            return 0.15
        case 0x3041...0x3096, 0x30A1...0x30FA, 0x30FC: return 1
        case 0x3400...0x9FFF, 0x3005: return 1.8
        default: break
        }
        if character.isNumber { return 2 }
        if character.isLetter { return 0.55 }
        return character == " " ? 0.1 : 0
    }

    /// ここで声が切れやすい（句読点）。
    static func breaks(_ character: Character) -> Bool { "。、．，.,!?！？：:；;…」）)\n".contains(character) }

    /// `spans` は声の出ている区間。文の区切りを、声の切れ目に合わせる。
    static func marks(text: String, spans: [ClosedRange<Double>]) -> [ExplainClip.Mark] {
        guard let first = spans.first, let last = spans.last else { return [] }
        // 文字ごとの、始まりの重さ（ここまでに読んだ量）。
        var letters: [(start: Double, end: Double, offset: Int)] = []
        var stops: [Double] = []
        var total = 0.0, offset = 0, pending = false
        for character in text {
            let w = weight(character)
            if w > 0, character != " ", pending, total > 0 { stops.append(total); pending = false }
            if w > 0 { letters.append((total, total + w, offset)) }
            if breaks(character) { pending = true }
            total += w
            offset += character.utf16.count
        }
        guard total > 0 else { return [] }

        // 声だけをつないだ時間の上で、切れ目の位置を見る。
        let voiced = spans.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        guard voiced > 0 else { return [] }
        var gaps: [(at: Double, length: Double)] = []
        var run = 0.0
        for (a, b) in zip(spans, spans.dropFirst()) {
            run += a.upperBound - a.lowerBound
            gaps.append((run, b.lowerBound - a.upperBound))
        }
        let pairs = match(stops.map { $0 / total * voiced }, gaps, slack: max(1, voiced * 0.15))

        // 重さ → 声の時間（合わせた区切りの間は、割合で分ける）。
        var anchors: [(weight: Double, at: Double)] = [(0, 0)]
        anchors += pairs.map { (stops[$0.stop], gaps[$0.gap].at) }
        anchors.append((total, voiced))
        func voicedTime(_ w: Double) -> Double {
            let i = min(max((anchors.firstIndex { $0.weight > w } ?? anchors.count) - 1, 0), anchors.count - 2)
            let a = anchors[i], b = anchors[i + 1]
            guard b.weight > a.weight else { return a.at }
            return a.at + (b.at - a.at) * min((w - a.weight) / (b.weight - a.weight), 1)
        }
        // 声の時間 → 音の中の時刻。切れ目の上なら、次の声の始まり。
        func clock(_ v: Double) -> Double {
            var rest = v
            for span in spans {
                let length = span.upperBound - span.lowerBound
                if rest < length - 0.001 { return span.lowerBound + rest }
                rest -= length
            }
            return last.upperBound
        }
        var out = letters.map { ExplainClip.Mark(time: max(first.lowerBound, clock(voicedTime($0.start))), offset: $0.offset) }
        out.append(.init(time: last.upperBound, offset: text.utf16.count))
        return out
    }

    /// 文の区切り（声の時間での見こみ）と声の切れ目を、順番を変えずに組にする。遠いもの・相手のいないものは使わない。
    static func match(_ stops: [Double], _ gaps: [(at: Double, length: Double)], slack: Double) -> [(stop: Int, gap: Int)] {
        guard !stops.isEmpty, !gaps.isEmpty else { return [] }
        var best = Array(repeating: Array(repeating: 0.0, count: gaps.count + 1), count: stops.count + 1)
        func score(_ s: Int, _ g: Int) -> Double {
            let far = abs(stops[s] - gaps[g].at)
            // 近いほど、長く黙るほど、区切りらしい。
            return far > slack ? -1 : (1 - far / slack) + min(gaps[g].length, 0.6)
        }
        for s in stride(from: stops.count - 1, through: 0, by: -1) {
            for g in stride(from: gaps.count - 1, through: 0, by: -1) {
                let hit = score(s, g)
                best[s][g] = max(best[s + 1][g], best[s][g + 1], hit > 0 ? hit + best[s + 1][g + 1] : 0)
            }
        }
        var out: [(stop: Int, gap: Int)] = []
        var s = 0, g = 0
        while s < stops.count, g < gaps.count {
            let hit = score(s, g)
            if hit > 0, best[s][g] == hit + best[s + 1][g + 1] {
                out.append((s, g))
                s += 1
                g += 1
            } else if best[s][g] == best[s + 1][g] {
                s += 1
            } else {
                g += 1
            }
        }
        return out
    }
}
