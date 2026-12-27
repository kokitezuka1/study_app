import CoreGraphics
import Foundation

// 秘書の命令「ノートの上で解説する」（explain_play・explain_control・explain_state）。
//
// - 解説の書き込みは、画面に重ねて出すだけ。ノートのデータ・手書きは変えない（残すのは、本人が画面のボタンを押した時だけ）。
//   だから確認のカードは出さず、読むだけの命令と同じようにすぐ動く。端末ごとのものなので device の指定が要る。
// - 1つの命令に解説1区切り分をまとめて受け取り、この端末が声と動きを合わせて再生する（Explain/）。
//   命令はすぐに終わり、再生は後で進む。どこまで進んだかは explain_state で分かる。

/// 解説を映す所（アプリでは ExplainController。テストではにせのもの）。
@MainActor
protocol ExplainStage: AnyObject {
    var player: ExplainPlayer { get }
    /// 開いている編集画面に解説の面を用意する（用意できなければ false）。
    func prepare(noteID: String) -> Bool
    /// 声を出すか・話す速さを変える（nil なら今のまま）。
    func configure(aloud: Bool?, speed: Double?)
    /// 解説を終えて、カーソル・書き込み・操作の帯を片付ける。
    func close()
}

@MainActor
struct SecretaryExplainEnvironment {
    /// いま開いているノートとページ。
    var openPage: @MainActor () -> SecretaryOpenPage?
    var isLocked: @MainActor (String) -> Bool
    /// ページの中の、その文字がある所すべて（読む順・画像座標）。端末の中だけで読む。
    var find: @MainActor (StudyPage, [String]) async -> [String: [CGRect]]
    var stage: @MainActor () -> ExplainStage?
}

enum SecretaryExplainActions {
    /// 解説の命令は、その場で見るためのもの。アプリが閉じていて2分より遅れたら動かさない。
    static let staleAfter: TimeInterval = 120

    static var definitions: [SecretaryActionDefinition] {
        [
            SecretaryActionDefinition(
                name: "explain_play",
                description: "開いているページの上で解説する（端末が文を読み上げながら、カーソル・丸・下線・矢印・文字を出す）。"
                    + "解説1区切り分を steps にまとめて送る。書き込みは一時的で、ノートは変わらない",
                args: [
                    "steps": .array("手順の一覧。{say: 話す文, do: [動き], pause: 後の間（秒）}。"
                        + "動きは {type: move/circle/box/underline/highlight/line/arrow/write/wait/clear, "
                        + "find: ページの中の文字, nth: 何番目, box: [左,上,幅,高さ], at: [横,縦], points: [[横,縦],…], "
                        + "text: 書く文字, style: hand/print, size: small/medium/large, color: purple/red/blue/green/orange, "
                        + "seconds: 待つ秒, on: 話す文のこの語で始める}。場所は page_image の絵に対する割合 0〜1。"
                        + "find と box を両方書くと、box に近い所のその文字に合わせる", required: true),
                    "note": .string("ノートの id（省略なら今開いているノート。違うノートなら断る）"),
                    "page": .any("ページの id か、1から数えた番号（省略なら今開いているページ）"),
                    "mode": .string("append＝今の解説の後ろに足す（省略時） / replace＝今の解説と書き込みを消して始める", values: ["append", "replace"]),
                    "aloud": .boolean("端末で読み上げるか（false なら字幕だけ。省略なら前のまま）"),
                    "speed": .number("話す速さ 0.5〜1.6（1 がふつう。省略なら前のまま）"),
                ], readOnly: true, needsDevice: true, staleAfter: staleAfter),
            SecretaryActionDefinition(
                name: "explain_control",
                description: "ノートの上の解説を止める・続ける・もう一度・書き込みを消す・終わりにする",
                args: ["do": .string("pause＝一時停止 / resume＝続ける / back＝今の手順をもう一度 / clear＝書き込みを消す / close＝終わりにして片付ける",
                                     required: true, values: ["pause", "resume", "back", "clear", "close"])],
                readOnly: true, needsDevice: true, staleAfter: staleAfter),
            SecretaryActionDefinition(
                name: "explain_state",
                description: "ノートの上の解説が今どこまで進んだか（再生中・一時停止・終わり、何手順目、残りの秒）",
                args: [:], readOnly: true, needsDevice: true, staleAfter: staleAfter),
        ]
    }

    @MainActor
    static func handlers(_ environment: SecretaryExplainEnvironment) -> [String: SecretaryActionHandler] {
        var table: [String: SecretaryActionHandler] = [:]

        table["explain_play"] = { _, a in
            let steps = try ExplainScript.parse(a["steps"])
            let speed = a.secNumber("speed")
            if let speed, !(0.5...1.6).contains(speed) { throw SecretaryActionError("speed は 0.5〜1.6 にしてください") }
            guard let open = environment.openPage(), let current = open.clampedIndex else {
                throw SecretaryActionError("ノートを開いていません（先に open でノートを開いてください）")
            }
            let doc = open.document
            if let note = SecretaryActionSupport.trimmed(a, "note"), !note.isEmpty, note != doc.id {
                throw SecretaryActionError("今開いているのは別のノートです（先に open でそのノートを開いてください）")
            }
            if environment.isLocked(doc.id) { throw SecretaryActionError("ロックしたノートなので解説できません") }
            let ref = a["page"].flatMap { $0.isNull ? nil : $0 }
            let pageIndex = try ref.map { try SecretaryStandardActions.resolvePage(doc, $0).index } ?? current
            let page = doc.pages[pageIndex]
            return SecretaryActionPlan {
                var words: [String] = []
                for find in steps.flatMap(\.actions).compactMap(\.target.find) where !words.contains(find) { words.append(find) }
                let matches = words.isEmpty ? [:] : await environment.find(page, words)
                let ready = try ExplainResolver.resolve(steps, page: page, matches: matches)
                guard let stage = environment.stage(), stage.prepare(noteID: doc.id) else {
                    throw SecretaryActionError("ノートの画面に解説を出せませんでした（ノートを開いたままにしてください）")
                }
                stage.configure(aloud: a.secBool("aloud"), speed: speed)
                let player = stage.player
                let waiting = player.state == .playing || player.state == .paused
                let replaces = a.secString("mode") == "replace"
                if replaces { player.replace(with: ready) } else { player.append(ready) }
                let seconds = ready.reduce(0) { $0 + $1.estimatedSeconds }
                var data = state(player)
                data["seconds"] = .number(seconds.rounded())
                data["page"] = .string(page.id)
                data["index"] = .number(Double(pageIndex + 1))
                let how = waiting && !replaces ? "今の解説の後ろに足しました" : "解説を始めました"
                return SecretaryActionOutcome("\(how)（\(ready.count) 手順・約 \(Int(seconds.rounded())) 秒）", data: data)
            }
        }

        table["explain_control"] = { _, a in
            let what = a.secString("do") ?? ""
            return SecretaryActionPlan {
                guard let stage = environment.stage(), stage.player.state != .idle || !stage.player.marks.isEmpty else {
                    throw SecretaryActionError("解説は出ていません")
                }
                let player = stage.player
                switch what {
                case "pause": player.pause()
                case "resume": player.resume()
                case "back": player.back()
                case "clear": player.clearMarks()
                default: stage.close()
                }
                return SecretaryActionOutcome(label(player), data: state(player))
            }
        }

        table["explain_state"] = { _, _ in
            guard let stage = environment.stage() else {
                return .read(SecretaryActionOutcome("解説は出ていません", data: ["state": "idle"]))
            }
            return .read(SecretaryActionOutcome(label(stage.player), data: state(stage.player)))
        }
        return table
    }

    @MainActor
    private static func label(_ player: ExplainPlayer) -> String {
        switch player.state {
        case .idle: "解説は出ていません"
        case .playing: "解説を再生しています（\(player.index + 1) / \(player.steps.count) 手順目）"
        case .paused: "解説を一時停止しています（\(player.index + 1) / \(player.steps.count) 手順目）"
        case .finished: "解説は終わりました"
        }
    }

    @MainActor
    private static func state(_ player: ExplainPlayer) -> SecretaryObject {
        [
            "state": .string(player.state.rawValue),
            "step": .number(Double(min(player.index + 1, player.steps.count))),
            "steps": .number(Double(player.steps.count)),
            "remainingSeconds": .number(player.remainingSeconds.rounded()),
            "marks": .number(Double(player.marks.count)),
            "aloud": .bool(player.speaksAloud),
        ]
    }
}
