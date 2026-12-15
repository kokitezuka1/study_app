import Foundation

// 同期・秘書がノートのファイルを書き換えた時に、開いている編集画面へ「変わった所だけ」を当てるための道具。
// - RemoteDocumentDiff: 画面の版と届いた版の違い（ページの増減・並び、ページごとの部品の増減・変更）。
// - RemoteUndoPolicy: 元に戻す履歴のうち、届いた変更とぶつかる操作を決める（ほかの操作は残す）。
// - RemoteUndoTracker: 編集画面が入れた操作を「ページ × 種類」ごとの目印で覚え、ぶつかる操作だけを外す。
// 前は丸ごと読み直して元に戻す履歴を全部捨てていた（docs/LESSONS.md）。

/// 部品（線・画像・付箋・テキスト・問題の印）の、2つの版の違い（id ごと）。
struct ElementChanges: Equatable, Sendable {
    /// 届いた版にだけある（新しい版の並び順）。
    var added: [String] = []
    /// 画面の版にだけある（画面の版の並び順）。
    var removed: [String] = []
    /// 両方にあって中身が違う（新しい版の並び順）。
    var changed: [String] = []
    /// 両方にある部品の並び（重なりの順）が変わった。
    var reordered = false

    var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty && !reordered }

    /// id を持つ部品の一覧どうし。
    static func between<E: Identifiable & Equatable>(_ old: [E], _ new: [E]) -> ElementChanges where E.ID == String {
        between(keyed: old.map { ($0.id, $0) }, new.map { ($0.id, $0) })
    }

    /// (id, 中身) の一覧どうし。同じ id が2つ以上あれば、最初のものを比べる（並びの比べでは全部を見る）。
    static func between<V: Equatable>(keyed old: [(String, V)], _ new: [(String, V)]) -> ElementChanges {
        var oldByID: [String: V] = [:]
        for (id, value) in old where oldByID[id] == nil { oldByID[id] = value }
        var newByID: [String: V] = [:]
        for (id, value) in new where newByID[id] == nil { newByID[id] = value }
        var result = ElementChanges()
        var seen: Set<String> = []
        for (id, value) in new where seen.insert(id).inserted {
            if let before = oldByID[id] {
                if before != value { result.changed.append(id) }
            } else {
                result.added.append(id)
            }
        }
        seen.removeAll()
        for (id, _) in old where seen.insert(id).inserted && newByID[id] == nil {
            result.removed.append(id)
        }
        let commonOld = old.map { $0.0 }.filter { newByID[$0] != nil }
        let commonNew = new.map { $0.0 }.filter { oldByID[$0] != nil }
        result.reordered = commonOld != commonNew
        return result
    }
}

/// 1ページの違い。
struct PageChanges: Equatable, Sendable {
    let pageID: String
    var strokes = ElementChanges()
    var imageNotes = ElementChanges()
    var stickers = ElementChanges()
    var textNotes = ElementChanges()
    /// 問題の印（ページの項目 `questions`）。
    var questions = ElementChanges()
    /// ページの大きさ（座標の範囲）が変わった。
    var sizeChanged = false
    /// 背景・ページの項目（レイヤー・フリーボードなど。問題の印は除く）が変わった。
    var settingsChanged = false

    var isEmpty: Bool {
        strokes.isEmpty && imageNotes.isEmpty && stickers.isEmpty && textNotes.isEmpty && questions.isEmpty
            && !sizeChanged && !settingsChanged
    }

    /// 絵（PageCanvasView）を作り直すか。線は PencilKit のキャンバスごと入れ替える
    /// （キャンバスの線の元に戻す履歴は、入れ替えた線とは合わない）。大きさが変われば座標も変わる。
    /// それ以外（画像・付箋・テキスト・問題の印・背景・設定）は、今の絵に当てる。
    var needsRebuild: Bool { !strokes.isEmpty || sizeChanged }

    static let questionsKey = "questions"

    static func between(_ old: StudyPage, _ new: StudyPage) -> PageChanges {
        var result = PageChanges(pageID: new.id)
        result.strokes = .between(old.strokes, new.strokes)
        result.imageNotes = .between(old.imageNotes, new.imageNotes)
        result.stickers = .between(old.stickers, new.stickers)
        result.textNotes = .between(old.textNotes, new.textNotes)
        result.questions = .between(keyed: questionList(old.extra[questionsKey]), questionList(new.extra[questionsKey]))
        result.sizeChanged = old.imageWidth != new.imageWidth || old.imageHeight != new.imageHeight
        var oldExtra = old.extra, newExtra = new.extra
        oldExtra[questionsKey] = nil
        newExtra[questionsKey] = nil
        result.settingsChanged = old.imageKey != new.imageKey || oldExtra != newExtra
        return result
    }

    /// 問題の印の一覧を (id, 中身) にする。id の無いものは並びの番号で見分ける。
    static func questionList(_ value: FlutterJSON?) -> [(String, FlutterJSON)] {
        guard case .array(let items)? = value else { return [] }
        return items.enumerated().map { index, item -> (String, FlutterJSON) in
            if case .object(let object) = item {
                switch object["id"] {
                case .string(let id)?: return (id, item)
                case .number(let n)?: return (String(n), item)
                default: break
                }
            }
            return ("#\(index)", item)
        }
    }
}

/// 画面の版と届いた版の違い。
struct RemoteDocumentDiff: Equatable, Sendable {
    /// 届いた版にだけあるページ（届いた版の並び順）。
    var addedPages: [String] = []
    /// 画面の版にだけあるページ（画面の版の並び順）。
    var removedPages: [String] = []
    /// 両方にあるページの並びが変わった。
    var pageOrderChanged = false
    /// 両方にあって中身が違うページ（届いた版の並び順）。
    var pages: [PageChanges] = []
    var titleChanged = false
    var subjectChanged = false
    /// ノートの項目（extra）のうち変わったキー（並べたもの）。
    var changedExtraKeys: [String] = []

    /// ページの増減・並べ替え。
    var isStructural: Bool { !addedPages.isEmpty || !removedPages.isEmpty || pageOrderChanged }
    /// ページ（並び・中身）のどれかが変わった。
    var touchesPages: Bool { isStructural || !pages.isEmpty }
    var isEmpty: Bool { !touchesPages && !titleChanged && !subjectChanged && changedExtraKeys.isEmpty }

    /// 絵を作り直すページ。
    var rebuildPageIDs: Set<String> { Set(pages.filter(\.needsRebuild).map(\.pageID)) }

    func changes(for pageID: String) -> PageChanges? {
        pages.first { $0.pageID == pageID }
    }

    static func compute(old: StudyDocument, new: StudyDocument) -> RemoteDocumentDiff {
        var result = RemoteDocumentDiff()
        let order = ElementChanges.between(keyed: old.pages.map { ($0.id, $0) }, new.pages.map { ($0.id, $0) })
        result.addedPages = order.added
        result.removedPages = order.removed
        result.pageOrderChanged = order.reordered
        var oldPages: [String: StudyPage] = [:]
        for page in old.pages where oldPages[page.id] == nil { oldPages[page.id] = page }
        var seen: Set<String> = []
        for page in new.pages where seen.insert(page.id).inserted {
            guard let before = oldPages[page.id], before != page else { continue }
            let change = PageChanges.between(before, page)
            if !change.isEmpty { result.pages.append(change) }
        }
        result.titleChanged = old.title != new.title
        result.subjectChanged = old.subject != new.subject
        var keys: Set<String> = []
        for (key, value) in new.extra where old.extra[key] != value { keys.insert(key) }
        for key in old.extra.keys where new.extra[key] == nil { keys.insert(key) }
        result.changedExtraKeys = keys.sorted()
        return result
    }
}

// MARK: 元に戻す履歴

/// 編集画面が自分で元に戻す履歴に入れる、部品の操作の種類（ページごと。線は PencilKit が入れる）。
enum UndoElementKind: String, Sendable, CaseIterable {
    case imageNotes
    case stickers
    case textNotes
}

/// 元に戻す履歴の目印（どのページの、どの種類の操作か）。
struct UndoTouch: Hashable, Sendable {
    let pageID: String
    let kind: UndoElementKind
}

/// 届いた変更に合わせて、元に戻す履歴から外すもの。
struct RemoteUndoDecision: Equatable, Sendable {
    /// ページの操作（追加・削除・並べ替え・複製など。ページの一覧を丸ごと戻す）を外す。
    var dropPageOperations = false
    /// 外す「ページ × 種類」の操作。
    var dropElements: Set<UndoTouch> = []
    /// 線の履歴（PencilKit のキャンバスごと）が使えなくなるページ（絵を作り直す・消えたページ）。
    var dropInkPages: Set<String> = []

    var isEmpty: Bool { !dropPageOperations && dropElements.isEmpty && dropInkPages.isEmpty }
}

/// 元に戻す履歴のどれを外すかを決める（画面に触らない。テストできるように分けてある）。
///
/// 編集画面の部品の操作は「そのページのその種類の一覧を、前の一覧に戻す」ので、届いた変更が同じページの
/// 同じ種類を変えていたら、戻すと届いた変更まで消してしまう（ほかの端末でも消える）。そういう操作だけを外す。
/// - 部品の操作: 届いた変更がそのページの同じ種類を変えた・そのページが消えた時だけ外す。
/// - ページの操作: ページの一覧を丸ごと戻すので、ページかノートの項目が少しでも変わったら外す。
/// - 線: 線が変わったページは絵を作り直すので、そのページの線の履歴は使えない（消えたページも）。
///   ほかのページの線の履歴は、キャンバスがそのままなので残る。
enum RemoteUndoPolicy {
    static func decide(_ diff: RemoteDocumentDiff, touched: Set<UndoTouch>, hasPageOperations: Bool) -> RemoteUndoDecision {
        var decision = RemoteUndoDecision()
        guard !diff.isEmpty else { return decision }
        decision.dropPageOperations = hasPageOperations && (diff.touchesPages || !diff.changedExtraKeys.isEmpty)
        let removed = Set(diff.removedPages)
        for touch in touched {
            if removed.contains(touch.pageID) {
                decision.dropElements.insert(touch)
                continue
            }
            guard let change = diff.changes(for: touch.pageID) else { continue }
            let conflicts: Bool
            switch touch.kind {
            case .imageNotes: conflicts = !change.imageNotes.isEmpty
            case .stickers: conflicts = !change.stickers.isEmpty
            case .textNotes: conflicts = !change.textNotes.isEmpty
            }
            if conflicts { decision.dropElements.insert(touch) }
        }
        decision.dropInkPages = diff.rebuildPageIDs.union(removed)
        return decision
    }
}

/// 元に戻す履歴の目印の持ち主。中身は無い（UndoManager の target にするだけ）。
final class PageUndoToken: Sendable {
    init() {}
}

/// 編集画面が元に戻す履歴に入れた操作を、目印ごとに覚える。
/// 部品の操作は「ページ × 種類」ごとの目印（PageUndoToken）を target にして入れ、届いた変更とぶつかる目印の
/// 操作だけを `removeAllActions(withTarget:)` で外す。ページの操作は編集画面そのものを target にする。
@MainActor
final class RemoteUndoTracker {
    private var tokens: [UndoTouch: PageUndoToken] = [:]
    /// 目印を配った（その操作が履歴にあるかもしれない）「ページ × 種類」。
    var touched: Set<UndoTouch> { Set(tokens.keys) }
    /// ページの操作を履歴に入れたか。
    private(set) var hasPageOperations = false

    init() {}

    /// この「ページ × 種類」の操作を入れる時の target。
    func token(pageID: String, kind: UndoElementKind) -> PageUndoToken {
        let touch = UndoTouch(pageID: pageID, kind: kind)
        if let existing = tokens[touch] { return existing }
        let made = PageUndoToken()
        tokens[touch] = made
        return made
    }

    /// ページの操作を入れた。
    func notePageOperation() {
        hasPageOperations = true
    }

    /// 履歴を全部捨てた。
    func reset() {
        tokens.removeAll()
        hasPageOperations = false
    }

    /// 決めたものを履歴から外す。ページの操作は pageOperationTarget を target にした操作。
    func prune(_ decision: RemoteUndoDecision, in undoManager: UndoManager, pageOperationTarget: AnyObject) {
        if decision.dropPageOperations {
            undoManager.removeAllActions(withTarget: pageOperationTarget)
            hasPageOperations = false
        }
        for touch in decision.dropElements {
            guard let token = tokens.removeValue(forKey: touch) else { continue }
            undoManager.removeAllActions(withTarget: token)
        }
    }
}
