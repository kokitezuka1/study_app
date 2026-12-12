import Foundation

// 学習ガイドを AI で作る（今のアプリの claude_service.dart の generateStudyGuide）。
// 作ったガイドはノートの `studyGuides`（Kobun/StudyGuide.swift の形）に足す。読む画面・一覧は Kobun/StudyGuide.swift。

/// 学習ガイドの依頼文（今のアプリと同じ文）。
enum StudyGuidePrompts {
    /// 作る範囲のページ（このページだけ／全ページの先頭から送れる枚数まで）。
    static func targetPages(_ doc: StudyDocument, scope: StudyGuide.Scope, pageIndex: Int) -> [StudyPage] {
        guard !doc.pages.isEmpty else { return [] }
        switch scope {
        case .page:
            return [doc.pages[clampedIndex(pageIndex, count: doc.pages.count)]]
        case .document:
            return Array(doc.pages.prefix(AIStudyRequest.maxImages))
        }
    }

    static func clampedIndex(_ index: Int, count: Int) -> Int {
        min(max(index, 0), max(count - 1, 0))
    }

    /// 依頼文。`pageIndex` は0始まり、`targetCount` は送るページの数。
    static func prompt(title: String, subject: String, scope: StudyGuide.Scope, pageIndex: Int, targetCount: Int) -> String {
        let target = scope == .page ? "\(pageIndex + 1)ページ目だけ" : "全\(targetCount)ページ"
        let subjectText = subject.isEmpty ? "教科未設定" : subject
        var lines: [String] = []
        lines.append("暗記プリント「\(title)」(\(subjectText))の\(target)の添付画像(印刷と手書きの書き込み)を読み取り、"
            + "学習者向けの学習ガイドをMarkdown形式で作成してください。")
        lines.append("構成: 見出し付きの要点まとめ、重要な用語の説明、想定される質問と答え(FAQ)を含めてください。")
        lines.append("手書きで書き込まれた答えや強調は、試験で問われやすい重要事項として扱ってください。")
        lines.append(scope == .page
            ? "このページだけに書かれている内容を対象にしてください。"
            : "ページをまたぐ関連事項をまとめ、必要に応じて参照ページ番号も示してください。")
        lines.append("画像に書かれていないことを付け足す場合は、補足だと分かるように書いてください。")
        lines.append("前置きや後書きの雑談は不要で、Markdown本文だけを返してください。")
        return lines.joined(separator: "\n") + "\n"
    }

    /// AI の答えから学習ガイドを作る。中身が空なら nil。
    static func guide(from text: String, scope: StudyGuide.Scope, pageIndex: Int, now: Date = Date()) -> StudyGuide? {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }
        return StudyGuide(id: NoteID.make(), content: content, createdAt: now,
                          scope: scope, pageIndex: scope == .page ? pageIndex : nil)
    }
}

extension AIStudyService {
    /// 今のページ（scope が page）か全ページの絵を読ませて、Markdown の学習ガイドを作る（generateStudyGuide）。
    /// ノートへの保存は呼ぶ側（`StudyGuide.adding`）。
    func generateStudyGuide(for doc: StudyDocument, scope: StudyGuide.Scope, pageIndex: Int,
                            now: Date = Date()) async throws -> StudyGuide {
        guard transport.isConfigured else { throw AIStudyError.notConfigured }
        let index = StudyGuidePrompts.clampedIndex(pageIndex, count: doc.pages.count)
        let pages = StudyGuidePrompts.targetPages(doc, scope: scope, pageIndex: index)
        guard !pages.isEmpty else { throw AIStudyError.noImages }
        let images = await imaging.jpegs(for: pages)
        guard !images.isEmpty else { throw AIStudyError.noImages }
        let prompt = StudyGuidePrompts.prompt(title: doc.title, subject: doc.subject, scope: scope,
                                              pageIndex: index, targetCount: pages.count)
        let text = try await transport.generate(AIStudyRequest(
            prompt: prompt, images: images, model: .fast, timeout: 600
        ))
        guard let guide = StudyGuidePrompts.guide(from: text, scope: scope, pageIndex: index, now: now) else {
            throw AIStudyError.unreadableAnswer
        }
        return guide
    }
}
