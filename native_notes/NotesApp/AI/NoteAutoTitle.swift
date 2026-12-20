import PDFKit
import UIKit

/// ノートの名前を、中身から考えて自動で付ける。
/// ・付けるのは、名前が自動のまま（「ノート 12/20」「フリーボード 12/20」「無題」など）のノートだけ。自分で付けた名前は変えない。
/// ・1ページ目の絵を家のサーバーの AI に見せて「教科 内容」の短い名前をもらう。つながらない時は、ノートの中の文字から作る。
/// ・付けた後は編集画面の上に「元に戻す」を出す。設定の「AI」で止められる。
enum NoteAutoTitleSettings {
    private static let key = "notes.autoTitle.enabled"
    static let didChange = Notification.Name("NoteAutoTitleSettingsDidChange")

    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    static func setEnabled(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

enum NoteAutoTitle {
    /// 自動で付いた名前か（この形の名前だけ付け直す）。
    nonisolated static func isAutomatic(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "無題" || trimmed == "無題のノート" { return true }
        let patterns = [
            #"^(ノート|フリーボード) \d{1,2}/\d{1,2}( \(\d+\))?$"#,
            #"^(ノート|フリーボード) \d{1,2}/\d{1,2}\(\d+\)$"#,
        ]
        return patterns.contains { trimmed.range(of: $0, options: .regularExpression) != nil }
    }

    /// 名前を考えるだけの中身があるか（線が少し・文字・PDF の背景）。
    nonisolated static func hasEnoughContent(_ document: StudyDocument, hasPDF: Bool) -> Bool {
        if hasPDF { return true }
        let strokes = document.pages.prefix(3).reduce(0) { $0 + $1.strokes.count }
        let text = document.pages.prefix(3).flatMap(\.textNotes).map(\.text).joined()
        let images = document.pages.prefix(3).reduce(0) { $0 + $1.imageNotes.count }
        return strokes >= 25 || text.count >= 6 || images > 0
    }

    /// AI の答えを名前の形に整える（改行・かぎかっこ・「題名：」などを落とし、24文字まで）。
    nonisolated static func clean(_ raw: String) -> String? {
        var line = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        for prefix in ["題名：", "題名:", "タイトル：", "タイトル:", "名前：", "名前:"] where line.hasPrefix(prefix) {
            line = String(line.dropFirst(prefix.count))
        }
        let strip = CharacterSet(charactersIn: "「」『』\"'“”*#・ 　")
        line = line.trimmingCharacters(in: strip)
        guard !line.isEmpty, !isAutomatic(line) else { return nil }
        return String(line.prefix(24))
    }

    /// つながらない時の名前: ノートの中の文字（打った文字 → PDF の文字）の最初の意味のある行。
    nonisolated static func fallbackTitle(document: StudyDocument, pdfText: String?) -> String? {
        let typed = document.pages.prefix(3).flatMap(\.textNotes).map(\.text).joined(separator: "\n")
        for source in [typed, pdfText ?? ""] {
            for line in source.split(whereSeparator: \.isNewline) {
                let candidate = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate.count >= 3, candidate.rangeOfCharacter(from: .letters) != nil {
                    return clean(String(candidate.prefix(20)))
                }
            }
        }
        return nil
    }

    nonisolated static func pdfText(url: URL, pages: Int = 2) -> String? {
        guard let pdf = PDFDocument(url: url) else { return nil }
        let count = min(pdf.pageCount, pages)
        guard count > 0 else { return nil }
        let text = (0..<count).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
        return text.isEmpty ? nil : String(text.prefix(1500))
    }

    nonisolated static func prompt(text: String?) -> String {
        var prompt = """
        これは高校生の勉強ノートの1ページ目です。ノートの題名を1つだけ考えてください。
        ・「教科 内容」の形で、15文字くらいまで（例: 化学基礎 酸化還元 ／ 英語 Vintage 不定詞 ／ 世界史 フランス革命）
        ・教材名や章・ページがはっきり読めれば入れてよい
        ・題名だけを1行で返す。説明・かぎかっこ・記号は付けない
        """
        if let text, !text.isEmpty {
            prompt += "\n\nページから読み取れた文字（参考）:\n" + String(text.prefix(1200))
        }
        return prompt
    }
}

/// 編集画面ごとに1つ。中身が増えたら少し待って、名前が自動のままなら考えて付ける。
@MainActor
final class NoteAutoTitleController {
    private weak var editor: NoteEditorViewController?
    private var pending: DispatchWorkItem?
    private var running = false
    private var attempts = 0
    private var lastAttempt: Date?
    private var banner: UIView?

    init(editor: NoteEditorViewController) {
        self.editor = editor
    }

    /// 開いた時（PDF を読み込んだノートなど、もう中身がある時）。
    func editorDidAppear() { schedule(after: 2) }

    /// 書き換わった時。書いている間は待ち、手が止まってから考える。
    func documentDidChange() { schedule(after: 20) }

    func cancel() {
        pending?.cancel()
        pending = nil
    }

    private func schedule(after delay: TimeInterval) {
        guard NoteAutoTitleSettings.isEnabled(), let editor,
              NoteAutoTitle.isAutomatic(editor.document.title), attempts < 3, !running else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.run() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func run() {
        guard let editor, NoteAutoTitleSettings.isEnabled(), !running else { return }
        let document = editor.document
        guard NoteAutoTitle.isAutomatic(document.title) else { return }
        if let lastAttempt, Date().timeIntervalSince(lastAttempt) < 60 { return }
        let pdfURL = editor.autoTitlePDFURL
        let hasPDF = FileManager.default.fileExists(atPath: pdfURL.path)
        guard NoteAutoTitle.hasEnoughContent(document, hasPDF: hasPDF) else { return }
        running = true
        attempts += 1
        lastAttempt = Date()
        let originalTitle = document.title
        editor.autoTitleFirstPageImage { [weak self] image in
            guard let self else { return }
            let jpeg = image.flatMap { Self.jpeg($0) }
            Task.detached(priority: .utility) { [weak self] in
                let text = hasPDF ? NoteAutoTitle.pdfText(url: pdfURL) : nil
                var title: String?
                do {
                    var request = AIGenerateRequest(prompt: NoteAutoTitle.prompt(text: text))
                    request.images = jpeg.map { [$0] } ?? []
                    request.model = .haiku
                    request.timeout = 45
                    request.lean = true
                    title = NoteAutoTitle.clean(try await AIClient().generate(request))
                } catch {
                    title = nil
                }
                if title == nil {
                    title = NoteAutoTitle.fallbackTitle(document: document, pdfText: text)
                }
                let found = title
                await MainActor.run { self?.finish(title: found, originalTitle: originalTitle) }
            }
        }
    }

    private func finish(title: String?, originalTitle: String) {
        running = false
        guard let title, let editor, NoteAutoTitleSettings.isEnabled(),
              editor.document.title == originalTitle, NoteAutoTitle.isAutomatic(originalTitle) else { return }
        editor.aiRename(to: title)
        showUndoBanner(newTitle: title, originalTitle: originalTitle)
    }

    nonisolated private static func jpeg(_ image: UIImage) -> Data? {
        let maxSide: CGFloat = 1200
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height, 1))
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.75)
    }

    // MARK: 元に戻す

    private func showUndoBanner(newTitle: String, originalTitle: String) {
        guard let editor, let host = editor.view else { return }
        banner?.removeFromSuperview()
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .secondarySystemBackground
        config.baseForegroundColor = .label
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: "sparkles")
        config.imagePadding = 6
        config.title = "名前を「\(newTitle)」にしました"
        config.subtitle = "押すと元の名前に戻す"
        config.titleLineBreakMode = .byTruncatingTail
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self, weak editor] _ in
            guard let editor else { return }
            if editor.document.title == newTitle { editor.aiRename(to: originalTitle) }
            self?.hideBanner()
        })
        button.translatesAutoresizingMaskIntoConstraints = false
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.18
        button.layer.shadowRadius = 8
        button.layer.shadowOffset = CGSize(width: 0, height: 2)
        host.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            button.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor, constant: 10),
            button.widthAnchor.constraint(lessThanOrEqualTo: host.widthAnchor, multiplier: 0.8),
        ])
        banner = button
        button.alpha = 0
        UIView.animate(withDuration: 0.2) { button.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self, weak button] in
            guard let button, self?.banner === button else { return }
            self?.hideBanner()
        }
    }

    private func hideBanner() {
        guard let banner else { return }
        self.banner = nil
        UIView.animate(withDuration: 0.2, animations: { banner.alpha = 0 }) { _ in banner.removeFromSuperview() }
    }
}

/// 1回だけ通す印（メインスレッドだけで使う）。
@MainActor
final class AutoTitleOnce {
    private var done = false
    func take() -> Bool {
        guard !done else { return false }
        done = true
        return true
    }
}
