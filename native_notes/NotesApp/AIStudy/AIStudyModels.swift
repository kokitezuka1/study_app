import Foundation

// AI が作った問題（4択・記述）と、その記録。今のアプリ（models.dart の AiQuizItem・AiQuizBatch・
// AiWrittenItem・AiWrittenBatch）と同じキーで、ノートの JSON の `aiQuizzes`・`aiWritten` に入れる。
// このアプリの StudyDocument はまだこの項目を持たないので、`extra`（知らない項目）の中を読み書きする。
// 知らない項目は読んだまま書き戻す。

/// 記述問題で、この点数以上を正解とする（今のアプリの aiWrittenCorrectThreshold）。
let aiWrittenCorrectThreshold = 70

/// FlutterJSON（ノートの extra）と JSONValue（カードの形）を行き来する。
enum AIStudyJSON {
    static func value(_ v: FlutterJSON) -> JSONValue {
        switch v {
        case .null: .null
        case .bool(let b): .bool(b)
        case .number(let n): .number(n)
        case .string(let s): .string(s)
        case .array(let a): .array(a.map(value))
        case .object(let o): .object(o.mapValues(value))
        }
    }

    static func flutter(_ v: JSONValue) -> FlutterJSON {
        switch v {
        case .null: .null
        case .bool(let b): .bool(b)
        case .number(let n): .number(n)
        case .string(let s): .string(s)
        case .array(let a): .array(a.map(flutter))
        case .object(let o): .object(o.mapValues(flutter))
        }
    }

    static func date(_ v: JSONValue?) -> Date? {
        guard let text = v?.stringValue else { return nil }
        return NoteJSON.parseDate(text)
    }

    static func dateValue(_ d: Date?) -> JSONValue {
        guard let d else { return .null }
        return .string(NoteJSON.formatUTC(d))
    }
}

/// AI が作った4択問題1問（AiQuizItem）。答えた回数も持ち、次の問題づくりで苦手分野として使う。
struct AIQuizItem: Equatable, Identifiable, Sendable {
    var id: String
    var question: String
    var choices: [String]
    var correctIndex: Int
    var explanation: String
    var createdAt: Date
    var correctCount = 0
    var wrongCount = 0
    var lastWrong = false
    var lastReviewedAt: Date?
    var extra: [String: JSONValue] = [:]

    static let knownKeys: Set<String> = ["id", "q", "choices", "ci", "exp", "created", "ok", "ng", "lw", "at"]

    init(id: String = NoteID.make(), question: String, choices: [String], correctIndex: Int,
         explanation: String = "", createdAt: Date = Date()) {
        self.id = id
        self.question = question
        self.choices = choices
        self.correctIndex = correctIndex
        self.explanation = explanation
        self.createdAt = createdAt
    }

    /// 正解の選択肢（番号が範囲外なら空）。
    var correctAnswer: String {
        correctIndex >= 0 && correctIndex < choices.count ? choices[correctIndex] : ""
    }

    /// AI の生の答え（question・choices・correctIndex・explanation）から作る（AiQuizItem.fromAiJson）。
    /// 番号が範囲外なら0にする。choices が無ければ nil。
    init?(aiJSON o: [String: JSONValue], now: Date = Date()) {
        guard let list = o["choices"]?.arrayValue else { return nil }
        let choices = list.compactMap { $0.textValue }
        var index = o["correctIndex"]?.intValue ?? 0
        if index < 0 || index >= choices.count { index = 0 }
        self.init(question: o["question"]?.stringValue ?? "", choices: choices, correctIndex: index,
                  explanation: o["explanation"]?.stringValue ?? "", createdAt: now)
    }

    /// 保存した形（AiQuizItem.fromJson）。id が無ければ nil。
    init?(json: JSONValue) {
        guard let o = json.objectValue, let id = o["id"]?.stringValue else { return nil }
        self.id = id
        question = o["q"]?.stringValue ?? ""
        choices = (o["choices"]?.arrayValue ?? []).compactMap { $0.textValue }
        correctIndex = o["ci"]?.intValue ?? 0
        explanation = o["exp"]?.stringValue ?? ""
        createdAt = AIStudyJSON.date(o["created"]) ?? Date()
        correctCount = o["ok"]?.intValue ?? 0
        wrongCount = o["ng"]?.intValue ?? 0
        lastWrong = o["lw"]?.boolValue ?? false
        lastReviewedAt = AIStudyJSON.date(o["at"])
        extra = o.filter { !Self.knownKeys.contains($0.key) }
    }

    var json: JSONValue {
        var o = extra.filter { !Self.knownKeys.contains($0.key) }
        o["id"] = .string(id)
        o["q"] = .string(question)
        o["choices"] = .array(choices.map { .string($0) })
        o["ci"] = .number(Double(correctIndex))
        o["exp"] = .string(explanation)
        o["created"] = AIStudyJSON.dateValue(createdAt)
        o["ok"] = .number(Double(correctCount))
        o["ng"] = .number(Double(wrongCount))
        o["lw"] = .bool(lastWrong)
        o["at"] = AIStudyJSON.dateValue(lastReviewedAt)
        return .object(o)
    }

    /// 答えを記録する（DocumentController.recordAiAnswer と同じ）。
    mutating func record(correct: Bool, now: Date = Date()) {
        if correct { correctCount += 1 } else { wrongCount += 1 }
        lastWrong = !correct
        lastReviewedAt = now
    }

    /// 結果の画面などに出す短い名前（14文字まで）。
    var shortLabel: String { AIStudyText.shortLabel(question) }
}

/// AI に1回でまとめて作らせた4択問題のセット（AiQuizBatch）。
struct AIQuizBatch: Equatable, Identifiable, Sendable {
    var id: String
    var createdAt: Date
    var items: [AIQuizItem]
    var extra: [String: JSONValue] = [:]

    static let knownKeys: Set<String> = ["id", "created", "items"]

    init(id: String = NoteID.make(), createdAt: Date = Date(), items: [AIQuizItem]) {
        self.id = id
        self.createdAt = createdAt
        self.items = items
    }

    init?(json: JSONValue) {
        guard let o = json.objectValue, let id = o["id"]?.stringValue else { return nil }
        self.id = id
        createdAt = AIStudyJSON.date(o["created"]) ?? Date()
        items = (o["items"]?.arrayValue ?? []).compactMap { AIQuizItem(json: $0) }
        extra = o.filter { !Self.knownKeys.contains($0.key) }
    }

    var json: JSONValue {
        var o = extra.filter { !Self.knownKeys.contains($0.key) }
        o["id"] = .string(id)
        o["created"] = AIStudyJSON.dateValue(createdAt)
        o["items"] = .array(items.map(\.json))
        return .object(o)
    }
}

/// AI が作った記述問題1問（AiWrittenItem）。最新の1回分の解答・点数・添削だけを持つ。
struct AIWrittenItem: Equatable, Identifiable, Sendable {
    var id: String
    var question: String
    var modelAnswer: String
    var rubric: [String] = []
    var createdAt: Date
    var userAnswer: String?
    var score: Int?
    var feedback: String?
    var correctCount = 0
    var wrongCount = 0
    var lastWrong = false
    var lastReviewedAt: Date?
    var extra: [String: JSONValue] = [:]

    static let knownKeys: Set<String> = ["id", "q", "ma", "rub", "created", "ua", "sc", "fb", "ok", "ng", "lw", "at"]

    init(id: String = NoteID.make(), question: String, modelAnswer: String, rubric: [String] = [], createdAt: Date = Date()) {
        self.id = id
        self.question = question
        self.modelAnswer = modelAnswer
        self.rubric = rubric
        self.createdAt = createdAt
    }

    /// AI の生の答え（question・modelAnswer・rubric）から作る（AiWrittenItem.fromAiJson）。
    init(aiJSON o: [String: JSONValue], now: Date = Date()) {
        self.init(
            question: o["question"]?.stringValue ?? "",
            modelAnswer: o["modelAnswer"]?.stringValue ?? "",
            rubric: (o["rubric"]?.arrayValue ?? []).compactMap { $0.textValue },
            createdAt: now
        )
    }

    init?(json: JSONValue) {
        guard let o = json.objectValue, let id = o["id"]?.stringValue else { return nil }
        self.id = id
        question = o["q"]?.stringValue ?? ""
        modelAnswer = o["ma"]?.stringValue ?? ""
        rubric = (o["rub"]?.arrayValue ?? []).compactMap { $0.textValue }
        createdAt = AIStudyJSON.date(o["created"]) ?? Date()
        userAnswer = o["ua"]?.stringValue
        score = o["sc"]?.intValue
        feedback = o["fb"]?.stringValue
        correctCount = o["ok"]?.intValue ?? 0
        wrongCount = o["ng"]?.intValue ?? 0
        lastWrong = o["lw"]?.boolValue ?? false
        lastReviewedAt = AIStudyJSON.date(o["at"])
        extra = o.filter { !Self.knownKeys.contains($0.key) }
    }

    var json: JSONValue {
        var o = extra.filter { !Self.knownKeys.contains($0.key) }
        o["id"] = .string(id)
        o["q"] = .string(question)
        o["ma"] = .string(modelAnswer)
        o["rub"] = .array(rubric.map { .string($0) })
        o["created"] = AIStudyJSON.dateValue(createdAt)
        o["ua"] = userAnswer.map { .string($0) } ?? .null
        o["sc"] = score.map { .number(Double($0)) } ?? .null
        o["fb"] = feedback.map { .string($0) } ?? .null
        o["ok"] = .number(Double(correctCount))
        o["ng"] = .number(Double(wrongCount))
        o["lw"] = .bool(lastWrong)
        o["at"] = AIStudyJSON.dateValue(lastReviewedAt)
        return .object(o)
    }

    /// 添削の結果を記録する（DocumentController.recordWrittenAnswer と同じ）。
    mutating func record(answer: String, score: Int, feedback: String, now: Date = Date()) {
        userAnswer = answer
        self.score = score
        self.feedback = feedback
        let correct = score >= aiWrittenCorrectThreshold
        if correct { correctCount += 1 } else { wrongCount += 1 }
        lastWrong = !correct
        lastReviewedAt = now
    }

    var shortLabel: String { AIStudyText.shortLabel(question) }
}

/// AI に1回でまとめて作らせた記述問題のセット（AiWrittenBatch）。
struct AIWrittenBatch: Equatable, Identifiable, Sendable {
    var id: String
    var createdAt: Date
    var items: [AIWrittenItem]
    var extra: [String: JSONValue] = [:]

    static let knownKeys: Set<String> = ["id", "created", "items"]

    init(id: String = NoteID.make(), createdAt: Date = Date(), items: [AIWrittenItem]) {
        self.id = id
        self.createdAt = createdAt
        self.items = items
    }

    init?(json: JSONValue) {
        guard let o = json.objectValue, let id = o["id"]?.stringValue else { return nil }
        self.id = id
        createdAt = AIStudyJSON.date(o["created"]) ?? Date()
        items = (o["items"]?.arrayValue ?? []).compactMap { AIWrittenItem(json: $0) }
        extra = o.filter { !Self.knownKeys.contains($0.key) }
    }

    var json: JSONValue {
        var o = extra.filter { !Self.knownKeys.contains($0.key) }
        o["id"] = .string(id)
        o["created"] = AIStudyJSON.dateValue(createdAt)
        o["items"] = .array(items.map(\.json))
        return .object(o)
    }
}

/// 記述問題の採点（0〜100点と添削）。
struct AIGradingResult: Equatable, Sendable {
    var score: Int
    var feedback: String

    var isCorrect: Bool { score >= aiWrittenCorrectThreshold }
}

enum AIStudyText {
    /// 14文字を超えたら「…」で切る（今のアプリの _labelOf）。
    static func shortLabel(_ text: String) -> String {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.count <= 14 ? q : String(q.prefix(14)) + "…"
    }
}

/// ノートの JSON の `aiQuizzes`・`aiWritten` を読み書きする（新しいセットは先頭に入る）。
enum AIStudyRecords {
    static let quizKey = "aiQuizzes"
    static let writtenKey = "aiWritten"

    static func quizBatches(_ doc: StudyDocument) -> [AIQuizBatch] {
        guard let raw = doc.extra[quizKey] else { return [] }
        return (AIStudyJSON.value(raw).arrayValue ?? []).compactMap { AIQuizBatch(json: $0) }
    }

    static func setQuizBatches(_ batches: [AIQuizBatch], in doc: inout StudyDocument) {
        doc.extra[quizKey] = AIStudyJSON.flutter(.array(batches.map(\.json)))
    }

    static func writtenBatches(_ doc: StudyDocument) -> [AIWrittenBatch] {
        guard let raw = doc.extra[writtenKey] else { return [] }
        return (AIStudyJSON.value(raw).arrayValue ?? []).compactMap { AIWrittenBatch(json: $0) }
    }

    static func setWrittenBatches(_ batches: [AIWrittenBatch], in doc: inout StudyDocument) {
        doc.extra[writtenKey] = AIStudyJSON.flutter(.array(batches.map(\.json)))
    }

    static func addQuizBatch(_ batch: AIQuizBatch, to doc: inout StudyDocument) {
        setQuizBatches([batch] + quizBatches(doc), in: &doc)
    }

    static func deleteQuizBatch(id: String, from doc: inout StudyDocument) {
        setQuizBatches(quizBatches(doc).filter { $0.id != id }, in: &doc)
    }

    static func addWrittenBatch(_ batch: AIWrittenBatch, to doc: inout StudyDocument) {
        setWrittenBatches([batch] + writtenBatches(doc), in: &doc)
    }

    static func deleteWrittenBatch(id: String, from doc: inout StudyDocument) {
        setWrittenBatches(writtenBatches(doc).filter { $0.id != id }, in: &doc)
    }

    /// 4択問題の答えを記録する。見つかれば記録後の問題を返す。
    @discardableResult
    static func recordQuizAnswer(itemID: String, correct: Bool, in doc: inout StudyDocument, now: Date = Date()) -> AIQuizItem? {
        var batches = quizBatches(doc)
        for b in batches.indices {
            if let i = batches[b].items.firstIndex(where: { $0.id == itemID }) {
                batches[b].items[i].record(correct: correct, now: now)
                setQuizBatches(batches, in: &doc)
                return batches[b].items[i]
            }
        }
        return nil
    }

    @discardableResult
    static func recordWrittenAnswer(itemID: String, answer: String, score: Int, feedback: String,
                                    in doc: inout StudyDocument, now: Date = Date()) -> AIWrittenItem? {
        var batches = writtenBatches(doc)
        for b in batches.indices {
            if let i = batches[b].items.firstIndex(where: { $0.id == itemID }) {
                batches[b].items[i].record(answer: answer, score: score, feedback: feedback, now: now)
                setWrittenBatches(batches, in: &doc)
                return batches[b].items[i]
            }
        }
        return nil
    }
}
