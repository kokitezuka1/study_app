import UIKit

// 暗記モードを始めるときの選び方（今のアプリの document_screen.dart の _startQuiz と同じ並び・同じ決まり）。
// - 続きから（すべての付箋・×だった付箋それぞれ。途中まで進めた周が残っているとき）
// - 続きから（さっきの記録から。保存が無いときに、直近の暗記の記録から組み立てる）
// - すべての付箋
// - 前回×だった付箋だけ（付箋の lw＝最後の答えが×。0枚なら選べない）
// 「続きから」以外は、その種類の保存を消して最初から始める。

/// どの付箋で暗記するか。キーの末尾は今のアプリと同じ（all・weak）。
enum StickerQuizScope: String, CaseIterable, Sendable {
    /// すべての付箋。
    case all
    /// 前回×だった付箋だけ（付箋の lw。今のアプリの「前回×だった付箋だけ」と同じ保存のキー weak）。
    case lastWrong
    /// 1回でもまちがえた付箋（苦手。ng が1回以上）。今のアプリには無い入口なので、保存のキーは別（ng）。
    case weak

    /// 途中経過のキーの末尾。
    var keySuffix: String {
        switch self {
        case .all: "all"
        case .lastWrong: "weak"
        case .weak: "ng"
        }
    }

    /// 付箋がこの選び方に入るか。
    func includes(_ record: StickerRecord) -> Bool {
        switch self {
        case .all: true
        case .lastWrong: record.lastWrong
        case .weak: WeakPointScore.isWeak(wrong: record.wrong)
        }
    }
}

extension QuizProgress {
    /// ノートの暗記の途中経過のキー（all・weak は今のアプリと同じ）。
    static func keyForNote(_ noteID: String, scope: StickerQuizScope) -> String {
        "quizProgress:\(noteID):\(scope.keySuffix)"
    }
}

/// 始め方の1行。
struct StickerQuizStartOption: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// 途中まで進めた周の続き。
        case resume(StickerQuizScope)
        /// 直近の暗記の記録から組み立てた続き（すべての付箋）。
        case resumeFromRecords
        /// 最初から。
        case fresh(StickerQuizScope)
    }

    var kind: Kind
    var title: String
    var subtitle: String
    var enabled = true
}

enum StickerQuizStart {
    /// 続きとして出せる復元か（終わっていない・残りがある）。今のアプリの resumeOf と同じ。
    static func resumable(_ r: QuizProgress.Restored?) -> QuizProgress.Restored? {
        guard let r, !r.finished, r.remaining > 0 else { return nil }
        return r
    }

    /// 出す行（並びは今のアプリと同じ）。
    static func options(allCount: Int, lastWrongCount: Int,
                        resumeAll: QuizProgress.Restored?, resumeLastWrong: QuizProgress.Restored?,
                        fromRecords: QuizProgress.Restored?) -> [StickerQuizStartOption] {
        var out: [StickerQuizStartOption] = []
        let all = resumable(resumeAll)
        let wrong = resumable(resumeLastWrong)
        let both = all != nil && wrong != nil
        let pairs: [(StickerQuizScope, QuizProgress.Restored?)] = [(.all, all), (.lastWrong, wrong)]
        for (scope, r) in pairs {
            guard let r else { continue }
            let prefix = both ? (scope == .all ? "すべての付箋・" : "×だった付箋・") : ""
            out.append(StickerQuizStartOption(kind: .resume(scope), title: "続きから",
                                              subtitle: "\(prefix)残り\(r.remaining)枚・\(r.total)枚中"))
        }
        if all == nil, wrong == nil, let r = resumable(fromRecords) {
            out.append(StickerQuizStartOption(kind: .resumeFromRecords, title: "続きから（さっきの記録から）",
                                              subtitle: "残り\(r.remaining)枚・\(r.total)枚中"))
        }
        out.append(StickerQuizStartOption(kind: .fresh(.all), title: "すべての付箋", subtitle: "\(allCount)枚"))
        out.append(StickerQuizStartOption(kind: .fresh(.lastWrong), title: "前回×だった付箋だけ",
                                          subtitle: "\(lastWrongCount)枚", enabled: lastWrongCount > 0))
        return out
    }

    /// ノートの暗記を始める（選ぶシートを出し、選んだら push で暗記の画面を渡す）。付箋が無ければ何もせず false。
    /// 答えは onAnswer（ページの id・付箋の id・評価）で返すので、呼ぶ側が NoteStickerReview.record して保存する。
    @MainActor
    @discardableResult
    static func present(from presenter: UIViewController, sourceItem: UIBarButtonItem?, document: StudyDocument,
                        store: DocumentStore, progressStore: QuizProgressStore = .shared,
                        onAnswer: @escaping (_ pageID: String, _ stickerID: String, _ grade: ReviewGrade) -> Void,
                        push: @escaping (StickerQuizViewController) -> Void) -> Bool {
        let all = StickerQuizTarget.targets(in: document, scope: .all)
        guard !all.isEmpty else { return false }
        let lastWrong = StickerQuizTarget.targets(in: document, scope: .lastWrong)
        let allKey = QuizProgress.keyForNote(document.id, scope: .all)
        let wrongKey = QuizProgress.keyForNote(document.id, scope: .lastWrong)
        let now = Date()
        let resumeAll = progressStore.read(allKey, now: now)?.resolve(all.map(\.id))
        let resumeWrong = lastWrong.isEmpty ? nil : progressStore.read(wrongKey, now: now)?.resolve(lastWrong.map(\.id))
        let recent = QuizProgress.fromReviews(NoteReviewRecord.all(in: document.extra), targets: all.map(\.id), now: now)
        let rows = Self.options(allCount: all.count, lastWrongCount: lastWrong.count, resumeAll: resumeAll,
                              resumeLastWrong: resumeWrong, fromRecords: recent?.resolve(all.map(\.id)))

        let sheet = UIAlertController(title: "暗記モードを開始", message: nil, preferredStyle: .actionSheet)
        for option in rows {
            let action = UIAlertAction(title: "\(option.title)（\(option.subtitle)）", style: .default) { _ in
                let quiz: StickerQuizViewController
                switch option.kind {
                case .resume(let scope):
                    let targets = scope == .all ? all : lastWrong
                    quiz = StickerQuizViewController.make(targets: targets, scope: scope, noteID: document.id, store: store,
                                                          progressStore: progressStore, onAnswer: onAnswer)
                case .resumeFromRecords:
                    if let recent { progressStore.write(allKey, recent) }
                    quiz = StickerQuizViewController.make(targets: all, scope: .all, noteID: document.id, store: store,
                                                          progressStore: progressStore, onAnswer: onAnswer)
                case .fresh(let scope):
                    let targets = scope == .all ? all : lastWrong
                    progressStore.clear(QuizProgress.keyForNote(document.id, scope: scope))
                    quiz = StickerQuizViewController.make(targets: targets, scope: scope, noteID: document.id, store: store,
                                                          progressStore: progressStore, onAnswer: onAnswer)
                }
                push(quiz)
            }
            action.isEnabled = option.enabled
            sheet.addAction(action)
        }
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            if let sourceItem {
                popover.sourceItem = sourceItem
            } else {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
        }
        presenter.present(sheet, animated: true)
        return true
    }
}
