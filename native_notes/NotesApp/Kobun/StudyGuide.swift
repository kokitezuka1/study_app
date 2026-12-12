import UIKit

/// AI が作った学習ガイド（Markdown）。今のアプリの StudyGuide と同じキー（id・content・created・scope・pageIndex）。
/// ノートの JSON の `studyGuides`（StudyDocument.extra に読んだまま入っている）から読む。
struct StudyGuide: Equatable, Identifiable, Sendable {
    enum Scope: String, Sendable {
        case page
        case document
    }

    var id: String
    var content: String
    var createdAt: Date
    var scope: Scope = .document
    /// scope が page のときの0始まりのページ番号。
    var pageIndex: Int?

    /// 「全ページ」「3ページ目」。
    var scopeLabel: String {
        scope == .document ? "全ページ" : "\((pageIndex ?? 0) + 1)ページ目"
    }

    /// 1行目の見出し（「# 」などを外したもの）。無ければ「学習ガイド」。
    var headline: String {
        for raw in content.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            while line.hasPrefix("#") { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { return line.replacingOccurrences(of: "**", with: "") }
        }
        return "学習ガイド"
    }

    static let extraKey = "studyGuides"

    // MARK: JSON（FlutterJSON）との変換

    init(id: String, content: String, createdAt: Date, scope: Scope = .document, pageIndex: Int? = nil) {
        self.id = id
        self.content = content
        self.createdAt = createdAt
        self.scope = scope
        self.pageIndex = pageIndex
    }

    init?(json: FlutterJSON) {
        guard case .object(let o) = json, case .string(let id)? = o["id"] else { return nil }
        self.id = id
        if case .string(let c)? = o["content"] { content = c } else { content = "" }
        if case .string(let d)? = o["created"], let date = StudyGuide.parseDate(d) {
            createdAt = date
        } else {
            createdAt = Date()
        }
        if case .string(let s)? = o["scope"], s == Scope.page.rawValue { scope = .page } else { scope = .document }
        if case .number(let n)? = o["pageIndex"] { pageIndex = Int(n) } else { pageIndex = nil }
    }

    var json: FlutterJSON {
        var o: [String: FlutterJSON] = [
            "id": .string(id),
            "content": .string(content),
            "created": .string(StudyGuide.formatDate(createdAt)),
            "scope": .string(scope.rawValue),
        ]
        if let pageIndex { o["pageIndex"] = .number(Double(pageIndex)) }
        return .object(o)
    }

    /// ノートの学習ガイド（書いてある順）。
    static func list(in document: StudyDocument) -> [StudyGuide] {
        guard case .array(let items)? = document.extra[extraKey] else { return [] }
        return items.compactMap(StudyGuide.init(json:))
    }

    /// `id` の学習ガイドを消したノート。ほかの学習ガイドの JSON は読んだまま残す。
    static func removing(_ id: String, from document: StudyDocument) -> StudyDocument {
        var doc = document
        guard case .array(let items)? = doc.extra[extraKey] else { return doc }
        doc.extra[extraKey] = .array(items.filter { StudyGuide(json: $0)?.id != id })
        return doc
    }

    /// 学習ガイドを足したノート（今のアプリの addStudyGuide と同じく後ろに足す）。
    static func adding(_ guide: StudyGuide, to document: StudyDocument) -> StudyDocument {
        var doc = document
        var items: [FlutterJSON] = []
        if case .array(let current)? = doc.extra[extraKey] { items = current }
        items.append(guide.json)
        doc.extra[extraKey] = .array(items)
        return doc
    }

    /// Dart の DateTime.tryParse が読む形（タイムゾーン無しはその端末の時刻、小数秒あり・なし）。
    static func parseDate(_ s: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    /// Dart の toIso8601String（ローカル時刻・マイクロ秒6桁・タイムゾーン無し）と同じ形。
    static func formatDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSS"
        return f.string(from: date)
    }
}

/// Markdown を、画面に出す文字（NSAttributedString）にする。見出し・箇条書き・番号付き・引用・
/// コードの塊・区切り線・表（| で区切った行）を行ごとに組み、行の中の太字・斜体・コード・リンクは
/// Foundation の Markdown 読み（inlineOnly）に任せる。
enum StudyGuideMarkdown {
    @MainActor
    static func render(_ markdown: String, traits: UITraitCollection? = nil) -> NSAttributedString {
        let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        let out = NSMutableAttributedString()
        var inCode = false
        var codeLines: [String] = []

        func paragraph(indent: CGFloat = 0, head: CGFloat = 0, spacingBefore: CGFloat = 0, spacingAfter: CGFloat = 6) -> NSMutableParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.firstLineHeadIndent = head
            p.headIndent = indent
            p.paragraphSpacingBefore = spacingBefore
            p.paragraphSpacing = spacingAfter
            p.lineSpacing = 2
            return p
        }

        func appendLine(_ text: String, font: UIFont, color: UIColor = .label, style: NSParagraphStyle, prefix: String = "") {
            let line = NSMutableAttributedString()
            if !prefix.isEmpty {
                line.append(NSAttributedString(string: prefix, attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel]))
            }
            line.append(inline(text, font: font, color: color))
            line.append(NSAttributedString(string: "\n"))
            line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
            out.append(line)
        }

        func flushCode() {
            let mono = UIFont.monospacedSystemFont(ofSize: body.pointSize * 0.9, weight: .regular)
            let text = codeLines.joined(separator: "\n") + "\n"
            out.append(NSAttributedString(string: text, attributes: [
                .font: mono,
                .foregroundColor: UIColor.label,
                .backgroundColor: UIColor.secondarySystemFill,
                .paragraphStyle: paragraph(indent: 8, head: 8, spacingAfter: 8),
            ]))
            codeLines = []
        }

        for raw in markdown.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode { flushCode() }
                inCode.toggle()
                continue
            }
            if inCode {
                codeLines.append(raw)
                continue
            }
            if trimmed.isEmpty {
                out.append(NSAttributedString(string: "\n", attributes: [.font: body.withSize(body.pointSize * 0.5)]))
                continue
            }
            // 見出し。
            if let level = headingLevel(trimmed) {
                let text = String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces)
                let style: UIFont.TextStyle = switch level {
                case 1: .title1
                case 2: .title2
                case 3: .title3
                default: .headline
                }
                let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
                let font = UIFont.systemFont(ofSize: base.pointSize, weight: level <= 2 ? .bold : .semibold)
                appendLine(text, font: font, style: paragraph(spacingBefore: level <= 2 ? 14 : 10, spacingAfter: 6))
                continue
            }
            // 区切り線。
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                out.append(NSAttributedString(string: "\u{00A0}\n", attributes: [
                    .font: body,
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .strikethroughColor: UIColor.separator,
                    .paragraphStyle: paragraph(spacingBefore: 4, spacingAfter: 4),
                ]))
                continue
            }
            // 表の区切りの行（|---|---|）は飛ばし、ほかの行は「｜」で区切って出す。
            if trimmed.hasPrefix("|") {
                let cells = trimmed.split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if cells.allSatisfy({ $0.allSatisfy { "-:".contains($0) } }) { continue }
                appendLine(cells.joined(separator: "　｜　"), font: body, style: paragraph(indent: 8, head: 8, spacingAfter: 2))
                continue
            }
            // 引用。
            if trimmed.hasPrefix(">") {
                let text = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                appendLine(text, font: body, color: .secondaryLabel, style: paragraph(indent: 16, head: 16), prefix: "┃ ")
                continue
            }
            let leading = CGFloat(raw.prefix { $0 == " " }.count / 2) * 18
            // 箇条書き。
            if let rest = bulletText(trimmed) {
                appendLine(rest, font: body, style: paragraph(indent: leading + 20, head: leading + 4, spacingAfter: 3), prefix: "•  ")
                continue
            }
            // 番号付き。
            if let numbered = numberedText(trimmed) {
                appendLine(numbered.text, font: body, style: paragraph(indent: leading + 24, head: leading + 2, spacingAfter: 3), prefix: "\(numbered.number). ")
                continue
            }
            appendLine(trimmed, font: body, style: paragraph())
        }
        if inCode, !codeLines.isEmpty { flushCode() }
        return out
    }

    /// 行の中の飾り（**太字**・*斜体*・`コード`・[リンク](…)）。
    @MainActor
    static func inline(_ text: String, font: UIFont, color: UIColor) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: text, options: options) else {
            return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        }
        let result = NSMutableAttributedString()
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            var f = font
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            if let intent = run.inlinePresentationIntent {
                var traits: UIFontDescriptor.SymbolicTraits = []
                if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
                if intent.contains(.emphasized) { traits.insert(.traitItalic) }
                if intent.contains(.code) {
                    f = UIFont.monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: .regular)
                    attributes[.backgroundColor] = UIColor.secondarySystemFill
                }
                if intent.contains(.strikethrough) {
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                if !traits.isEmpty, let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(traits)) {
                    f = UIFont(descriptor: d, size: f.pointSize)
                }
            }
            if let link = run.link {
                attributes[.link] = link
            }
            attributes[.font] = f
            result.append(NSAttributedString(string: piece, attributes: attributes))
        }
        return result
    }

    /// 「# 見出し」の段（1〜6）。「#」の後に空白が無いものは見出しにしない。
    static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        return rest.first == " " ? hashes : nil
    }

    /// 「- 」「* 」「+ 」「・」で始まる行の中身。
    static func bulletText(_ line: String) -> String? {
        for mark in ["- ", "* ", "+ ", "・"] where line.hasPrefix(mark) {
            // 「- [ ] 」「- [x] 」のチェックの印は ☐ ☑ にする。
            var rest = String(line.dropFirst(mark.count))
            if rest.hasPrefix("[ ] ") { rest = "☐ " + rest.dropFirst(4) }
            if rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ") { rest = "☑ " + rest.dropFirst(4) }
            return rest
        }
        return nil
    }

    /// 「1. 」「2) 」で始まる行の番号と中身。
    static func numberedText(_ line: String) -> (number: Int, text: String)? {
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3, let n = Int(digits) else { return nil }
        let after = line.dropFirst(digits.count)
        guard after.hasPrefix(". ") || after.hasPrefix(") ") else { return nil }
        return (n, String(after.dropFirst(2)))
    }
}

/// 学習ガイドを読む画面（今のアプリの StudyGuideScreen）。
final class StudyGuideViewController: UIViewController {
    private let guide: StudyGuide
    private let textView = UITextView()

    init(guide: StudyGuide) {
        self.guide = guide
        super.init(nibName: nil, bundle: nil)
        title = "学習ガイド（\(guide.scopeLabel)）"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        textView.isEditable = false
        textView.isSelectable = true
        textView.dataDetectorTypes = [.link]
        textView.textContainerInset = UIEdgeInsets(top: 20, left: 16, bottom: 32, right: 16)
        textView.adjustsFontForContentSizeCategory = true
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: view.readableContentGuide.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.readableContentGuide.trailingAnchor),
        ])
        render()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (vc: StudyGuideViewController, _: UITraitCollection) in
            vc.render()
        }
        let copy = UIAction(title: "Markdown をコピー", image: UIImage(systemName: "doc.on.doc")) { [guide] _ in
            UIPasteboard.general.string = guide.content
        }
        let share = UIAction(title: "共有…", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
            guard let self else { return }
            let activity = UIActivityViewController(activityItems: [self.guide.content], applicationActivities: nil)
            activity.popoverPresentationController?.barButtonItem = self.navigationItem.rightBarButtonItem
            self.present(activity, animated: true)
        }
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: [copy, share]))
    }

    private func render() {
        textView.attributedText = StudyGuideMarkdown.render(guide.content, traits: traitCollection)
    }
}

/// ノートの学習ガイドの一覧。タップで読む、左へのスワイプ・長押しで削除（確かめてから）。
final class StudyGuideListViewController: UITableViewController {
    /// シートで出す入口。`onDelete` で消した学習ガイドの id を返す（ノートの保存は呼ぶ側。StudyGuide.removing を使う）。
    static func make(document: StudyDocument, onDelete: (@MainActor @Sendable (String) -> Void)? = nil) -> UIViewController {
        let list = StudyGuideListViewController(guides: StudyGuide.list(in: document), onDelete: onDelete)
        let nav = UINavigationController(rootViewController: list)
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        return nav
    }

    private var guides: [StudyGuide]
    private let onDelete: (@MainActor @Sendable (String) -> Void)?
    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    init(guides: [StudyGuide], onDelete: (@MainActor @Sendable (String) -> Void)?) {
        // 新しいものを上に。
        self.guides = guides.sorted { $0.createdAt > $1.createdAt }
        self.onDelete = onDelete
        super.init(style: .insetGrouped)
        title = "学習ガイド"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "guide")
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        updateEmpty()
    }

    private func updateEmpty() {
        if guides.isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "text.book.closed")
            config.text = "学習ガイドはまだありません"
            config.secondaryText = "AI が作った学習ガイドは、ここに保存されます。"
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { guides.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "guide", for: indexPath)
        let g = guides[indexPath.row]
        var config = UIListContentConfiguration.subtitleCell()
        config.text = g.headline
        config.secondaryText = "\(g.scopeLabel) · \(dateFormatter.string(from: g.createdAt))"
        config.secondaryTextProperties.color = .secondaryLabel
        config.image = UIImage(systemName: g.scope == .document ? "doc.text" : "doc.plaintext")
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        navigationController?.pushViewController(StudyGuideViewController(guide: guides[indexPath.row]), animated: true)
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard onDelete != nil else { return nil }
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            self?.confirmDelete(at: indexPath)
            done(false)
        }
        delete.image = UIImage(systemName: "trash")
        return UISwipeActionsConfiguration(actions: [delete])
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard onDelete != nil else { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            UIMenu(children: [UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                self?.confirmDelete(at: indexPath)
            }])
        })
    }

    private func confirmDelete(at indexPath: IndexPath) {
        guard indexPath.row < guides.count else { return }
        let id = guides[indexPath.row].id
        let alert = UIAlertController(title: "学習ガイドを削除", message: "この学習ガイドを削除しますか？", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { [weak self] _ in
            guard let self, let row = self.guides.firstIndex(where: { $0.id == id }) else { return }
            self.guides.remove(at: row)
            self.tableView.deleteRows(at: [IndexPath(row: row, section: 0)], with: .automatic)
            self.onDelete?(id)
            self.updateEmpty()
        })
        present(alert, animated: true)
    }
}
