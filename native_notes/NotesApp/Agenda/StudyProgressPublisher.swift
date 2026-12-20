import UIKit
import WidgetKit

/// ウィジェット「今日の進み具合」に、今日の予定と今週の受講の数を渡す。
/// 予定にチェックした・受講を済ませた・予定が届いた（agendaDataChanged）、アプリが前に来た、日付が変わった時に
/// まとめを作り直して App Group に書き（SharedStudyProgressFile）、変わっていれば WidgetCenter で描き直してもらう。
/// App Group が無い組み立てでは書けないので何もしない。
@MainActor
final class StudyProgressPublisher {
    static let shared = StudyProgressPublisher()

    private weak var hub: AgendaHub?
    private var observers: [NSObjectProtocol] = []
    private var pending: Task<Void, Never>?

    func start(hub: AgendaHub) {
        guard self.hub == nil else { return }
        self.hub = hub
        let names: [Notification.Name] = [.agendaDataChanged, UIApplication.didBecomeActiveNotification,
                                          UIApplication.significantTimeChangeNotification]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { StudyProgressPublisher.shared.schedule() }
            })
        }
        publish()
    }

    /// チェックを続けて押した時に何度も書かないよう、少しまとめてから書く。
    private func schedule() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.publish()
        }
    }

    func publish() {
        guard let hub else { return }
        let progress = Self.compose(hub: hub, now: Date())
        if SharedStudyProgressFile.write(progress) {
            WidgetCenter.shared.reloadTimelines(ofKind: SharedStudyProgressFile.widgetKind)
        }
    }

    static func compose(hub: AgendaHub, now: Date) -> SharedStudyProgress {
        let service = hub.agenda
        let today = service.today
        var blocks: [SharedStudyProgress.Block] = []
        var done = 0
        var total = 0
        var remaining = 0
        var next = ""
        if let agenda = service.agenda(for: today) {
            let isChecked: (String) -> Bool = { service.isChecked(today, $0) }
            for block in agenda.orderedBlocks where !block.items.isEmpty {
                let d = block.items.filter { isChecked($0.id) }.count
                blocks.append(.init(name: blockName(block), done: d, total: block.items.count))
                done += d
                total += block.items.count
                remaining += block.items.filter { !isChecked($0.id) }.reduce(0) { $0 + $1.minutes }
            }
            if let item = agenda.nextItem(isChecked: isChecked)?.item {
                next = [item.subject, item.task].filter { !$0.isEmpty }.joined(separator: " ")
            }
        }

        var courses: [SharedStudyProgress.Course] = []
        var weekLabel = ""
        let sapuri = hub.sapuri
        if sapuri.agendaSection(for: today) != nil, let schedule = sapuri.schedule {
            let lectures = sapuri.pending(for: today)
            for course in schedule.courses {
                let mine = lectures.filter { $0.course.key == course.key }
                guard !mine.isEmpty else { continue }
                let d = mine.filter { $0.verified || $0.selfReported }.count
                courses.append(.init(name: course.displayLabel, done: d, total: mine.count))
            }
            let label = schedule.weekOf(date: today)?.label ?? ""
            weekLabel = label.isEmpty ? "今週" : label
        }

        return SharedStudyProgress(date: today, done: done, total: total, remainingMinutes: remaining, next: next,
                                   blocks: blocks, weekLabel: weekLabel, courses: courses, updatedAt: now)
    }

    private static func blockName(_ block: AgendaBlock) -> String {
        switch block.kind {
        case "must": return "必須"
        case "should": return "やるべき"
        case "extra": return "できれば"
        default:
            if !block.slot.isEmpty { return block.slot }
            return block.timeText.isEmpty ? "予定" : block.timeText
        }
    }
}
