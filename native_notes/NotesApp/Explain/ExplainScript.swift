import CoreGraphics
import Foundation

// Duet の「ノートの上での解説」の台本（命令 explain_play の中身）。
//
// 1つの命令に、解説1区切り分（話す文と、その間のカーソル・線・文字）をまとめて入れる。通信は最初の1回だけで、
// あとはこの端末が声と動きを合わせて再生するので、サーバーとの行き来の遅れが途中に出ない。
//
// - 場所は page_image の絵に対する割合（0〜1）か、ページの中の文字（find）で指す。find は端末で読み取った文字の
//   位置に合わせるので、AI が絵から目で測った割合より正確に当たる。両方書けば、割合に近い所の文字を選ぶ。
// - ここは形の確かめと時間の見積もりだけ（画面・声は使わない）。

/// 指す場所（まだページの座標に直していない）。
struct ExplainTarget: Equatable, Sendable {
    /// ページの中の文字。
    var find: String?
    /// find が何番目か（1から）。無ければ box・at に近いもの、それも無ければ最初。
    var nth: Int?
    /// 枠（割合）。at だけなら大きさ0。
    var box: CGRect?

    var isEmpty: Bool { find == nil && box == nil }
}

/// 解説の色（名前で受け取る）。
enum ExplainColor: String, CaseIterable, Sendable {
    case purple, red, blue, green, orange, black

    var argb: Int {
        switch self {
        case .purple: 0xFF89_44D6
        case .red: 0xFFE0_3131
        case .blue: 0xFF1C_6FE0
        case .green: 0xFF1E_8E4A
        case .orange: 0xFFE0_7000
        case .black: 0xFF00_0000
        }
    }

    /// 蛍光ペンの色。黒は薄くすると灰色に見えるので、オレンジにする。
    var bandARGB: Int { self == .black ? ExplainColor.orange.argb : argb }
}

/// 線の太さ（丸・枠・下線・線・矢印と、書く字）。細いは、指定の無い時と同じ。
enum ExplainWidth: String, CaseIterable, Sendable {
    case thin, thick

    /// 線の太さ（ページの幅に対する割合）。
    var ratio: Double {
        switch self {
        case .thin: 0.0024
        case .thick: 0.0054
        }
    }

    /// 書く字の線の太さの上限（字の大きさに対する割合）。これより太いと、画の多い字がつぶれる。
    var letterRatio: Double {
        switch self {
        case .thin: 0.08
        case .thick: 0.1
        }
    }
}

enum ExplainTextSize: String, CaseIterable, Sendable {
    case small, medium, large
    /// 文字の大きさ（ページの幅に対する割合）。
    var ratio: Double {
        switch self {
        case .small: 0.016
        case .medium: 0.022
        case .large: 0.03
        }
    }
}

/// 動き1つの種類。
enum ExplainVerb: String, CaseIterable, Sendable {
    /// カーソルを動かす。
    case move
    /// 丸で囲む・四角で囲む・下線・蛍光の帯。
    case circle, box, underline, highlight
    /// 線・矢印（points）。
    case line, arrow
    /// 文字を書く。
    case write
    /// 待つ（seconds）。
    case wait

    /// ノートに線を書く動きか。
    var draws: Bool { self != .move && self != .wait }

    var needsTarget: Bool {
        switch self {
        case .move, .circle, .box, .underline, .highlight: true
        default: false
        }
    }
}

/// 台本の動き1つ。
struct ExplainAction: Equatable, Sendable {
    var verb: ExplainVerb
    var target = ExplainTarget()
    /// line・arrow の点（割合）。
    var points: [CGPoint] = []
    /// write の文字。
    var text = ""
    /// 字の形（true なら手書き風の書体、false なら活字の書体。どちらもペンの線で書く）。
    var handwritten = true
    var size = ExplainTextSize.medium
    var color = ExplainColor.purple
    var width = ExplainWidth.thin
    var seconds: Double = 0
    /// 話す文のこの語まで来たら始める。
    var on: String?
}

/// 台本の1手順（話す文と、その間の動き）。
struct ExplainStep: Equatable, Sendable {
    var say = ""
    var actions: [ExplainAction] = []
    /// 話し終わり・動き終わりのあとの間（秒）。
    var pause: Double = 0.3
}

enum ExplainScript {
    static let maxSteps = 30
    static let maxActions = 12
    static let maxSay = 300
    static let maxText = 60
    static let maxPoints = 60

    /// 命令の steps を読む。だめなら、どの手順のどこが違うかを日本語1行で。
    static func parse(_ json: SecretaryJSON?) throws -> [ExplainStep] {
        guard let items = json?.array, !items.isEmpty else { throw SecretaryActionError("steps が空です") }
        if items.count > maxSteps { throw SecretaryActionError("手順は \(maxSteps) 個までです（\(items.count) 個ありました）") }
        return try items.enumerated().map { i, item in try step(item, place: "手順\(i + 1)") }
    }

    private static func step(_ json: SecretaryJSON, place: String) throws -> ExplainStep {
        guard let o = json.object else { throw SecretaryActionError("\(place): {say, do} の形にしてください") }
        var step = ExplainStep()
        step.say = o["say"]?.trimmedString ?? ""
        if step.say.count > maxSay { throw SecretaryActionError("\(place): say は \(maxSay) 字までです") }
        if let pause = o["pause"]?.number { step.pause = min(max(pause, 0), 10) }
        if let value = o["do"], !value.isNull {
            guard let items = value.array else { throw SecretaryActionError("\(place): do は動きの一覧にしてください") }
            if items.count > maxActions { throw SecretaryActionError("\(place): 動きは \(maxActions) 個までです") }
            step.actions = try items.enumerated().map { i, item in try action(item, place: "\(place)の動き\(i + 1)") }
        }
        if step.say.isEmpty, step.actions.isEmpty { throw SecretaryActionError("\(place): say も do もありません") }
        return step
    }

    private static func action(_ json: SecretaryJSON, place: String) throws -> ExplainAction {
        guard let o = json.object, let name = o["type"]?.string, let verb = ExplainVerb(rawValue: name) else {
            if json.object?["type"]?.string == "clear" {
                throw SecretaryActionError("\(place): clear はありません（書いた線はノートに残ります。まとめて消す時は explain_control の undo）")
            }
            let names = ExplainVerb.allCases.map(\.rawValue).joined(separator: " / ")
            throw SecretaryActionError("\(place): type は \(names) のどれかにしてください")
        }
        var action = ExplainAction(verb: verb)
        action.target = try target(o, place: place)
        if let on = o["on"]?.trimmedString, !on.isEmpty { action.on = on }
        if let color = o["color"]?.string {
            guard let c = ExplainColor(rawValue: color) else {
                throw SecretaryActionError("\(place): color は \(ExplainColor.allCases.map(\.rawValue).joined(separator: " / ")) のどれかにしてください")
            }
            action.color = c
        }
        if let width = o["width"], !width.isNull {
            guard let w = width.string.flatMap(ExplainWidth.init(rawValue:)) else {
                throw SecretaryActionError("\(place): width は \(ExplainWidth.allCases.map(\.rawValue).joined(separator: " / ")) のどちらかにしてください")
            }
            action.width = w
        }
        if verb.needsTarget, action.target.isEmpty {
            throw SecretaryActionError("\(place): 場所（find か box か at）が必要です")
        }
        switch verb {
        case .line, .arrow:
            action.points = try (o["points"]?.array ?? []).map { try point($0, place: "\(place)の points") }
            if action.points.count < 2 || action.points.count > maxPoints {
                throw SecretaryActionError("\(place): points は 2〜\(maxPoints) 点にしてください")
            }
        case .write:
            action.text = o["text"]?.trimmedString ?? ""
            if action.text.isEmpty { throw SecretaryActionError("\(place): 書く文字（text）が空です") }
            if action.text.count > maxText { throw SecretaryActionError("\(place): text は \(maxText) 字までです") }
            if action.target.isEmpty { throw SecretaryActionError("\(place): 書く場所（at か find）が必要です") }
            if let style = o["style"]?.string {
                guard ["hand", "print"].contains(style) else { throw SecretaryActionError("\(place): style は hand / print のどちらかにしてください") }
                action.handwritten = style == "hand"
            }
            if let size = o["size"]?.string {
                guard let s = ExplainTextSize(rawValue: size) else { throw SecretaryActionError("\(place): size は small / medium / large のどれかにしてください") }
                action.size = s
            }
        case .wait:
            action.seconds = min(max(o["seconds"]?.number ?? 1, 0), 10)
        default:
            break
        }
        return action
    }

    private static func target(_ o: SecretaryObject, place: String) throws -> ExplainTarget {
        var target = ExplainTarget()
        if let find = o["find"]?.trimmedString, !find.isEmpty { target.find = find }
        if let nth = o["nth"]?.integer {
            if nth < 1 { throw SecretaryActionError("\(place): nth は 1 からです") }
            target.nth = nth
        }
        if let value = o["box"], !value.isNull {
            guard let v = value.array?.compactMap(\.number), v.count == 4 else {
                throw SecretaryActionError("\(place): box は [左, 上, 幅, 高さ]（割合 0〜1）にしてください")
            }
            try check(v, place: "\(place)の box")
            target.box = CGRect(x: v[0], y: v[1], width: min(v[2], 1 - v[0]), height: min(v[3], 1 - v[1]))
        } else if let value = o["at"], !value.isNull {
            target.box = CGRect(origin: try point(value, place: "\(place)の at"), size: .zero)
        }
        return target
    }

    private static func point(_ json: SecretaryJSON, place: String) throws -> CGPoint {
        guard let v = json.array?.compactMap(\.number), v.count == 2 else {
            throw SecretaryActionError("\(place) は [横, 縦]（割合 0〜1）にしてください")
        }
        try check(v, place: place)
        return CGPoint(x: v[0], y: v[1])
    }

    private static func check(_ values: [Double], place: String) throws {
        for v in values where !(0...1).contains(v) {
            throw SecretaryActionError("\(place) は 0〜1 の割合にしてください（\(v) がありました）")
        }
    }
}

// MARK: - 話す長さの見積もり・言葉の分け方

enum ExplainSpeech {
    /// 話す文の、ある言葉の1続き（声の言葉を切り替えて読む）。offset は元の文の中の位置（UTF-16）。
    struct Run: Equatable, Sendable {
        var text: String
        var offset: Int
        var english: Bool
    }

    /// 1文字を話すのにかかるおよその時間（秒）。日本語は1秒に7字、英字は1秒に14字ほど。
    static func seconds(_ character: Character) -> Double {
        if character.isWhitespace { return 0.03 }
        if "。、．，.!?！？".contains(character) { return 0.3 }
        return character.isASCII ? 1.0 / 14 : 1.0 / 7
    }

    static func seconds(_ text: String) -> Double {
        text.isEmpty ? 0 : max(0.6, text.reduce(0) { $0 + seconds($1) })
    }

    /// 話し始めて elapsed 秒の時に、どこまで話したか（UTF-16 の位置）。声を出さない時の見積もり。
    static func offset(in text: String, elapsed: Double) -> Int {
        var time = 0.0, offset = 0
        for character in text {
            time += seconds(character)
            if time > elapsed { return offset }
            offset += character.utf16.count
        }
        return offset
    }

    /// 日本語の中の英語を、英語の声で読めるように分ける。空白・記号・数字は前の続きに入れる。
    /// 1文字だけの英字（「x の値」など）は、日本語の声のまま読む。
    static func runs(_ text: String) -> [Run] {
        let japanese = text.contains { isJapanese($0) }
        if !japanese {
            let hasLetters = text.contains { $0.isASCII && $0.isLetter }
            return text.isEmpty ? [] : [Run(text: text, offset: 0, english: hasLetters)]
        }
        var runs: [Run] = []
        var current = "", start = 0, english = false, offset = 0
        func close() {
            if !current.isEmpty { runs.append(Run(text: current, offset: start, english: english)) }
            current = ""
            start = offset
        }
        let characters = Array(text)
        for (i, character) in characters.enumerated() {
            var next = english
            if character.isASCII, character.isLetter {
                // 語の長さ（2文字以上で英語とみる）。
                var low = i, high = i
                while low > 0, characters[low - 1].isASCII, characters[low - 1].isLetter { low -= 1 }
                while high + 1 < characters.count, characters[high + 1].isASCII, characters[high + 1].isLetter { high += 1 }
                // 英語の続きの中の1文字（a・I）は英語のまま。
                next = high > low || english
            } else if isJapanese(character) {
                next = false
            }
            if next != english { close(); english = next }
            current.append(character)
            offset += character.utf16.count
        }
        close()
        return runs
    }

    static func isJapanese(_ character: Character) -> Bool {
        character.unicodeScalars.contains { s in
            (0x3040...0x30FF).contains(s.value) || (0x3400...0x9FFF).contains(s.value) || s.value == 0x3005
        }
    }
}
