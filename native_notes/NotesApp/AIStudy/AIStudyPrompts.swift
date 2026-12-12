import Foundation

// AI への依頼文と、答えの読み取り。今のアプリ（claude_service.dart）と同じ文・同じ JSON の形。
// どれも純粋な関数（画面にもネットにも触れない）なので、テストで確かめる。

/// AI に作らせるカード1枚（今のアプリの ChatCardDraft と同じ形: front・back・point・kind・choices）。
struct AICardDraft: Equatable, Sendable {
    var front: String
    var back: String
    var point = ""
    /// word / qa / choice
    var kind = "qa"
    var choices: [String] = []

    static let kinds: Set<String> = ["word", "qa", "choice"]

    init(front: String, back: String, point: String = "", kind: String = "qa", choices: [String] = []) {
        self.front = front
        self.back = back
        self.point = point
        self.kind = kind
        self.choices = choices
    }

    /// ChatCardDraft.fromJson と同じ。表か裏が空なら nil。kind が無ければ、選択肢が2つ以上で choice、ほかは qa。
    init?(json: JSONValue) {
        guard let o = json.objectValue else { return nil }
        func str(_ k: String) -> String { o[k]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let front = str("front")
        let back = str("back").isEmpty ? str("answer") : str("back")
        guard !front.isEmpty, !back.isEmpty else { return nil }
        let choices = (o["choices"]?.arrayValue ?? [])
            .compactMap { $0.textValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let kind = Self.kinds.contains(str("kind")) ? str("kind") : (choices.count >= 2 ? "choice" : "qa")
        self.init(front: front, back: back, point: str("point"), kind: kind, choices: kind == "choice" ? choices : [])
    }
}

enum AIStudyPrompts {
    // MARK: 形の例（schema）

    static let quizSchema = "{\"quizzes\": [{\"question\": \"問題文\", \"choices\": [\"選択肢1\", \"選択肢2\", "
        + "\"選択肢3\", \"選択肢4\"], \"correctIndex\": 正解の0始まりの番号, \"explanation\": \"解説\"}]}"
    static let writtenSchema = "{\"questions\": [{\"question\": \"問題文\", \"modelAnswer\": \"模範解答\", "
        + "\"rubric\": [\"要点1\", \"要点2\"]}]}"
    static let gradingSchema = "{\"score\": 0から100の整数, \"feedback\": \"添削コメント\"}"
    static let cardSchema = "{\"cards\": [{\"front\": \"表(問い・単語)\", \"back\": \"裏(答え)\", "
        + "\"point\": \"覚え方(省略可)\", \"kind\": \"qa\", \"choices\": []}]}"

    /// 「教科未設定」を補った教科の名前。
    static func subjectLabel(_ subject: String) -> String {
        subject.isEmpty ? "教科未設定" : subject
    }

    // MARK: 4択問題

    /// 1冊のノートの苦手から作るときの最初の文（generateQuizFromWeakPoints）。
    static func documentQuizIntro(title: String, subject: String) -> String {
        "暗記プリント「\(title)」(\(subjectLabel(subject)))について、学習者向けの4択問題を5問作成してください。"
    }

    /// グループ（複数のノート）をまたいで作るときの最初の文（generateQuizForGroup）。
    static func groupQuizIntro(group: String) -> String {
        "グループ「\(group)」に含まれる複数のプリントの内容を横断して、学習者向けの4択問題を8問作成してください。"
    }

    /// 4択問題の依頼文（_buildQuizPrompt と同じ）。
    static func quizPrompt(intro: String, hasImages: Bool, weakItems: [AIQuizItem], difficultyHint: String) -> String {
        var out = intro + "\n"
        out += "各問題には選択肢を4つ用意し、そのうち1つだけが正解になるようにしてください。"
            + "紛らわしいが明確に誤りと言える選択肢にし、正解の位置は問題ごとにばらつかせてください。\n"
        if hasImages {
            out += "添付の画像は、暗記マーカー・付箋(隠して覚える範囲)のうち特に間違えた回数が"
                + "多い箇所を含むプリントです。画像を見て隠されている内容を読み取り、同じ範囲を対象にした"
                + "類似問題を作成してください。\n"
        }
        if !weakItems.isEmpty {
            out += "また、以前AIが作成した類似問題のうち、次の問題は正答率が低く苦手な分野です。"
                + "同じ分野を重点的に、ただし文章や選択肢が重複しないよう新しい問題を作成してください:\n"
            for item in weakItems.prefix(10) {
                out += "- 問題: \(item.question) / 正解: \(item.correctAnswer)\n"
            }
        }
        if !difficultyHint.isEmpty {
            out += difficultyHint + "\n"
        }
        return out
    }

    /// これまでの正答率から、難しさの調整の一文を作る（_difficultyHint）。5問未満なら空。
    static func difficultyHint(_ history: [AIQuizItem]) -> String {
        let total = history.reduce(0) { $0 + $1.correctCount + $1.wrongCount }
        guard total >= 5 else { return "" }
        let correct = history.reduce(0) { $0 + $1.correctCount }
        let rate = Double(correct) / Double(total)
        let percent = Int((rate * 100).rounded())
        if rate >= 0.8 {
            return "これまでの正答率が高い(直近\(total)問中\(percent)%正解)ので、応用的でやや難しい問題を増やしてください。"
        }
        if rate <= 0.4 {
            return "これまでの正答率が低い(直近\(total)問中\(percent)%正解)ので、基礎に立ち返った易しい問題を中心にしてください。"
        }
        return ""
    }

    // MARK: 記述問題

    /// 記述問題の依頼文（generateWrittenQuestions）。
    static func writtenPrompt(title: String, subject: String, count: Int = 5) -> String {
        "暗記プリント「\(title)」(\(subjectLabel(subject)))の添付画像の内容を読み取り、学習者向けの記述式(自由記述)の問題を\(count)問作成してください。\n"
            + "選択肢は作らないでください。用語を答えさせる問題だけでなく、理由や説明を求める問題も混ぜてください。\n"
            + "各問題には模範解答と、採点時に確認すべき要点(2〜4個)も付けてください。\n"
            + "画像に書かれていない内容を問う問題は作らないでください。\n"
    }

    /// 添削の依頼文（gradeWrittenAnswer）。画像は送らず文字だけで採点する。
    static func gradingPrompt(question: String, modelAnswer: String, rubric: [String], userAnswer: String) -> String {
        var out = "あなたは採点者です。次の問題・模範解答・採点ポイントをもとに、"
            + "生徒の解答を100点満点で採点し、先生が赤ペンを入れるように具体的な"
            + "添削コメントを日本語で書いてください(合っている点・誤り・不足点)。\n"
        out += "表現が模範解答と違っても、意味が合っていれば正解として扱ってください。\n"
        out += "問題: \(question)\n"
        out += "模範解答: \(modelAnswer)\n"
        if !rubric.isEmpty {
            out += "採点ポイント: \(rubric.joined(separator: " / "))\n"
        }
        out += "生徒の解答: \(userAnswer)\n"
        return out
    }

    // MARK: 単語帳のカード

    /// ページの絵から単語帳のカードを作らせる依頼文。今のアプリではノートの AI（チャット）が
    /// add_cards で作っていた形（front・back・point・kind・choices）を、そのまま JSON で返させる。
    static func cardPrompt(title: String, subject: String, target: String, count: Int = 10) -> String {
        "暗記プリント「\(title)」(\(subjectLabel(subject)))の\(target)の添付画像(印刷と手書きの書き込み)を読み取り、"
            + "暗記用の単語帳カードを\(count)枚まで作成してください。\n"
            + "表(front)は問い・単語、裏(back)は答えにして、1枚に1つのことだけを問うてください。\n"
            + "kind は、単語と意味なら word、問いと答えなら qa、選択肢から選ばせるなら choice にしてください"
            + "(choice のときだけ choices に選択肢を入れ、back は正解の選択肢と同じ文字にする)。\n"
            + "覚え方のコツがあれば point に短く書いてください(無ければ空)。\n"
            + "手書きで書き込まれた答えや強調は、試験で問われやすい重要事項として扱ってください。\n"
            + "画像に書かれていない内容のカードは作らないでください。\n"
    }

    // MARK: 答えの読み取り

    /// 答えの中から JSON のオブジェクトを取り出す（前後の文やコードブロックは無視。parseJsonObject）。
    static func parseJSONObject(_ text: String) throws -> [String: JSONValue] {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else {
            throw AIStudyError.unreadableAnswer
        }
        let body = String(text[start...end])
        guard let data = body.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              let object = value.objectValue else {
            throw AIStudyError.unreadableAnswer
        }
        return object
    }

    /// 4択問題（問題文が空、選択肢が2つ未満のものは捨てる）。
    static func parseQuiz(_ text: String, now: Date = Date()) throws -> [AIQuizItem] {
        let json = try parseJSONObject(text)
        return (json["quizzes"]?.arrayValue ?? [])
            .compactMap { $0.objectValue.flatMap { AIQuizItem(aiJSON: $0, now: now) } }
            .filter { !$0.question.isEmpty && $0.choices.count >= 2 }
    }

    /// 記述問題（問題文か模範解答が空のものは捨てる）。
    static func parseWritten(_ text: String, now: Date = Date()) throws -> [AIWrittenItem] {
        let json = try parseJSONObject(text)
        return (json["questions"]?.arrayValue ?? [])
            .compactMap { $0.objectValue.map { AIWrittenItem(aiJSON: $0, now: now) } }
            .filter { !$0.question.isEmpty && !$0.modelAnswer.isEmpty }
    }

    /// 採点（点数は0〜100に収める。無ければ0点）。
    static func parseGrading(_ text: String) throws -> AIGradingResult {
        let json = try parseJSONObject(text)
        let raw = json["score"]?.intValue ?? json["score"]?.stringValue.flatMap { Int($0) } ?? 0
        let score = min(max(raw, 0), 100)
        return AIGradingResult(score: score, feedback: json["feedback"]?.stringValue ?? "")
    }

    /// カード（表か裏が空のものは捨てる。同じ表のカードは1枚だけ）。
    static func parseCards(_ text: String) throws -> [AICardDraft] {
        let json = try parseJSONObject(text)
        var seen: Set<String> = []
        return (json["cards"]?.arrayValue ?? []).compactMap { AICardDraft(json: $0) }.filter { seen.insert($0.front).inserted }
    }
}
