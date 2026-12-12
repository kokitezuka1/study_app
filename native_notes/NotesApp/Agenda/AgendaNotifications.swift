import UIKit

// 学習マネージャーの予定を通知につなぐ（今のアプリの notification_service.dart の syncAgenda と、
// agenda_screen.dart の通知のベル・最初の1回の問いかけ、library_screen.dart の通知を押したときの開き方）。
// 決め方は Notify/ReminderSchedule.swift、予約は Notify/NotificationService.swift。

extension Agenda {
    /// 通知に使う形（時間帯・優先度ごとの、まだ残っているかを見る項目）。
    var alertBlocks: [AgendaAlertBlock] {
        blocks.map { b in
            AgendaAlertBlock(
                id: b.id, slot: b.slot, start: b.start, kind: b.kind,
                items: b.items.map { AgendaAlertItem(id: $0.id, subject: $0.subject, task: $0.task, minutes: $0.minutes) }
            )
        }
    }
}

extension AgendaHub: AgendaNotificationSource {
    /// その日の予定（削除して隠した項目は除く。作り直している途中の下書きは使わない）。
    func agendaBlocks(forDate date: String) -> [AgendaAlertBlock]? {
        guard let full = agenda.fullAgenda(for: date) else { return nil }
        return full.withoutItems(Set(agenda.hidden(date).keys)).alertBlocks
    }

    func isChecked(date: String, itemID: String) -> Bool {
        agenda.isChecked(date, itemID)
    }
}

/// 予定が変わるたびに通知を予約し直す（今のアプリの AgendaService.addListener と同じ）。
/// 前面に戻ったときの予約し直しは NotificationService が受け持つ。
@MainActor
final class AgendaNotificationBridge {
    static let shared = AgendaNotificationBridge()

    private var observer: NSObjectProtocol?
    private var pending = false

    /// アプリの起動時に1回（AppServices.start から）。
    func start(hub: AgendaHub) {
        guard observer == nil else { return }
        let service = NotificationService.shared
        service.agendaSource = hub
        service.onTap = { payload in AgendaNotifyUI.open(payload: payload) }
        observer = NotificationCenter.default.addObserver(
            forName: .agendaDataChanged, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in AgendaNotificationBridge.shared.scheduleSync() }
        }
    }

    /// 続けて変わったときは少し待って1回にまとめる。
    private func scheduleSync() {
        guard !pending else { return }
        pending = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            self.pending = false
            NotificationService.shared.syncAgenda()
        }
    }
}

/// 予定の画面の通知まわり（ベルのメニュー・最初の1回の問いかけ・次の通知の行・押したときに開く）。
@MainActor
enum AgendaNotifyUI {
    /// ベルのメニューの「何分前」（今のアプリと同じ 0・5・10）。
    static let leads = [0, 5, 10]
    private static var asking = false

    static func leadLabel(_ lead: Int) -> String {
        lead == 0 ? "時間ちょうどに通知" : "\(lead)分前に通知"
    }

    /// 右上のベル。押すと「時間ちょうど・5分前・10分前・通知しない」。
    static func barButtonItem(presenter: UIViewController) -> UIBarButtonItem {
        let settings = NotificationService.shared.settings
        let on = settings.agenda
        var children: [UIMenuElement] = leads.map { lead -> UIMenuElement in
            UIAction(title: leadLabel(lead), state: on && settings.agendaLead == lead ? .on : .off) { [weak presenter] _ in
                setNotify(lead: lead, presenter: presenter)
            }
        }
        children.append(UIAction(title: "通知しない", state: on ? .off : .on) { [weak presenter] _ in
            setNotify(lead: -1, presenter: presenter)
        })
        let menu = UIMenu(title: on ? "予定の通知: \(leadLabel(settings.agendaLead))" : "予定の通知: オフ", children: children)
        let item = UIBarButtonItem(title: "予定の通知", image: UIImage(systemName: on ? "bell.fill" : "bell.slash"), menu: menu)
        item.accessibilityIdentifier = "agenda-notify"
        item.accessibilityLabel = on ? "予定の通知: \(leadLabel(settings.agendaLead))" : "予定の通知: オフ"
        return item
    }

    /// 予定の通知をまだ決めていなければ、予定の画面を開いた最初に一度だけ聞く（今のアプリの _askNotifyOnce）。
    /// 許可のダイアログは「通知する」を選んだときだけ出す。
    static func askOnce(from presenter: UIViewController) {
        let settings = NotificationService.shared.settings
        guard !settings.agenda, !settings.agendaAsked, !asking, presenter.presentedViewController == nil,
              presenter.viewIfLoaded?.window != nil else { return }
        asking = true
        let alert = UIAlertController(
            title: "予定を通知しますか？",
            message: "最優先のタスクが夜まで残っていたら20時に知らせます（時間帯の予定のときは、時間帯が始まるときに知らせます）。あとから右上のベルで、5分前・10分前やオフに変えられます。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "今はしない", style: .cancel) { _ in
            asking = false
            Task { @MainActor in _ = await NotificationService.shared.setAgendaEnabled(false) }
        })
        alert.addAction(UIAlertAction(title: "通知する", style: .default) { [weak presenter] _ in
            asking = false
            setNotify(lead: 0, presenter: presenter)
        })
        presenter.present(alert, animated: true)
    }

    /// -1 はオフ、それ以外は始まる何分前に知らせるか。許可されなければ設定アプリへの案内を出す。
    static func setNotify(lead: Int, presenter: UIViewController?) {
        Task { @MainActor in
            let on = lead >= 0
            let ok = await NotificationService.shared.setAgendaEnabled(on, lead: on ? lead : nil)
            guard on, !ok, let presenter, presenter.viewIfLoaded?.window != nil else { return }
            let alert = UIAlertController(title: "通知が許可されていません",
                                          message: "設定アプリで、このアプリの通知を許可してください。",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "設定を開く", style: .default) { _ in
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            })
            alert.addAction(UIAlertAction(title: "OK", style: .cancel))
            presenter.present(alert, animated: true)
        }
    }

    /// 「次の通知 12/13 07:30 ・ 07:30 朝」。予定の通知がオフか、次が無ければ nil。
    static func nextAlertLine(now: Date = Date()) -> String? {
        let service = NotificationService.shared
        guard service.settings.agenda, let next = service.nextAgendaAlert else { return nil }
        return ReminderSchedule.nextAlertText(date: next.date, title: next.title, now: now,
                                              calendar: ReminderSchedule.localCalendar())
    }

    /// 予定の通知を押したら、その日の予定をその時間帯まで送って開く。起動直後で画面がまだ無ければ少し待つ。
    static func open(payload: String) {
        guard let target = AgendaNotificationTarget(payload: payload) else { return }
        Task { @MainActor in
            for _ in 0..<40 {
                if let hub = AppServices.shared?.agenda,
                   let top = ExternalConfirmationPresenter.topViewController(),
                   top.viewIfLoaded?.window != nil {
                    // 今日・明日の画面しか無いので、それ以外の日は今日を開く。
                    let date = target.date.flatMap { $0 == hub.agenda.today || $0 == hub.agenda.tomorrow ? $0 : nil }
                    let nav = hub.makeRootViewController(showsDoneButton: true, date: date, focusBlock: target.block)
                    top.present(nav, animated: true)
                    return
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }
}
