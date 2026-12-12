import Foundation

/// AI で問題・カードを作り、記述の解答を採点する（今のアプリの ClaudeService の学習の部分）。
/// 呼び方は AIStudyTransport、ページの絵は AIStudyPageImaging に任せる（どちらも差し替えられる）。
struct AIStudyService: Sendable {
    let transport: any AIStudyTransport
    let imaging: any AIStudyPageImaging

    init(transport: any AIStudyTransport, imaging: any AIStudyPageImaging) {
        self.transport = transport
        self.imaging = imaging
    }

    /// 苦手な付箋のページ（絵）と、前に作って間違えたAI問題の両方を材料に、4択問題を5問作る
    /// （generateQuizFromWeakPoints）。材料が無ければ nothingToGenerate。
    func generateQuiz(for doc: StudyDocument, now: Date = Date()) async throws -> AIQuizBatch {
        guard transport.isConfigured else { throw AIStudyError.notConfigured }
        let weakPages = AIStudyPages.weakPages(doc)
        let history = AIStudyRecords.quizBatches(doc).flatMap(\.items)
        let weakItems = history.filter { $0.wrongCount > 0 }
        guard !weakPages.isEmpty || !weakItems.isEmpty else { throw AIStudyError.nothingToGenerate }
        var images: [Data] = []
        if !weakPages.isEmpty { images = await imaging.jpegs(for: weakPages) }
        let prompt = AIStudyPrompts.quizPrompt(
            intro: AIStudyPrompts.documentQuizIntro(title: doc.title, subject: doc.subject),
            hasImages: !images.isEmpty,
            weakItems: weakItems,
            difficultyHint: AIStudyPrompts.difficultyHint(history)
        )
        let text = try await transport.generate(AIStudyRequest(
            prompt: prompt, images: images, json: true, schema: AIStudyPrompts.quizSchema, model: .fast, timeout: 360
        ))
        let items = try AIStudyPrompts.parseQuiz(text, now: now)
        guard !items.isEmpty else { throw AIStudyError.unreadableAnswer }
        return AIQuizBatch(createdAt: now, items: items)
    }

    /// 選んだページの絵から、記述問題を作る（generateWrittenQuestions）。
    func generateWritten(for doc: StudyDocument, pages: [StudyPage], count: Int = 5, now: Date = Date()) async throws -> AIWrittenBatch {
        guard transport.isConfigured else { throw AIStudyError.notConfigured }
        let images = await imaging.jpegs(for: pages)
        guard !images.isEmpty else { throw AIStudyError.noImages }
        let text = try await transport.generate(AIStudyRequest(
            prompt: AIStudyPrompts.writtenPrompt(title: doc.title, subject: doc.subject, count: count),
            images: images, json: true, schema: AIStudyPrompts.writtenSchema, model: .fast, timeout: 360
        ))
        let items = try AIStudyPrompts.parseWritten(text, now: now)
        guard !items.isEmpty else { throw AIStudyError.unreadableAnswer }
        return AIWrittenBatch(createdAt: now, items: items)
    }

    /// 記述の解答を添削する（gradeWrittenAnswer。文字だけで採点する）。
    func grade(_ item: AIWrittenItem, answer: String) async throws -> AIGradingResult {
        guard transport.isConfigured else { throw AIStudyError.notConfigured }
        let text = try await transport.generate(AIStudyRequest(
            prompt: AIStudyPrompts.gradingPrompt(question: item.question, modelAnswer: item.modelAnswer,
                                                 rubric: item.rubric, userAnswer: answer),
            json: true, schema: AIStudyPrompts.gradingSchema
        ))
        return try AIStudyPrompts.parseGrading(text)
    }

    /// 選んだページの絵から、単語帳のカードを作る。target は「3ページ目」「全5ページ」など。
    func generateCards(for doc: StudyDocument, pages: [StudyPage], target: String, count: Int = 10) async throws -> [AICardDraft] {
        guard transport.isConfigured else { throw AIStudyError.notConfigured }
        let images = await imaging.jpegs(for: pages)
        guard !images.isEmpty else { throw AIStudyError.noImages }
        let text = try await transport.generate(AIStudyRequest(
            prompt: AIStudyPrompts.cardPrompt(title: doc.title, subject: doc.subject, target: target, count: count),
            images: images, json: true, schema: AIStudyPrompts.cardSchema, model: .fast, timeout: 360
        ))
        let cards = try AIStudyPrompts.parseCards(text)
        guard !cards.isEmpty else { throw AIStudyError.unreadableAnswer }
        return cards
    }
}
