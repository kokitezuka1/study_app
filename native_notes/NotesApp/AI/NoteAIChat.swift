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

    nonisolated func render(_ page: StudyPage, pdfPage: PDFPage?) -> Data? {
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
        let pages = document.pages.prefix(maxImages)
        // 画像の無いページ（白紙・PDF）でも区別できるよう、画像のキーが空ならページの id を使う。
        let keys = pages.map { $0.imageKey.isEmpty ? $0.id : $0.imageKey }
        return "doc:\(document.id):\(AIClient.sha1Short(keys.joined(separator: ",")))"
    }

    nonisolated static func firstPrompt(title: String, question: String) -> String {
        "添付画像は暗記プリント「\(title)」の各ページの写真です(1枚目がページ1、"
            + "2枚目がページ2、という順番)。この内容にもとづいて、生徒からの質問に日本語で答えてください。"
            + "答えの根拠になったページ番号を必ず文中に「(2ページ目より)」のように明記してください。"
            + "画像に写っていないことは推測で答えず、分からないと正直に答えてください。\n"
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
        images: [Data]
    ) -> AIGenerateRequest {
        var request = AIGenerateRequest(prompt: firstPrompt(title: document.title, question: question))
        request.followup = followupPrompt(question: question)
        request.session = sessionKey(document)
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
    func ask(
        document: StudyDocument,
        history: [AIChatMessage],
        question: String,
        onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String? {
        guard client.settings.hasAI else { throw AIError.notConfigured }
        let pages = Array(document.pages.prefix(Self.maxImages))
        func send(_ withImages: Bool) async throws -> String {
            let images = withImages ? renderer.jpegs(for: pages) : []
            let request = Self.request(document: document, history: history, question: question, withImages: withImages, images: images)
            return try await client.generateStream(request, onDelta: onPartial)
        }
        let text: String
        do {
            text = try await send(history.isEmpty)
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
