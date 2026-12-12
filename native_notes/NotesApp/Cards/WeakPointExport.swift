import UIKit

// 苦手の書き出し（今のアプリの export_service.dart の exportWeakPoints と weak_point_export_sheet.dart）。
// まちがえた付箋のあるページの絵と、類似問題を作ってもらうためのプロンプトを1つのフォルダにまとめる。
// 今のアプリはデスクトップのフォルダに書き、Finder で開いていた。iPad では一時フォルダに作り、
// 共有シート（ファイルに保存・AirDrop など）で渡す。ページの絵には、隠す範囲に番号付きの赤い枠を描く。

/// まちがえた付箋のある1ページ（今のアプリの WeakPage）。付箋はまちがえた回数の多い順。
struct WeakPage: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var sticker: MarkerSticker
        var record: StickerRecord
    }

    var noteID: String
    var noteTitle: String
    var pageIndex: Int
    var page: StudyPage
    var stickers: [Entry]

    /// ノートの中の、まちがえた回数が1回以上の付箋があるページを集める（今のアプリの collectWeakPages）。
    static func collect(_ document: StudyDocument) -> [WeakPage] {
        var out: [WeakPage] = []
        for (i, page) in document.pages.enumerated() {
            let weak = page.stickers
                .map { Entry(sticker: $0, record: StickerRecord(sticker: $0)) }
                .filter { $0.record.wrong > 0 }
                .enumerated()
                .sorted { a, b in
                    // まちがえた回数の多い順。同じなら元の順（並べ替えで順が揺れないように）。
                    if a.element.record.wrong != b.element.record.wrong { return a.element.record.wrong > b.element.record.wrong }
                    return a.offset < b.offset
                }
                .map { $0.element }
            if weak.isEmpty { continue }
            out.append(WeakPage(noteID: document.id, noteTitle: document.title, pageIndex: i, page: page, stickers: weak))
        }
        return out
    }
}

/// 書き出した結果。
struct WeakPointExport: Sendable {
    var folder: URL
    var prompt: String
    var imageCount: Int
    /// 共有する順（ページの絵、最後にプロンプト）。
    var files: [URL]
}

enum WeakPointExporter {
    /// 丸数字（①〜⑳、それより先は (21) の形）。
    static func marker(_ n: Int) -> String {
        if n >= 1, n <= 20, let scalar = UnicodeScalar(UInt32(0x2460 + n - 1)) { return String(Character(scalar)) }
        return "(\(n))"
    }

    /// プロンプト（今のアプリの文に、枠の番号の説明と、単語帳の苦手なカードを足したもの）。
    static func prompt(title: String, subject: String, pages: [(filename: String, page: WeakPage)], cards: [WeakItem]) -> String {
        var lines: [String] = []
        lines.append("以下は「\(title)」(\(subject.isEmpty ? WeakPointReport.noSubject : subject)) の苦手分析用データです。")
        if !pages.isEmpty {
            lines.append("添付した画像は、暗記アプリで付箋(隠して覚える範囲)を付けたページのうち、")
            lines.append("特に間違えた回数が多い付箋があるものです。赤い枠と番号が、隠して覚える範囲です。")
            lines.append("画像を見て隠されている範囲の内容を読み取り、同じ範囲を対象にした類似の練習問題を")
        } else {
            lines.append("下の単語帳のカードは、何度も間違えたものです。同じ内容を対象にした類似の練習問題を")
        }
        lines.append("日本語で5問程度作成してください。可能であれば解答も付けてください。")
        if !pages.isEmpty {
            lines.append("")
            lines.append("--- 各ページの苦手箇所 ---")
            for (filename, page) in pages {
                lines.append("[\(filename)] \(page.noteTitle) \(page.pageIndex + 1)ページ")
                for (i, s) in page.stickers.enumerated() {
                    let label = s.record.label.isEmpty ? "(ラベル未設定)" : s.record.label
                    lines.append("  - \(marker(i + 1)) \(label): 不正解 \(s.record.wrong)回 / 正解 \(s.record.correct)回")
                }
            }
        }
        if !cards.isEmpty {
            lines.append("")
            lines.append("--- 単語帳の苦手なカード ---")
            for c in cards {
                let answer = c.answer.isEmpty ? "" : " → \(c.answer)"
                lines.append("  - \(c.title)\(answer): 不正解 \(c.wrong)回 / 正解 \(c.correct)回（\(c.place)）")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// ファイル名に使えない文字を _ にする（今のアプリと同じ文字）。
    static func safeName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "\\/:*?\"<>|")
        return String(title.unicodeScalars.map { bad.contains($0) ? "_" : Character($0) })
    }

    /// 書き出す。ページも苦手なカードも無ければ nil。重いので裏で呼ぶ。
    nonisolated static func export(title: String, subject: String, pages: [WeakPage], cards: [WeakItem],
                                   imageDirectory: URL, pdfDirectory: URL, base: URL,
                                   now: Date = Date()) throws -> WeakPointExport? {
        guard !pages.isEmpty || !cards.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        let folder = base.appendingPathComponent("\(safeName(title))-\(formatter.string(from: now))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var written: [(filename: String, page: WeakPage)] = []
        var files: [URL] = []
        for page in pages {
            guard let image = drawMarked(page, imageDirectory: imageDirectory, pdfDirectory: pdfDirectory),
                  let data = image.jpegData(compressionQuality: 0.85) else { continue }
            let filename = "page_\(written.count + 1).jpg"
            let url = folder.appendingPathComponent(filename)
            try data.write(to: url, options: .atomic)
            written.append((filename, page))
            files.append(url)
        }
        guard !written.isEmpty || !cards.isEmpty else { return nil }
        let text = prompt(title: title, subject: subject, pages: written, cards: cards)
        let promptURL = folder.appendingPathComponent("prompt.txt")
        try Data(text.utf8).write(to: promptURL, options: .atomic)
        files.append(promptURL)
        return WeakPointExport(folder: folder, prompt: text, imageCount: written.count, files: files)
    }

    /// ページの絵に、苦手な付箋の枠と番号を描く。
    nonisolated static func drawMarked(_ weak: WeakPage, imageDirectory: URL, pdfDirectory: URL) -> UIImage? {
        guard let pageImage = StickerCropRenderer.drawPage(weak.page, noteID: weak.noteID, imageDirectory: imageDirectory,
                                                           pdfDirectory: pdfDirectory, pixelWidth: 1600),
              weak.page.imageWidth > 0 else { return nil }
        let size = CGSize(width: pageImage.width, height: pageImage.height)
        let scale = size.width / CGFloat(weak.page.imageWidth)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: pageImage).draw(in: CGRect(origin: .zero, size: size))
            let red = UIColor(red: 0.92, green: 0.23, blue: 0.21, alpha: 1)
            let font = UIFont.systemFont(ofSize: max(18, size.width * 0.022), weight: .bold)
            for (i, s) in weak.stickers.enumerated() {
                let r = s.sticker.rect
                let box = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
                    .insetBy(dx: -4, dy: -4)
                let path = UIBezierPath(roundedRect: box, cornerRadius: 6)
                path.lineWidth = max(3, size.width * 0.003)
                red.setStroke()
                path.stroke()
                let text = NSAttributedString(string: marker(i + 1), attributes: [.font: font, .foregroundColor: UIColor.white])
                let textSize = text.size()
                let badge = CGRect(x: box.minX, y: max(0, box.minY - textSize.height - 6),
                                   width: textSize.width + 12, height: textSize.height + 4)
                red.setFill()
                UIBezierPath(roundedRect: badge, cornerRadius: badge.height / 2).fill()
                text.draw(at: CGPoint(x: badge.minX + 6, y: badge.minY + 2))
            }
        }
    }
}

/// 書き出した結果のシート（今のアプリの WeakPointExportSheet）。プロンプトのコピー・共有・Claude.ai を開く。
@MainActor
final class WeakPointExportViewController: UITableViewController {
    private enum Row {
        case prompt, copy, share, openClaude
    }

    private let export: WeakPointExport
    private let sections: [(title: String?, footer: String?, rows: [Row])]
    private static let claudeURL = URL(string: "https://claude.ai")

    init(export: WeakPointExport) {
        self.export = export
        let lead = export.imageCount > 0
            ? "\(export.imageCount)枚の画像とプロンプトを用意しました。共有から「ファイルに保存」してから、"
                + "Claude.ai(無料)に画像を添付し、プロンプトを貼り付けると類似問題を作ってもらえます。"
            : "プロンプトを用意しました。Claude.ai(無料)に貼り付けると類似問題を作ってもらえます。"
        sections = [
            ("プロンプト", lead, [.prompt, .copy]),
            (nil, nil, [.share, .openClaude]),
        ]
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// ナビゲーションに包んだシート。
    static func make(export: WeakPointExport) -> UIViewController {
        let nav = UINavigationController(rootViewController: WeakPointExportViewController(export: export))
        nav.modalPresentationStyle = .formSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        return nav
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "苦手分析データを書き出しました"
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].footer }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        var content = cell.defaultContentConfiguration()
        cell.accessoryType = .none
        switch sections[indexPath.section].rows[indexPath.row] {
        case .prompt:
            content.text = export.prompt
            content.textProperties.font = .preferredFont(forTextStyle: .footnote)
            content.textProperties.numberOfLines = 14
            content.textProperties.color = .secondaryLabel
            cell.selectionStyle = .none
        case .copy:
            content.text = "プロンプトをコピー"
            content.image = UIImage(systemName: "doc.on.doc")
            content.textProperties.color = .tintColor
            cell.selectionStyle = .default
        case .share:
            content.text = export.imageCount > 0 ? "画像とプロンプトを共有…" : "プロンプトを共有…"
            content.image = UIImage(systemName: "square.and.arrow.up")
            content.textProperties.color = .tintColor
            cell.selectionStyle = .default
        case .openClaude:
            content.text = "Claude.ai を開く"
            content.image = UIImage(systemName: "safari")
            content.textProperties.color = .tintColor
            cell.selectionStyle = .default
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section].rows[indexPath.row] {
        case .prompt:
            break
        case .copy:
            UIPasteboard.general.string = export.prompt
            if let cell = tableView.cellForRow(at: indexPath) {
                var content = cell.defaultContentConfiguration()
                content.text = "コピーしました"
                content.image = UIImage(systemName: "checkmark")
                content.textProperties.color = .secondaryLabel
                cell.contentConfiguration = content
            }
        case .share:
            let share = UIActivityViewController(activityItems: export.files, applicationActivities: nil)
            if let cell = tableView.cellForRow(at: indexPath) {
                share.popoverPresentationController?.sourceView = cell
                share.popoverPresentationController?.sourceRect = cell.bounds
            }
            present(share, animated: true)
        case .openClaude:
            if let url = Self.claudeURL { UIApplication.shared.open(url) }
        }
    }
}
