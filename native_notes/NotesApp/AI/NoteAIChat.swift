import CoreGraphics
import Foundation
import PDFKit
import UIKit

// 「ノートへの質問」と「翻訳」（今のアプリの claude_service.dart の askAboutDocument・translateText・translatePage）。
// 依頼文は今のアプリのものをそのまま使う。

// MARK: - 会話の保存（ノートの `chat`。今のアプリの ChatMessage と同じ形）

/// チャットの1件。role は "user" か "model"。
struct AIChatMessage: Equatable, Sendable {
    var role: String
    var text: String
    var createdAt: Date

    init(role: String, text: String, createdAt: Date = Date()) {
        self.role = role
        self.text = text
        self.createdAt = createdAt
    }

    var isUser: Bool { role == "user" }

    init?(json: FlutterJSON) {
        guard case .object(let o) = json else { return nil }
        var role = "user", text = "", created = Date()
        if case .string(let value)? = o["role"] { role = value }
        if case .string(let value)? = o["text"] { text = value }
        if case .string(let value)? = o["created"], let date = NoteJSON.parseDate(value) { created = date }
        self.init(role: role, text: text, createdAt: created)
    }

    var json: FlutterJSON {
        .object(["role": .string(role), "text": .string(text), "created": .string(NoteJSON.formatUTC(createdAt))])
    }
}

extension StudyDocument {
    /// ノートのチャットの履歴（今のアプリの `chat`。画像は持たない）。
    var chatHistory: [AIChatMessage] {
        get {
            guard case .array(let items)? = extra["chat"] else { return [] }
            return items.compactMap(AIChatMessage.init(json:))
        }
        set {
            extra["chat"] = .array(newValue.map(\.json))
        }
    }
}

// MARK: - AI に送るページの絵

/// ページを1枚の絵（背景・貼った画像・手書き・テキスト）にして、AI に送る JPEG を作る。
/// 今のアプリはプリントの写真だけを送っていたが、こちらは書き込みも重ねる（依頼文の「印刷と手書き」に合わせる）。
struct AIPageImageRenderer: Sendable {
    let imageDirectory: URL
    let pdfURL: URL
    let pageMapURL: URL

    /// 送る絵の長い辺（ピクセル）。
    static let maxSide = Double(AIImagePreparer.maxSide)

    /// ページごとの JPEG（読めないページは白い紙にする。番号がずれないように）。重いので裏で呼ぶ。
    nonisolated func jpegs(for pages: [StudyPage]) -> [Data] {
        let map = PDFPageMapFile.read(pageMapURL)
        let pdf = map.isEmpty ? nil : PDFDocument(url: pdfURL)
        return pages.compactMap { page in
            if let hit = AIImageCache.shared.image(for: page) { return hit }
            let pdfPage = page.usesTemplate ? nil : map[page.id].flatMap { pdf?.page(at: $0) }
            let data = autoreleasepool { render(page, pdfPage: pdfPage) }
            if let data { AIImageCache.shared.store(data, for: page) }
            return data
        }
    }

    /// 隠した層・レイヤーは描かない（AI には見えている物だけを渡す）。
    nonisolated func render(_ original: StudyPage, pdfPage sourcePDF: PDFPage?) -> Data? {
        let page = original.visibleForRendering
        let pdfPage = page.showsBackground ? sourcePDF : nil
        let width = max(1, page.imageWidth), height = max(1, page.imageHeight)
        let scale = min(1.5, Self.maxSide / max(width, height))
        let size = CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
        let pageSize = CGSize(width: width, height: height)
        let background: CGImage? = pdfPage.flatMap { PageTextIndex.renderPDF($0, imageSize: pageSize) }
            ?? PageBackgroundImage.load(page, directory: imageDirectory, maxPixel: Int(Self.maxSide * 1.5))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let imageLayer = NotePDFExporter.imageLayer(directory: imageDirectory)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            if let background {
                NotePDFExporter.drawUpright(background, in: CGRect(origin: .zero, size: size), in: context)
            }
            context.saveGState()
            context.scaleBy(x: scale, y: scale)
            imageLayer(page, context)
            NotePDFExporter.drawInk(page.strokes.filter { !$0.isMarker }, width: width, height: height, in: context)
            TextNoteDrawing.layer(page, context)
            context.restoreGState()
        }
        guard let cgImage = image.cgImage else { return nil }
        return AIImagePreparer.jpeg(from: cgImage)
    }
}

/// 一度作ったページの JPEG を覚えておく（質問のたびに作り直さない。ページの中身が変われば作り直す）。
final class AIImageCache: @unchecked Sendable {
    static let shared = AIImageCache()
    private static let limit = 60

    private let lock = NSLock()
    private var entries: [String: Data] = [:]
    private var order: [String] = []

    nonisolated static func key(_ page: StudyPage) -> String {
        var hasher = Hasher()
        hasher.combine(PageTextIndex.signature(page))
        hasher.combine(page.textNotes.map(\.text))
        hasher.combine(page.textNotes.count)
        hasher.combine(page.imageNotes.map(\.imageKey))
        hasher.combine(page.strokes.count)
        return "\(page.id)|\(hasher.finalize())"
    }

    func image(for page: StudyPage) -> Data? {
        let key = Self.key(page)
        lock.lock(); defer { lock.unlock() }
        return entries[key]
    }

    func store(_ data: Data, for page: StudyPage) {
        let key = Self.key(page)
        lock.lock(); defer { lock.unlock() }
        if entries[key] == nil { order.append(key) }
        entries[key] = data
        while order.count > Self.limit {
            entries.removeValue(forKey: order.removeFirst())
        }
    }
}

// MARK: - ノートへの質問

/// 答えを待つ間の段階（画面に出す一言を変える）。
enum NoteAIChatPhase: Sendable {
    /// ページの絵を用意している。
    case readingPages
    /// サーバーが考えている（最初の文字が届くまで）。
    case thinking
}

/// ノートの中身について質問する（出典のページ番号つき）。
struct NoteAIChatService: Sendable {
    /// 1回の依頼で送る画像の上限（サーバー側も40枚まで）。
    static let maxImages = 30
    /// 質問のつもりでノートの編集を頼まれたとき、AI が返す合図。
    static let editMarker = "[[EDIT]]"
    /// 質問モードで「アプリを操作する依頼」が来たとき、編集モードへ回すための指示（今のアプリと同じ）。
    static let editRedirect =
        "例外: 生徒がアプリの操作を頼んだ場合(ノートの文字の追加・直し・削除、ページの追加・削除・移動・複製、"
        + "ノート名の変更、付箋やマーカーの追加、暗記カードや問題の追加)は、説明も断りもせず、"
        + "「[[EDIT]]」とだけ返してください(それ以外は何も書かない)。"

    let client: AIClient
    let renderer: AIPageImageRenderer

    /// 会話の鍵（ノートとページの組み合わせごと）。今のアプリと同じ形。
    nonisolated static func sessionKey(_ document: StudyDocument) -> String {
        sessionKey(document, pages: allPages(document.pages.count))
    }

    /// 送るページの範囲ごとの会話の鍵（全体なら上と同じ鍵）。
    nonisolated static func sessionKey(_ document: StudyDocument, pages range: Range<Int>) -> String {
        let pages = document.pages[clamped(range, count: document.pages.count)]
        // 画像の無いページ（白紙・PDF）でも区別できるよう、画像のキーが空ならページの id を使う。
        let keys = pages.map { $0.imageKey.isEmpty ? $0.id : $0.imageKey }
        return "doc:\(document.id):\(AIClient.sha1Short(keys.joined(separator: ",")))"
    }

    // MARK: 送るページ（速さを優先するときは、見ているページのまわりだけ）

    /// 速さを優先するときに送るページ数。
    static let fastWindow = 8

    /// 全体（最初の30ページまで）。
    nonisolated static func allPages(_ count: Int) -> Range<Int> {
        0..<min(max(count, 0), maxImages)
    }

    nonisolated static func clamped(_ range: Range<Int>, count: Int) -> Range<Int> {
        let lower = min(max(range.lowerBound, 0), count)
        let upper = min(max(range.upperBound, lower), count)
        return lower..<upper
    }

    /// index（0から）を中心にした、速さを優先するときの範囲。
    nonisolated static func window(around index: Int, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let size = min(fastWindow, count)
        let c = min(max(index, 0), count - 1)
        let start = min(max(0, c - 2), count - size)
        return start..<(start + size)
    }

    /// ノート全体について聞いているか（まとめ・全体・すべて など）。
    nonisolated static func wantsWholeNote(_ question: String) -> Bool {
        let words = ["全体", "全部", "ぜんぶ", "全ページ", "すべて", "全て", "まとめ", "要約", "総復習", "一覧", "どのページ", "どこに書"]
        return words.contains { question.contains($0) }
    }

    /// 質問に書かれたページ番号（1から）。「3ページ」「3頁」「p.3」「P3」「3枚目」。
    nonisolated static func mentionedPages(_ question: String) -> [Int] {
        // 全角の数字だけを半角にする（カタカナは半角にしない）。
        let text = String(String.UnicodeScalarView(question.unicodeScalars.map { scalar in
            (0xFF10...0xFF19).contains(scalar.value) ? (Unicode.Scalar(scalar.value - 0xFF10 + 0x30) ?? scalar) : scalar
        }))
        let patterns = [#"(\d{1,3})\s*(?:ページ|頁|枚目|p\b)"#, #"[pP]\.?\s*(\d{1,3})"#]
        var found: [Int] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
                if let n = Int(ns.substring(with: match.range(at: 1))), n >= 1, !found.contains(n) { found.append(n) }
            }
        }
        return found
    }

    /// 今回送るページの範囲と、会話を新しく始めるか。
    /// - existing: この会話で前に送った範囲（まだ送っていなければ nil）。
    /// - hasHistory: これまでの会話があるか（無ければ必ず新しく始める）。
    nonisolated static func plan(question: String, pageCount: Int, current: Int, existing: Range<Int>?,
                                 hasHistory: Bool, speed: AIAnswerSpeed) -> (pages: Range<Int>, fresh: Bool) {
        let all = allPages(pageCount)
        guard speed == .fast, pageCount > fastWindow else {
            return (all, !hasHistory)
        }
        let mentioned = mentionedPages(question).map { $0 - 1 }.filter { $0 >= 0 && $0 < pageCount }
        let base = existing ?? window(around: current, count: pageCount)
        var wanted = base
        if wantsWholeNote(question) || mentioned.count > 1 && mentioned.contains(where: { !base.contains($0) }) {
            wanted = all
        } else if let page = mentioned.first, !base.contains(page) {
            // 前に送った範囲の外のページ: まとめて送れる幅なら広げ、無理ならそのページのまわりにする。
            let lower = min(base.lowerBound, page), upper = max(base.upperBound, page + 1)
            wanted = upper - lower <= maxImages ? lower..<upper : window(around: page, count: pageCount)
        }
        let changed = existing != nil && wanted != existing
        return (wanted, !hasHistory || changed)
    }

    nonisolated static func firstPrompt(title: String, question: String) -> String {
        "添付画像は暗記プリント「\(title)」の各ページの写真です(1枚目がページ1、"
            + "2枚目がページ2、という順番)。この内容にもとづいて、生徒からの質問に日本語で答えてください。"
            + "答えの根拠になったページ番号を必ず文中に「(2ページ目より)」のように明記してください。"
            + "画像に写っていないことは推測で答えず、分からないと正直に答えてください。\n"
            + "\(editRedirect)\n\n"
            + "質問: \(question)"
    }

    /// 一部のページだけを送るときの依頼文（何ページ目かを正しく言えるように）。
    nonisolated static func firstPrompt(title: String, question: String, pages: Range<Int>, pageCount: Int) -> String {
        if pages.lowerBound == 0 && pages.upperBound >= min(pageCount, maxImages) {
            return firstPrompt(title: title, question: question)
        }
        let a = pages.lowerBound + 1, b = pages.upperBound
        return "添付画像は暗記プリント「\(title)」(全\(pageCount)ページ)のうち、ページ\(a)〜\(b)の写真です(1枚目がページ\(a)、"
            + "2枚目がページ\(a + 1)、という順番)。この内容にもとづいて、生徒からの質問に日本語で答えてください。"
            + "答えの根拠になったページ番号を必ず文中に「(\(a)ページ目より)」のように、ノートのページ番号で明記してください。"
            + "画像に写っていないことは推測で答えず、ほかのページに書いてありそうなら、そのページ番号を書いて聞き直すよう伝えてください。\n"
            + "\(editRedirect)\n\n"
            + "質問: \(question)"
    }

    nonisolated static func followupPrompt(question: String) -> String {
        "\(question)\n\n(前と同じプリントについて。根拠のページ番号を「(2ページ目より)」のように明記する。\(editRedirect))"
    }

    /// 送る依頼。withImages のときは会話を新しく始め、画像と（あれば）これまでの履歴をつける。
    nonisolated static func request(
        document: StudyDocument,
        history: [AIChatMessage],
        question: String,
        withImages: Bool,
        images: [Data],
        pages: Range<Int>? = nil
    ) -> AIGenerateRequest {
        let range = pages ?? allPages(document.pages.count)
        var request = AIGenerateRequest(prompt: firstPrompt(title: document.title, question: question,
                                                            pages: range, pageCount: document.pages.count))
        request.followup = followupPrompt(question: question)
        request.session = sessionKey(document, pages: range)
        request.stream = true
        request.lean = true
        request.fresh = withImages
        request.images = withImages ? images : []
        if withImages {
            request.history = history.map { AIHistoryTurn(role: $0.role, text: $0.text) }
        }
        request.timeout = 300
        return request
    }

    /// 質問して答えを受け取る。onPartial には書かれていく途中の答え（それまでの全文）を渡す（裏のスレッドから）。
    /// 答えが空なら nil。2問目からは画像を送らずに続きとして聞き、サーバーが覚えていなければ画像をつけて送り直す。
    /// - pages: 送るページの範囲（nil なら全体＝最初の30ページ）。`plan` で決める。
    /// - fresh: 会話を新しく始めるか（nil なら履歴が無いとき）。
    /// - onPhase: 「ページを読み込んでいます」「考えています」の切り替わり（裏のスレッドから）。
    func ask(
        document: StudyDocument,
        history: [AIChatMessage],
        question: String,
        pages range: Range<Int>? = nil,
        fresh: Bool? = nil,
        onPhase: (@Sendable (NoteAIChatPhase) -> Void)? = nil,
        onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String? {
        guard client.settings.hasAI else { throw AIError.notConfigured }
        let span = Self.clamped(range ?? Self.allPages(document.pages.count), count: document.pages.count)
        let pages = Array(document.pages[span])
        func send(_ withImages: Bool) async throws -> String {
            if withImages { onPhase?(.readingPages) }
            let images = withImages ? renderer.jpegs(for: pages) : []
            onPhase?(.thinking)
            let request = Self.request(document: document, history: history, question: question,
                                       withImages: withImages, images: images, pages: span)
            return try await client.generateStream(request, onDelta: onPartial)
        }
        let text: String
        do {
            text = try await send(fresh ?? history.isEmpty)
        } catch AIError.sessionExpired {
            text = try await send(true)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 答えが「編集の依頼」の合図か。
    nonisolated static func isEditRedirect(_ answer: String?) -> Bool {
        answer?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(editMarker) ?? false
    }

    /// 書かれていく途中の答えを見せてよいか（「[[EDIT]]」の合図は見せない）。
    nonisolated static func shouldShowPartial(_ partial: String) -> Bool {
        !partial.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[[")
    }
}

// MARK: - 翻訳

/// 文章・ページを翻訳する（今のアプリの translateText・translatePage・TranslationSheet.targetFor）。
struct AITranslationService: Sendable {
    let client: AIClient

    /// 訳す先の候補（今のアプリと同じ2つ）。
    static let targets = ["日本語", "英語"]

    /// 日本語の文字が多ければ英語へ、そうでなければ日本語へ訳す。
    nonisolated static func target(for text: String) -> String {
        let japanese = text.unicodeScalars.filter { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }.count
        return Double(japanese) > Double(text.count) * 0.2 ? "英語" : "日本語"
    }

    nonisolated static func textRequest(_ text: String, to: String) -> AIGenerateRequest {
        var request = AIGenerateRequest(
            prompt: "次の文章を\(to)に翻訳してください。専門用語は正確に訳し、必要なら( )で原語を添えてください。"
                + "訳文だけを出力してください。\n\n\(text)"
        )
        request.model = .haiku
        request.timeout = 180
        return request
    }

    nonisolated static func pageRequest(image: Data, to: String, ocrText: String) -> AIGenerateRequest {
        var prompt = "添付のノート・プリントの内容(印刷と手書き)を\(to)に翻訳してください。"
            + "見出しや箇条書きの構造はMarkdownで保ってください。前置きは不要です。"
        if !ocrText.isEmpty {
            prompt += "\n\n参考: 端末で読み取った文字(誤りを含むことがあります)\n\(ocrText)"
        }
        var request = AIGenerateRequest(prompt: prompt, images: [image])
        request.model = .haiku
        request.timeout = 300
        return request
    }

    func translate(text: String, to: String) async throws -> String {
        try await client.generate(Self.textRequest(text, to: to)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func translate(page: StudyPage, renderer: AIPageImageRenderer, ocrText: String, to: String) async throws -> String {
        guard client.settings.hasAI else { throw AIError.notConfigured }
        guard let image = renderer.jpegs(for: [page]).first else { throw AIError.failed("ページの画像を作れませんでした") }
        return try await client.generate(Self.pageRequest(image: image, to: to, ocrText: ocrText))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
