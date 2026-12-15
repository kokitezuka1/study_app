import Foundation
import UIKit
import UserNotifications

/// 学習マネージャーの予定を通知に渡す口（学習マネージャーを移したら、その担当がこれに合わせる）。
@MainActor
protocol AgendaNotificationSource: AnyObject {
    /// その日（YYYY-MM-DD）の予定の時間帯。予定が無ければ nil。
    func agendaBlocks(forDate date: String) -> [AgendaAlertBlock]?
    /// その日のその項目が済んでいるか。
    func isChecked(date: String, itemID: String) -> Bool
}

/// 「今日の復習」の毎日の通知と、学習マネージャーの予定の通知（今のアプリの NotificationService）。
/// 端末の中の通知だけで、サーバーには予約しない。起動しただけでは許可を求めず、設定でオンにした時に求める。
@MainActor
final class NotificationService {
    static let shared = NotificationService()
    /// 設定・次の通知が変わった。
    static let didChange = Notification.Name("PrintNoteNotificationServiceDidChange")

    private let defaults: UserDefaults
    private(set) var settings: ReminderSettings
    /// 次に出す予定の通知（時刻と題）。
    private(set) var nextAgendaAlert: (date: Date, title: String)?
    /// 予定の出どころ（学習マネージャー）。無ければ予定の通知は予約しない。
    weak var agendaSource: AgendaNotificationSource? {
        didSet { syncAgenda() }
    }
    /// 通知が押されたとき（中身の目印。予定の通知は「agenda:日付:時間帯ID」、復習は「review」）。
    var onTap: (@MainActor (String) -> Void)? {
        didSet {
            if let onTap, let payload = launchPayload {
                launchPayload = nil
                onTap(payload)
            }
        }
    }
    /// 押して起動したが、まだ受け取る画面が無いときの目印。
    private(set) var launchPayload: String?

    private let relay = NotificationTapRelay()
    /// 前に予約した予定の通知の指紋。初めは何とも一致しない値にして、起動して最初の1回は必ず予約し直す
    /// （前の起動で予約したまま、済ませた・消した予定の通知が残らないように）。
    private var lastSignature = "\u{0}"
    private var started = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.settings = ReminderSettings.load(defaults)
    }

    /// アプリの起動時に1回（押して起動した通知を取りこぼさないよう、なるべく早く）。
    func start() {
        guard !started else { return }
        started = true
        relay.handler = { payload in
            Task { @MainActor in NotificationService.shared.handleTap(payload) }
        }
        UNUserNotificationCenter.current().delegate = relay
        if settings.enabled { scheduleReminder() }
        // 前面に戻ったら予定の通知を予約し直す（日付が変わった・ほかの端末で済ませた分）。
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in NotificationService.shared.syncAgenda() }
        }
        syncAgenda()
    }

    private func handleTap(_ payload: String) {
        // 毎日の復習の通知は、今日の復習をすぐ始める（起動したばかりなら本棚が出るまで待つ。Cards/TodayReviewStart.swift）。
        if TodayReviewStart.isReviewNotification(payload) {
            TodayReviewLauncher.startWhenReady()
            return
        }
        if let onTap {
            onTap(payload)
        } else {
            launchPayload = payload
        }
    }

    /// 押して起動したときの目印を受け取る（受け取ったら消える）。
    func takeLaunchPayload() -> String? {
        defer { launchPayload = nil }
        return launchPayload
    }

    // MARK: 許可

    func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    // MARK: 毎日の復習

    /// オン・オフと時刻を変えて保存する。オンにして許可が無ければオフのまま false。
    @discardableResult
    func updateReminder(enabled: Bool, hour: Int, minute: Int) async -> Bool {
        if enabled, !(await requestPermission()) {
            settings.enabled = false
            cancelReminder()
            persist()
            return false
        }
        settings.enabled = enabled
        settings.hour = hour
        settings.minute = minute
        persist()
        if enabled { scheduleReminder() } else { cancelReminder() }
        // 予定の通知に使える数（64件の上限の残り）が変わる。
        syncAgenda()
        return true
    }

    /// 次の復習の通知の時刻（オフなら nil）。
    func nextReminderDate(now: Date = Date()) -> Date? {
        guard settings.enabled else { return nil }
        return ReminderSchedule.nextInstance(
            hour: settings.hour, minute: settings.minute, after: now, calendar: ReminderSchedule.localCalendar()
        )
    }

    private func scheduleReminder() {
        let content = UNMutableNotificationContent()
        content.title = ReminderSchedule.reminderTitle
        content.body = ReminderSchedule.reminderBody
        content.sound = .default
        content.userInfo = ["payload": TodayReviewStart.notificationPayload]
        var time = DateComponents()
        time.hour = settings.hour
        time.minute = settings.minute
        // 毎日その時刻（今のアプリの matchDateTimeComponents: time と同じ）。
        let trigger = UNCalendarNotificationTrigger(dateMatching: time, repeats: true)
        let request = UNNotificationRequest(identifier: ReminderSchedule.reminderIdentifier, content: content, trigger: trigger)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [ReminderSchedule.reminderIdentifier])
        center.add(request) { _ in }
    }

    private func cancelReminder() {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [ReminderSchedule.reminderIdentifier])
    }

    // MARK: 学習マネージャーの予定

    /// 予定の通知のオン・オフ。オンにするときは許可を求める。
    @discardableResult
    func setAgendaEnabled(_ value: Bool, lead: Int? = nil) async -> Bool {
        settings.agendaAsked = true
        if let lead { settings.agendaLead = lead }
        if value, !(await requestPermission()) {
            settings.agenda = false
            persist()
            syncAgenda()
            return false
        }
        settings.agenda = value
        persist()
        syncAgenda()
        return true
    }

    /// 何分前に出すかだけを変える。
    func setAgendaLead(_ lead: Int) {
        settings.agendaLead = lead
        persist()
        syncAgenda()
    }

    /// 今日と、もう届いている明日・あさっての予定の、これから始まる時間帯ごとに予約し直す。
    func syncAgenda(now: Date = Date()) {
        var plans: [AgendaAlertPlan] = []
        if settings.agenda, let source = agendaSource {
            plans = ReminderSchedule.agendaPlans(
                now: now,
                lead: settings.agendaLead,
                calendar: ReminderSchedule.localCalendar(),
                maxCount: ReminderSchedule.agendaBudget(dailyReminder: settings.enabled),
                agendaFor: { source.agendaBlocks(forDate: $0) },
                isChecked: { source.isChecked(date: $0, itemID: $1) }
            )
        }
        let next = plans.first.map { (date: $0.fireDate, title: $0.title) }
        if next?.date != nextAgendaAlert?.date || next?.title != nextAgendaAlert?.title {
            nextAgendaAlert = next
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
        let signature = ReminderSchedule.signature(plans)
        guard signature != lastSignature else { return }
        lastSignature = signature
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ReminderSchedule.allAgendaIdentifiers)
        let calendar = ReminderSchedule.localCalendar()
        for plan in plans {
            let content = UNMutableNotificationContent()
            content.title = plan.title
            content.body = plan.body
            content.sound = .default
            content.threadIdentifier = "agenda"
            content.userInfo = ["payload": plan.payload]
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: plan.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            center.add(UNNotificationRequest(identifier: plan.identifier, content: content, trigger: trigger)) { _ in }
        }
    }

    private func persist() {
        settings.save(defaults)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

/// 通知の受け口（UNUserNotificationCenter の delegate）。押されたら目印を渡す。前面にいる時も知らせる。
final class NotificationTapRelay: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    var handler: (@Sendable (String) -> Void)?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let payload = response.notification.request.content.userInfo["payload"] as? String {
            handler?(payload)
        }
        completionHandler()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}
