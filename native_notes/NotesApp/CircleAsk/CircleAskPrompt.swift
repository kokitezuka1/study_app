import CoreGraphics
import Foundation

// 「囲んで質問」の依頼文（純粋な関数。単体テストする）と、AI への問い合わせ。
//
// 1問目: 切り抜いた絵（JPEG 1枚）と、端末で読んだ文字・ページの文脈を付けて会話を始める。
// 2問目から: サーバーが会話を覚えていれば質問だけ（followup）を送る。覚えていなければ（409）絵と履歴を付けて送り直す。
// 会話の鍵は囲むたびに新しくする（前の囲みの話と混ざらない）。

/// すぐ押せる質問。
enum CircleAskQuick: String, CaseIterable, Sendable {
    case explain
    case solve
    case summarize
    case translate
    case quiz

    /// ボタンの文字。
    var title: String {
        switch self {
        case .explain: "わかりやすく説明"
        case .solve: "解き方を教えて"
        case .summarize: "要点をまとめる"
        case .translate: "英語↔日本語"
        case .quiz: "確認問題を作る"
        }
    }

    var symbol: String {
        switch self {
        case .explain: "lightbulb"
        case .solve: "list.number"
        case .summarize: "list.bullet.rectangle"
        case .translate: "character.bubble"
        case .quiz: "checkmark.circle"
        }
    }

    /// AI に送る質問。cropText（囲みの中の文字）で、訳す向きを決める。
    nonisolated func instruction(cropText: String) -> String {
        switch self {
        case .explain:
            return "囲んだ部分を、わかりやすく説明してください。大事な用語は**太字**にし、必要なら身近な例えを1つ使ってください。"
        case .solve:
            return "囲んだ問題の解き方を、順を追って教えてください。最初に方針、次に手順（途中の式や考え方も）、"
                + "最後に答えと確かめ方を書いてください。"
        case .summarize:
            return "囲んだ部分の要点を、3〜5個の箇条書きでまとめてください。"
        case .translate:
            let text = cropText.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty {
                return "囲んだ部分が英語なら日本語に、日本語なら英語に訳してください。大事な語句や文法の注意点も短く添えてください。"
            }
            let target = AITranslationService.target(for: text)
            return "囲んだ部分を\(target)に訳してください。大事な語句や文法の注意点も短く添えてください。"
        case .quiz:
            return "囲んだ部分の理解を確かめる問題を3問作ってください。問題を先に並べ、答えと短い解説は最後の"
                + "「答え」の見出しの下にまとめてください。"
        }
    }
}

/// AI に渡す材料（切り抜いた所の文字と、ページの文脈）。
struct CircleAskMaterial: Equatable, Sendable {
    var context: CircleAskPageContext
    /// 切り抜いた絵を Vision で読んだ文字。
    var ocrText: String
    /// 枠の中のテキストボックス・もう読んである文字（host から）。
    var itemsText: String
    /// 絵を送れるか（作れなかったときは文字だけで聞く）。
    var hasImage: Bool
    /// 囲んだ線の外を薄くしたか。
    var fadedOutside: Bool

    /// 囲みの中の文字（カードの表・訳す向きに使う）。テキストボックス・読んである文字を先に、無ければ Vision の文字。
    var cropText: String {
        let items = itemsText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !items.isEmpty { return items }
        return ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum CircleAskPrompt {
    /// 囲みの中の文字の上限（文字数）。
    static let cropTextLimit = 2000
    /// ページの文脈の上限（文字数）。
    static let contextLimit = 1500

    /// 前後の空白を取り、limit 文字より長ければ切って「…」を付ける。
    nonisolated static func trimmed(_ text: String, limit: Int) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > limit else { return t }
        return String(t.prefix(max(0, limit))) + "…"
    }

    /// 1問目の依頼文（絵と文字の説明・質問）。
    nonisolated static func firstPrompt(material: CircleAskMaterial, question: String) -> String {
        let c = material.context
        let title = c.noteTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "ノート" : c.noteTitle
        var lines: [String] = []
        var where_ = "ノート「\(title)」"
        if !c.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { where_ += "（\(c.subject)）" }
        where_ += "の\(c.pageNumber)ページ目（全\(c.pageCount)ページ）"
        if material.hasImage {
            var sentence = "添付画像は、生徒が勉強中の\(where_)から、生徒が指やペンで囲んだ部分を切り抜いたものです。"
            if material.fadedOutside { sentence += "囲みの外側は薄くしてあります。" }
            lines.append(sentence)
        } else {
            lines.append("生徒が勉強中の\(where_)で、生徒が指やペンで囲んだ部分についての質問です（画像は送れませんでした。下の文字をもとに答えてください）。")
        }
        lines.append("この囲んだ部分についての質問に、日本語で、高校生にわかるように答えてください。"
            + "見出しや箇条書きは Markdown で書き、前置きは書かないでください。"
            + "画像や文字から読み取れないことは推測で断定せず、分からないと正直に書いてください。")

        let items = trimmed(material.itemsText, limit: cropTextLimit)
        let ocr = trimmed(material.ocrText, limit: cropTextLimit)
        if !items.isEmpty {
            lines.append("")
            lines.append("囲みの中のテキストボックス・手書きの文字:")
            lines.append(items)
        }
        if !ocr.isEmpty, ocr != items {
            lines.append("")
            lines.append("端末で読み取った囲みの中の文字（誤りを含むことがあります）:")
            lines.append(ocr)
        }
        let context = trimmed(c.pageText, limit: contextLimit)
        if !context.isEmpty {
            lines.append("")
            lines.append("参考: このページ全体の文字（前後の文脈。囲みの外も含む。誤りを含むことがあります）:")
            lines.append(context)
        }
        lines.append("")
        lines.append("質問: \(question)")
        return lines.joined(separator: "\n")
    }

    /// 2問目からの依頼文（サーバーが会話を覚えているとき）。
    nonisolated static func followupPrompt(question: String) -> String {
        "\(question)\n\n(前と同じ囲んだ部分について。日本語で、高校生にわかるように。)"
    }

    /// 会話の鍵。囲むたびに nonce を変える（同じ囲みの続きの質問だけが同じ会話になる）。
    nonisolated static func sessionKey(noteID: String, pageID: String, rect: CGRect, nonce: String) -> String {
        let r = [rect.minX, rect.minY, rect.width, rect.height].map { String(Int($0.rounded())) }.joined(separator: ",")
        return "circle:\(noteID):\(AIClient.sha1Short("\(pageID)|\(r)|\(nonce)"))"
    }

    /// 送る依頼。fresh のときは会話を新しく始め、絵と（あれば）これまでの履歴を付ける。
    nonisolated static func request(
        material: CircleAskMaterial,
        history: [AIHistoryTurn],
        question: String,
        images: [Data],
        session: String,
        fresh: Bool,
        model: AIGenerateRequest.Model? = nil
    ) -> AIGenerateRequest {
        var request = AIGenerateRequest(prompt: firstPrompt(material: material, question: question))
        request.model = model
        request.followup = followupPrompt(question: question)
        request.session = session
        request.stream = true
        request.lean = true
        request.fresh = fresh
        request.images = fresh ? images : []
        if fresh { request.history = history }
        request.timeout = 240
        return request
    }

    /// カードの表。すぐ押せる質問なら囲みの中の文字（無ければ質問の名前）、自分で書いた質問なら質問と囲みの中の文字。
    nonisolated static func cardFront(question: String, quick: CircleAskQuick?, cropText: String) -> String {
        let crop = trimmed(cropText.replacingOccurrences(of: "\n", with: " "), limit: 120)
        if let quick {
            return crop.isEmpty ? quick.title : crop
        }
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        return crop.isEmpty ? q : "\(q)\n「\(crop)」"
    }

    /// Markdown の答えを、テキストボックス・カードに入れる素の文字にする（見出し・太字・コードの印を外し、箇条書きは「・」）。
    nonisolated static func plainText(_ markdown: String) -> String {
        var out: [String] = []
        for raw in markdown.components(separatedBy: "\n") {
            var line = raw
            let indent = String(line.prefix { $0 == " " })
            var body = line.trimmingCharacters(in: .whitespaces)
            if body.hasPrefix("#") {
                while body.hasPrefix("#") { body.removeFirst() }
                body = body.trimmingCharacters(in: .whitespaces)
            } else if body.hasPrefix("- ") || body.hasPrefix("* ") {
                body = "・" + String(body.dropFirst(2))
            }
            for mark in ["**", "__", "`"] {
                body = body.replacingOccurrences(of: mark, with: "")
            }
            line = body.isEmpty ? "" : indent + body
            out.append(line)
        }
        // 続いた空行は1つにまとめる。
        var result: [String] = []
        for line in out {
            if line.isEmpty, result.last?.isEmpty ?? true { continue }
            result.append(line)
        }
        while result.last?.isEmpty == true { result.removeLast() }
        return result.joined(separator: "\n")
    }
}

/// 「囲んで質問」の問い合わせ。
struct CircleAskService: Sendable {
    let client: AIClient

    /// 質問して答えを受け取る。onPartial には書かれていく途中の答え（それまでの全文）を渡す（裏のスレッドから）。
    /// firstTurn なら会話を始める（絵を付ける）。サーバーが会話を覚えていなければ絵と履歴を付けて送り直す。
    func ask(
        material: CircleAskMaterial,
        history: [AIHistoryTurn],
        question: String,
        images: [Data],
        session: String,
        firstTurn: Bool,
        model: AIGenerateRequest.Model? = nil,
        onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        guard client.settings.hasAI else { throw AIError.notConfigured }
        func send(_ fresh: Bool) async throws -> String {
            let request = CircleAskPrompt.request(
                material: material, history: history, question: question,
                images: images, session: session, fresh: fresh, model: model
            )
            return try await client.generateStream(request, onDelta: onPartial)
        }
        let text: String
        do {
            text = try await send(firstTurn)
        } catch AIError.sessionExpired {
            text = try await send(true)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
