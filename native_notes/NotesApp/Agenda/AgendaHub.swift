import UIKit

/// 予定・問題・受講予定表・目標の日・朝のまとめをまとめて持つ入口。
///
/// - 端末の中の保存は `AgendaKVStore`（ふつうは Documents/agenda/kv.json）。キーは今のアプリの settings 箱と同じ。
/// - 家のサーバーは `AgendaRemote`。つなぐまでは `OfflineAgendaRemote`。同期の段で `connect(remote:)` を呼び、
///   届いた kv は `receiveKV(key:value:)` に渡す。
@MainActor
final class AgendaHub {
    let store: AgendaKVStore
    let agenda: AgendaService
    let assignments: AssignmentService
    let sapuri: SapuriService
    let goals: StudyGoals
    let briefs: BriefService
    let reviewDone: ReviewDoneService
    /// ノートを開くため（無ければノートのボタンを出さない）。
    let documents: DocumentStore?
    /// カードの項目をめくるため（無ければカードのボタンを出さない）。
    let cards: CardLibrary?
    private(set) var remote: AgendaRemote

    init(store: AgendaKVStore, remote: AgendaRemote = OfflineAgendaRemote(),
         documents: DocumentStore? = nil, cards: CardLibrary? = nil,
         now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.store = store
        self.remote = remote
        self.documents = documents
        self.cards = cards
        agenda = AgendaService(store: store, remote: remote, now: now, calendar: calendar)
        assignments = AssignmentService(store: store, remote: remote, now: now, calendar: calendar)
        sapuri = SapuriService(store: store, remote: remote, now: now, calendar: calendar)
        goals = StudyGoals(store: store, remote: remote, now: now, calendar: calendar)
        briefs = BriefService(store: store, now: now, calendar: calendar)
        reviewDone = ReviewDoneService(store: store, now: now, calendar: calendar)
        reviewDone.rolloverIfNeeded()
    }

    /// アプリで1つ。Documents/agenda/kv.json に保存する。
    static func makeDefault(documents: DocumentStore?, cards: CardLibrary?) -> AgendaHub {
        let url = (try? FileAgendaKVStore.defaultFileURL())
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("agenda-kv.json")
        return AgendaHub(store: FileAgendaKVStore(fileURL: url), documents: documents, cards: cards)
    }

    /// 家のサーバーをつなぐ（同期の段から）。
    func connect(remote: AgendaRemote) {
        self.remote = remote
        agenda.remote = remote
        assignments.remote = remote
        sapuri.remote = remote
        goals.remote = remote
    }

    /// 裏へ回る前に書き切る。
    func saveNow() { (store as? FileAgendaKVStore)?.saveNow() }

    /// 家のサーバーから届いた kv を振り分ける。手元にしか無い変更があって送り返すべきとき、送る値を返す。
    @discardableResult
    func receiveKV(key: String, value: JSONValue?) -> JSONValue? {
        if key.hasPrefix("agendaChecks:") {
            let date = String(key.dropFirst("agendaChecks:".count))
            return agenda.receiveChecks(date: date, value: value) ? agenda.checksPayload(date) : nil
        }
        if key.hasPrefix("agenda:") {
            agenda.receiveAgenda(date: String(key.dropFirst("agenda:".count)), value: value)
        } else if key == "diaryStatus" {
            agenda.receiveDiaryStatus(value)
        } else if key.hasPrefix("briefChange:") {
            briefs.receiveChange(date: String(key.dropFirst("briefChange:".count)), value: value)
        } else if key.hasPrefix("brief:") {
            briefs.receiveBrief(date: String(key.dropFirst("brief:".count)), value: value)
        } else if key == StudyGoals.key {
            goals.receive(value)
        } else if key == StudyGoals.coachKey {
            goals.receiveCoach(value)
        } else if key == SapuriService.scheduleKey {
            sapuri.receiveSchedule(value)
        } else if key == SapuriService.selfReportKey {
            return sapuri.receiveSelfReport(value) ? sapuri.payload() : nil
        }
        return nil
    }

    /// 朝のまとめ（今日の分）。
    func morningSummary() -> MorningSummary {
        let today = agenda.today
        let todayAgenda = agenda.agenda(for: today)
        let sapuriRemaining = sapuri.agendaSection(for: today)?.remaining.filter { !$0.selfReported }.count ?? 0
        return MorningSummary.compose(
            brief: briefs.todayBrief,
            change: briefs.pendingChange(date: today, agendaGeneratedAt: todayAgenda?.generatedAt),
            agenda: todayAgenda,
            isChecked: { [agenda] in agenda.isChecked(today, $0) },
            assignmentsTodo: assignments.todoCount,
            goal: goals.main,
            today: today,
            sapuriRemaining: sapuriRemaining,
            reviewDone: reviewDone.todayReviewDone
        )
    }

    // MARK: 画面の入口

    /// 学習マネージャー（今日の予定）を載せたナビゲーション。シートやタブにそのまま使える。
    /// 上のバーから問題・受講予定表・目標の日へ進める。
    func makeRootViewController(showsDoneButton: Bool = false) -> UINavigationController {
        let vc = AgendaViewController(hub: self, showsDoneButton: showsDoneButton)
        let nav = UINavigationController(rootViewController: vc)
        nav.navigationBar.prefersLargeTitles = true
        return nav
    }

    func makeAssignmentsViewController() -> UIViewController { AssignmentsViewController(hub: self) }
    func makeSapuriViewController() -> UIViewController { SapuriViewController(hub: self) }
    func makeGoalsViewController() -> UIViewController { GoalsViewController(hub: self) }
}
