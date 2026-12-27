import Foundation

// 秘書の命令「画像生成中を出す」（drawing_wait）。図を頼まれたら、書き始める前にこれを送る。
//
// - 画面に出すだけ。ノートのデータには何も書かない（だから readOnly で、確認も控えも要らない）。
// - 図を貼る命令（`drawingCommands`）が終わったら自動で消える。その命令の側は変えず、表の上で包む。

@MainActor
struct SecretaryDrawingWaitEnvironment {
    var openPage: @MainActor () -> SecretaryOpenPage?
    var isLocked: @MainActor (String) -> Bool
    /// そのノートの編集画面が見えていれば、出す用意をする（見えていなければ nil）。
    var stage: @MainActor (String) -> DrawingWait?
    /// いま出しているもの（出していなくてもよい）。
    var current: @MainActor () -> DrawingWait
}

enum SecretaryDrawingWaitActions {
    static let name = "drawing_wait"
    /// これが終わったら「画像生成中」を消す命令。無いものは飛ばす。
    static let drawingCommands = ["board_add", "figure_add", "image_add"]
    /// 遅れて届いたら出さない（図がもう来た後に出ないように）。
    static let staleAfter: TimeInterval = 60

    static var definition: SecretaryActionDefinition {
        SecretaryActionDefinition(
            name: name,
            description: "開いているノートに「画像生成中」の動く表示を出す。図を頼まれたら、図を作り始める前にすぐ送る。"
                + "board_add・figure_add・image_add が終わると自動で消える（ノートには何も書かない。図をやめた時は do=hide）",
            args: [
                "do": .string("show＝出す（省略時） / hide＝消す", values: ["show", "hide"]),
                "note": .string("ノートの id（省略なら今開いているノート。違うノートなら断る）"),
                "page": .any("図を貼るページの id か、1から数えた番号（省略なら今開いているページ）"),
                "place": .array("図を貼る場所 [左, 上, 幅]（board_add と同じ割合 0〜1）。書くとそこに枠が出る。"
                                + "まだ決まっていなければ省略（画面の下に小さく出る）"),
                "seconds": .number("図が来なくても消えるまでの秒（\(Int(DrawingWait.secondsRange.lowerBound))〜\(Int(DrawingWait.secondsRange.upperBound))。既定\(Int(DrawingWait.defaultSeconds))）"),
            ], readOnly: true, needsDevice: true, staleAfter: staleAfter)
    }

    /// 命令を足し、図を貼る命令を包む。図を貼る命令がそろった後、read_many と batch を足す前に呼ぶ。
    @MainActor
    static func install(into registry: inout SecretaryActionRegistry, _ environment: SecretaryDrawingWaitEnvironment) {
        registry.add([definition], [name: handler(environment)])
        for command in drawingCommands {
            guard let original = registry.handlers[command] else { continue }
            registry.handlers[command] = watched(original, environment)
        }
    }

    @MainActor
    static func handler(_ environment: SecretaryDrawingWaitEnvironment) -> SecretaryActionHandler {
        { c, a in
            if a.secString("do") == "hide" {
                return SecretaryActionPlan {
                    let wait = environment.current()
                    let was = wait.notice != nil
                    wait.hide()
                    return SecretaryActionOutcome(was ? "「画像生成中」を消しました" : "「画像生成中」は出ていません", data: ["shown": false])
                }
            }
            guard let open = environment.openPage(), let current = open.clampedIndex else {
                throw SecretaryActionError("ノートを開いていません（先に open でノートを開いてください）")
            }
            let doc = open.document
            if let note = SecretaryActionSupport.trimmed(a, "note"), !note.isEmpty, note != doc.id {
                throw SecretaryActionError("今開いているのは別のノートです（先に open でそのノートを開いてください）")
            }
            if environment.isLocked(doc.id) { throw SecretaryActionError("ロックしたノートなので出せません") }
            let ref = a["page"].flatMap { $0.isNull ? nil : $0 }
            let index = try ref.map { try SecretaryStandardActions.resolvePage(doc, $0).index } ?? current
            let page = doc.pages[index]
            let range = DrawingWait.secondsRange
            let seconds = min(max(a.secNumber("seconds") ?? DrawingWait.defaultSeconds, range.lowerBound), range.upperBound)
            let place = DrawingWait.rect(a["place"], on: page)
            let notice = DrawingWaitNotice(
                noteID: doc.id, pageID: page.id, place: place, until: c.now.addingTimeInterval(seconds),
                imageIDs: Set(doc.pages.flatMap { $0.imageNotes.map(\.id) }))
            return SecretaryActionPlan {
                guard let wait = environment.stage(doc.id) else {
                    throw SecretaryActionError("ノートの画面に表示を出せませんでした（ノートを開いたままにしてください）")
                }
                wait.show(notice)
                var summary = "「画像生成中」を出しました（図が来なくても \(Int(seconds)) 秒で消えます）"
                if place == nil, let given = a["place"], !given.isNull { summary += "。place が読めないので、画面の下に出しています" }
                return SecretaryActionOutcome(summary, data: ["shown": true, "page": .string(page.id), "seconds": .number(seconds)])
            }
        }
    }

    /// 図を貼る命令を包む（動きと結果はそのまま。終わった時に知らせるだけ）。
    @MainActor
    private static func watched(_ original: @escaping SecretaryActionHandler,
                                _ environment: SecretaryDrawingWaitEnvironment) -> SecretaryActionHandler {
        { c, a in
            let note = SecretaryActionSupport.trimmed(a, "note").flatMap { $0.isEmpty ? nil : $0 }
            let ended: @MainActor (Bool) -> Void = { environment.current().drawingEnded(noteID: note, ok: $0, now: c.center?.clock() ?? Date()) }
            do {
                var plan = try await original(c, a)
                let run = plan.run
                plan.run = {
                    do {
                        let outcome = try await run()
                        ended(true)
                        return outcome
                    } catch {
                        ended(false)
                        throw error
                    }
                }
                return plan
            } catch {
                ended(false)
                throw error
            }
        }
    }
}
