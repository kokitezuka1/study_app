import Foundation

private typealias Sup = SecretaryActionSupport

/// 学習の予定（できた・隠す）と目標の日を変える命令（今のアプリの agenda_* / goal_* と同じ名前・引数）。
/// 予定そのものは家のサーバーが作るので、ここで足したり書き換えたりはしない。手元の印（できた・隠した）だけを変える。
enum SecretaryAgendaActions {
    static var definitions: [SecretaryActionDefinition] {
        let item: [String: SecretaryArgSpec] = [
            "item": .string("予定の項目の id（agenda_read で調べる）", required: true),
            "date": .string("日付 YYYY-MM-DD（既定は今日）"),
        ]
        return [
            SecretaryActionDefinition(name: "agenda_check", description: "予定の項目を「できた」にする（すでにそうなら何もしない）",
                                      args: item, confirmTitle: "予定を「できた」にする"),
            SecretaryActionDefinition(name: "agenda_uncheck", description: "予定の項目の「できた」を外す",
                                      args: item, confirmTitle: "予定の「できた」を外す"),
            SecretaryActionDefinition(name: "agenda_hide", description: "予定の項目を隠す（サーバーの予定は消えない。agenda_unhide で戻せる）",
                                      args: item, confirmTitle: "予定の項目を隠す"),
            SecretaryActionDefinition(name: "agenda_unhide", description: "隠した予定の項目を戻す",
                                      args: item, confirmTitle: "隠した予定を戻す"),
            SecretaryActionDefinition(
                name: "goal_add", description: "目標の日（試験日など）を足す",
                args: [
                    "title": .string("目標の名前", required: true),
                    "date": .string("日付 YYYY-MM-DD", required: true),
                    "pinned": .boolean("ウィジェットに出す"),
                ], confirmTitle: "目標を足す"),
            SecretaryActionDefinition(
                name: "goal_edit", description: "目標の名前・日付・ウィジェット表示を直す（指定した項目だけ）",
                args: [
                    "id": .string("目標の id（goals_list で調べる）", required: true),
                    "title": .string("新しい名前"),
                    "date": .string("新しい日付 YYYY-MM-DD"),
                    "pinned": .boolean("ウィジェットに出す"),
                ], confirmTitle: "目標を直す"),
            SecretaryActionDefinition(
                name: "goal_delete", description: "目標を消す（控えがあるので戻せる）",
                args: ["id": .string("目標の id", required: true)],
                confirmTitle: "目標を消す", destructive: true),
        ]
    }

    /// ウィジェットに出す目標は1つだけ。ほかの印の付いた目標も控えに取る（印を外すため）。
    @MainActor
    static func pinnedCaptures(_ goals: StudyGoals, pinning: Bool, except id: String) -> [SecretaryObject] {
        guard pinning else { return [] }
        return goals.goals.filter { $0.pinned && $0.id != id }.map { ["t": "goal", "id": .string($0.id)] }
    }

    @MainActor
    static func unpinOthers(_ goals: StudyGoals, except id: String) {
        for var g in goals.goals where g.pinned && g.id != id {
            g.pinned = false
            goals.update(g)
        }
    }

    // MARK: 実行のしかた

    @MainActor
    static func handlers() -> [String: SecretaryActionHandler] {
        var table: [String: SecretaryActionHandler] = [:]

        func one(_ name: String, label: String, mustExist: Bool,
                 _ apply: @escaping @MainActor (AgendaService, String, String) -> Void) {
            table[name] = { c, a in
                let svc = try c.resources.requireAgenda()
                let date = try Sup.checkDate(a.secString("date") ?? svc.today)
                let item = a.secString("item") ?? ""
                if item.isEmpty { throw SecretaryActionError("予定の項目の id が必要です") }
                var title = item
                if let agenda = svc.fullAgenda(for: date), let found = agenda.items.first(where: { $0.id == item }) {
                    title = found.task.isEmpty ? item : found.task
                } else if mustExist {
                    if svc.fullAgenda(for: date) == nil { throw SecretaryActionError("\(date) の予定がありません") }
                    throw SecretaryActionError("予定の項目が見つかりません: \(item)")
                }
                return SecretaryActionPlan(capture: [["t": "agendaItem", "date": .string(date), "item": .string(item)]],
                                           detail: "\(date) の予定「\(title)」: \(label)") {
                    let svc = try c.resources.requireAgenda()
                    apply(svc, date, item)
                    return SecretaryActionOutcome("\(date) の予定「\(title)」: \(label)")
                }
            }
        }

        one("agenda_check", label: "できた", mustExist: true) { s, d, i in s.setChecked(d, i, true) }
        one("agenda_uncheck", label: "できたを外す", mustExist: false) { s, d, i in s.setChecked(d, i, false) }
        one("agenda_hide", label: "隠す", mustExist: true) { s, d, i in if !s.isHidden(d, i) { s.hide(d, i) } }
        one("agenda_unhide", label: "隠したのを戻す", mustExist: false) { s, d, i in if s.isHidden(d, i) { s.unhide(d, i) } }

        table["goal_add"] = { c, a in
            let goals = try c.resources.requireGoals()
            let title = Sup.trimmed(a, "title") ?? ""
            if title.isEmpty { throw SecretaryActionError("名前が空です") }
            let date = try Sup.checkDate(a.secString("date") ?? "")
            let pinned = a.secBool("pinned") == true
            let id = c.newID()
            return SecretaryActionPlan(capture: [["t": "goal", "id": .string(id)]] + pinnedCaptures(goals, pinning: pinned, except: id),
                                       detail: "目標「\(title)」（\(date)）を足します" + (pinned ? "。ウィジェットに出します" : "")) {
                let goals = try c.resources.requireGoals()
                if goals.goals.contains(where: { $0.id == id }) {
                    return SecretaryActionOutcome("すでに足してあります", data: ["id": .string(id)])
                }
                if pinned { unpinOthers(goals, except: id) }
                goals.restore(StudyGoal(id: id, title: title, date: date, pinned: pinned))
                return SecretaryActionOutcome("目標「\(title)」を足しました", data: ["id": .string(id)])
            }
        }

        table["goal_edit"] = { c, a in
            let goals = try c.resources.requireGoals()
            let id = a.secString("id") ?? ""
            guard let goal = goals.goals.first(where: { $0.id == id }) else { throw SecretaryActionError("目標が見つかりません: \(id)") }
            let title = Sup.trimmed(a, "title")
            if let title, title.isEmpty { throw SecretaryActionError("名前が空です") }
            let date = try a.secString("date").map(Sup.checkDate)
            let pinned = a.secBool("pinned")
            if title == nil, date == nil, pinned == nil { throw SecretaryActionError("直す項目（title・date・pinned）がありません") }
            return SecretaryActionPlan(capture: [["t": "goal", "id": .string(id)]] + pinnedCaptures(goals, pinning: pinned == true, except: id),
                                       detail: "目標「\(goal.title)」を直します") {
                let goals = try c.resources.requireGoals()
                guard var g = goals.goals.first(where: { $0.id == id }) else { throw SecretaryActionError("目標が見つかりません: \(id)") }
                if pinned == true { unpinOthers(goals, except: id) }
                if let title { g.title = title }
                if let date { g.date = date }
                if let pinned { g.pinned = pinned }
                goals.update(g)
                return SecretaryActionOutcome("目標「\(g.title)」を直しました")
            }
        }

        table["goal_delete"] = { c, a in
            let goals = try c.resources.requireGoals()
            let id = a.secString("id") ?? ""
            guard let goal = goals.goals.first(where: { $0.id == id }) else { throw SecretaryActionError("目標が見つかりません: \(id)") }
            return SecretaryActionPlan(capture: [["t": "goal", "id": .string(id)]], detail: "目標「\(goal.title)」（\(goal.date)）を消します（戻せます）") {
                let goals = try c.resources.requireGoals()
                goals.remove(id)
                return SecretaryActionOutcome("目標「\(goal.title)」を消しました")
            }
        }

        return table
    }
}
