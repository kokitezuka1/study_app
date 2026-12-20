import PencilKit
import UIKit

/// 問題の箱の一覧。「やること・採点中・採点済み」と教科で分けて並べる（ノートは作らない）。
final class ProblemBoxViewController: UITableViewController {
    private let hub: AgendaHub
    private var sections: [(title: String, items: [ProblemBoxItem])] = []

    init(hub: AgendaHub) {
        self.hub = hub
        super.init(style: .insetGrouped)
        title = "問題の箱"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var service: ProblemBoxService { hub.problemBox }

    /// 行をホームの板と同じガラスにする（GlassScreen）。
    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        GlassScreen.styleCell(cell)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // ホームと同じ背景とガラスの行（Theme/LiquidGlass.swift の GlassScreen。12/21「統一感」）。
        GlassScreen.applyBackground(tableView)
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        refreshControl = UIRefreshControl()
        refreshControl?.addAction(UIAction { [weak self] _ in self?.reload() }, for: .valueChanged)
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .problemBoxChanged, object: nil)
        rebuild()
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if service.loadedOnce { reload() }
    }

    private func reload() {
        Task { [weak self] in
            await self?.service.reload()
            self?.refreshControl?.endRefreshing()
        }
    }

    @objc private func changed() { rebuild() }

    private func rebuild() {
        // 状態のまとまり → 教科の順。
        let grouped = Dictionary(grouping: service.items) { "\($0.status.order)|\($0.subjectGroup)" }
        sections = grouped.keys.sorted { a, b in
            let pa = a.split(separator: "|", maxSplits: 1), pb = b.split(separator: "|", maxSplits: 1)
            if pa[0] != pb[0] { return pa[0] < pb[0] }
            return pa.count > 1 && pb.count > 1 ? pa[1] < pb[1] : a < b
        }.map { key in
            let items = grouped[key] ?? []
            let first = items.first
            return ("\(first?.status.group ?? "") ・ \(first?.subjectGroup ?? "")", items)
        }
        if sections.isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "tray")
            if let error = service.lastError {
                config.text = "問題の箱を読めませんでした"
                config.secondaryText = error
            } else if service.loadedOnce {
                config.text = "問題はまだありません"
                config.secondaryText = "AI が出した問題がここに入ります。ノートとは別に置いてあります。"
            } else {
                config = UIContentUnavailableConfiguration.loading()
            }
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].items.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let item = sections[indexPath.section].items[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = item.displayTitle
        content.secondaryText = item.detailLine
        content.secondaryTextProperties.color = .secondaryLabel
        switch item.status {
        case .new:
            content.image = UIImage(systemName: "square.and.pencil")
            cell.accessoryView = nil
            cell.accessoryType = .disclosureIndicator
        case .submitted, .grading:
            content.image = UIImage(systemName: "hourglass")
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            let label = UILabel()
            label.text = "採点中"
            label.font = .preferredFont(forTextStyle: .footnote)
            label.textColor = .secondaryLabel
            let stack = UIStackView(arrangedSubviews: [spinner, label])
            stack.spacing = 4
            stack.frame = CGRect(x: 0, y: 0, width: 80, height: 24)
            cell.accessoryView = stack
        case .graded:
            let perfect = item.score != nil && item.score == item.total
            content.image = UIImage(systemName: perfect ? "checkmark.seal.fill" : "checkmark.circle")
            content.imageProperties.tintColor = perfect ? .systemGreen : .tintColor
            cell.accessoryView = nil
            cell.accessoryType = .disclosureIndicator
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let item = sections[indexPath.section].items[indexPath.row]
        navigationController?.pushViewController(ProblemBoxSolveViewController(hub: hub, item: item), animated: true)
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let item = sections[indexPath.section].items[indexPath.row]
        guard item.status == .new else { return nil }
        let remove = UIContextualAction(style: .destructive, title: "消す") { [weak self] _, _, done in
            guard let self else { return done(false) }
            Task {
                do {
                    try await self.service.remove(item)
                    done(true)
                } catch {
                    done(false)
                    self.showError(error)
                }
            }
        }
        return UISwipeActionsConfiguration(actions: [remove])
    }

    private func showError(_ error: Error) {
        let alert = UIAlertController(title: "できませんでした", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

/// 問題の箱の1問を解く画面。選択肢がある問題はボタンで選び、ほかは文字で書く（手書きもできる）。
/// 出すと「採点中」になり、採点が終わると結果（問題ごとの正誤・ひとこと・解答）を出す。
final class ProblemBoxSolveViewController: UIViewController, UITextViewDelegate {
    private let hub: AgendaHub
    private var item: ProblemBoxItem
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private var questions: [ProblemBoxQuestion] = []
    /// 問題の番号 → 答え（選んだ記号か、書いた文字）。
    private var answers: [Int: String] = [:]
    /// 問題の番号 → 選択肢のボタン（選んだものを塗る）。
    private var choiceButtons: [Int: [UIButton]] = [:]
    private let canvas = PKCanvasView()
    private var toolPicker: PKToolPicker?
    private var canvasBox: UIView?
    private var polling: Task<Void, Never>?
    private var submitting = false

    init(hub: AgendaHub, item: ProblemBoxItem) {
        self.hub = hub
        self.item = item
        super.init(nibName: nil, bundle: nil)
        title = item.displayTitle
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var service: ProblemBoxService { hub.problemBox }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 16, leading: 20, bottom: 40, trailing: 20)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
        questions = ProblemBoxQuestions.parse(item.problemsMd)
        rebuild()
        if item.status == .submitted || item.status == .grading { startPolling() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent { polling?.cancel() }
    }

    // MARK: 組み立て

    private func rebuild() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        choiceButtons.removeAll()
        canvasBox = nil
        stack.addArrangedSubview(label(item.detailLine, style: .subheadline, color: .secondaryLabel))
        switch item.status {
        case .new:
            buildQuestions(editable: true)
            buildHandwriting()
            buildSubmit()
        case .submitted, .grading:
            stack.addArrangedSubview(gradingBanner())
            buildQuestions(editable: false)
        case .graded:
            buildResult()
            buildQuestions(editable: false)
            if !item.answersMd.isEmpty {
                stack.addArrangedSubview(card(title: "解答", body: label(ProblemBoxQuestions.clean(item.answersMd), style: .body)))
            }
        }
    }

    private func buildQuestions(editable: Bool) {
        if questions.isEmpty {
            stack.addArrangedSubview(card(title: "問題", body: label("問題の文がありません", style: .body, color: .secondaryLabel)))
            return
        }
        let submitted = parseSubmitted(item.answerText)
        for (i, q) in questions.enumerated() {
            var rows: [UIView] = [label(q.text, style: .body)]
            if q.hasChoices {
                rows.append(choicesView(index: i, question: q, editable: editable, picked: editable ? answers[i] : submitted[i]))
            } else if editable {
                rows.append(answerField(index: i))
            } else if let a = submitted[i], !a.isEmpty {
                rows.append(label("あなたの答え: \(a)", style: .callout, color: .secondaryLabel))
            }
            let title = q.label.isEmpty ? (questions.count == 1 ? "問題" : "\(i + 1)") : q.label
            stack.addArrangedSubview(card(title: title, body: vstack(rows, spacing: 12)))
        }
        if !editable, questions.count == 1, questions[0].label.isEmpty, !questions[0].hasChoices,
           !item.answerText.isEmpty, submitted[0] == nil {
            stack.addArrangedSubview(label("あなたの答え: \(item.answerText)", style: .callout, color: .secondaryLabel))
        }
    }

    /// 選択肢のボタン。押したものが選んだ答えになる（もう一度押すと外れる）。
    private func choicesView(index: Int, question: ProblemBoxQuestion, editable: Bool, picked: String?) -> UIView {
        var buttons: [UIButton] = []
        for choice in question.choices {
            var config = picked == choice.mark ? LiquidGlass.borderedProminent() : LiquidGlass.bordered()
            config.title = choice.buttonTitle
            config.titleLineBreakMode = .byTruncatingTail
            config.cornerStyle = .large
            config.contentInsets = .init(top: 10, leading: 14, bottom: 10, trailing: 14)
            let button = LiquidGlass.button(configuration: config, primaryAction: editable ? UIAction { [weak self] _ in
                self?.pick(index: index, mark: choice.mark)
            } : nil)
            button.contentHorizontalAlignment = .leading
            button.isUserInteractionEnabled = editable
            button.accessibilityLabel = "選択肢 \(choice.mark) \(choice.body)"
            button.accessibilityTraits = picked == choice.mark ? [.button, .selected] : .button
            buttons.append(button)
        }
        choiceButtons[index] = buttons
        // 中身が短ければ横に、長ければ縦に並べる。
        let short = question.choices.allSatisfy { $0.body.count <= 6 }
        if short {
            let row = UIStackView(arrangedSubviews: buttons)
            row.axis = .horizontal
            row.spacing = 8
            row.distribution = .fillEqually
            return row
        }
        return vstack(buttons, spacing: 8)
    }

    private func pick(index: Int, mark: String) {
        answers[index] = answers[index] == mark ? nil : mark
        guard let q = questions.indices.contains(index) ? questions[index] : nil else { return }
        for (button, choice) in zip(choiceButtons[index] ?? [], q.choices) {
            let on = answers[index] == choice.mark
            var config = on ? LiquidGlass.borderedProminent() : LiquidGlass.bordered()
            config.title = choice.buttonTitle
            config.titleLineBreakMode = .byTruncatingTail
            config.cornerStyle = .large
            config.contentInsets = .init(top: 10, leading: 14, bottom: 10, trailing: 14)
            button.configuration = config
            button.accessibilityTraits = on ? [.button, .selected] : .button
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func answerField(index: Int) -> UIView {
        let text = UITextView()
        text.font = .preferredFont(forTextStyle: .body)
        text.adjustsFontForContentSizeCategory = true
        text.backgroundColor = .tertiarySystemFill
        text.layer.cornerRadius = 10
        text.textContainerInset = .init(top: 10, left: 8, bottom: 10, right: 8)
        text.isScrollEnabled = false
        text.text = answers[index]
        text.heightAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        text.accessibilityLabel = "答え"
        text.tag = index
        text.delegate = self
        return text
    }

    private func buildHandwriting() {
        canvas.drawingPolicy = .anyInput
        canvas.backgroundColor = .white
        canvas.overrideUserInterfaceStyle = .light
        canvas.layer.cornerRadius = 10
        canvas.clipsToBounds = true
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.heightAnchor.constraint(equalToConstant: 320).isActive = true
        let clear = LiquidGlass.button(configuration: LiquidGlass.plain(), primaryAction: UIAction(title: "消す") { [weak self] _ in
            self?.canvas.drawing = PKDrawing()
        })
        clear.contentHorizontalAlignment = .trailing
        let box = card(title: "手書きの答え（なくてもよい）", body: vstack([canvas, clear], spacing: 6))
        canvasBox = box
        stack.addArrangedSubview(box)
        if toolPicker == nil {
            let picker = PKToolPicker()
            picker.addObserver(canvas)
            toolPicker = picker
        }
        toolPicker?.setVisible(true, forFirstResponder: canvas)
    }

    private func buildSubmit() {
        var config = LiquidGlass.borderedProminent()
        config.title = "出して採点してもらう"
        config.image = UIImage(systemName: "paperplane.fill")
        config.imagePadding = 8
        config.cornerStyle = .large
        config.buttonSize = .large
        let button = LiquidGlass.button(configuration: config, primaryAction: UIAction { [weak self] _ in self?.submitTapped() })
        stack.addArrangedSubview(button)
    }

    private func gradingBanner() -> UIView {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        let text = label("採点中です。終わるとここに結果が出ます。", style: .headline)
        let row = UIStackView(arrangedSubviews: [spinner, text])
        row.spacing = 10
        row.alignment = .center
        return card(title: nil, body: row)
    }

    private func buildResult() {
        var rows: [UIView] = []
        if let score = item.score, let total = item.total {
            let big = label("\(score) / \(total)", style: .largeTitle, weight: .bold)
            rows.append(big)
        }
        if !item.resultComment.isEmpty { rows.append(label(item.resultComment, style: .body)) }
        for r in item.resultItems {
            let no = r["no"].map { $0 == .null ? "" : $0.plainText } ?? ""
            let correct = r["correct"]?.boolValue == true
            let comment = r["comment"]?.stringValue ?? ""
            let icon = UIImageView(image: UIImage(systemName: correct ? "checkmark.circle.fill" : "xmark.circle.fill"))
            icon.tintColor = correct ? .systemGreen : .systemRed
            icon.setContentHuggingPriority(.required, for: .horizontal)
            let text = label([no.isEmpty ? nil : "問\(no)", comment.isEmpty ? (correct ? "正解" : "不正解") : comment]
                .compactMap { $0 }.joined(separator: "  "), style: .callout)
            let line = UIStackView(arrangedSubviews: [icon, text])
            line.spacing = 8
            line.alignment = .firstBaseline
            rows.append(line)
        }
        if rows.isEmpty { rows.append(label("採点が終わりました", style: .body)) }
        stack.addArrangedSubview(card(title: "結果", body: vstack(rows, spacing: 10)))
        if EnglishCorrection.applies(subject: item.subject) { buildCorrection() }
    }

    // MARK: 英語の添削（元の文を直して見せる。Agenda/EnglishCorrection.swift）

    private var correctionTask: Task<Void, Never>?
    private var correctionError: String?

    private func buildCorrection() {
        let body: UIView
        if let items = EnglishCorrection.cached(recordId: item.recordId, edited: item.edited) {
            body = correctionList(items)
        } else if let correctionError {
            let retry = LiquidGlass.button(configuration: LiquidGlass.tinted(), primaryAction: UIAction(title: "もう一度") { [weak self] _ in
                self?.correctionError = nil
                self?.startCorrection()
            })
            body = vstack([label(correctionError, style: .callout, color: .secondaryLabel), retry], spacing: 8)
        } else {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            let row = UIStackView(arrangedSubviews: [spinner, label("あなたの英文を直しています…", style: .callout)])
            row.spacing = 8
            row.alignment = .center
            body = row
            startCorrection()
        }
        stack.addArrangedSubview(card(title: "添削（あなたの文を直すと）", body: body))
    }

    private func correctionList(_ items: [EnglishCorrectionItem]) -> UIView {
        guard !items.isEmpty else { return label("直す英文はありませんでした。", style: .callout, color: .secondaryLabel) }
        let font = UIFont.preferredFont(forTextStyle: .body)
        var rows: [UIView] = []
        for entry in items {
            let diff = UILabel()
            diff.numberOfLines = 0
            diff.attributedText = EnglishCorrection.diffText(original: entry.original, corrected: entry.corrected, font: font)
            var lines: [UIView] = []
            if !entry.no.isEmpty { lines.append(label("問\(entry.no)", style: .subheadline, weight: .semibold, color: .secondaryLabel)) }
            lines.append(diff)
            if !entry.reason.isEmpty { lines.append(label(entry.reason, style: .footnote, color: .secondaryLabel)) }
            rows.append(vstack(lines, spacing: 4))
        }
        rows.append(label("赤の線は消す語、緑の太字は足す語です。", style: .caption1, color: .tertiaryLabel))
        return vstack(rows, spacing: 14)
    }

    private func startCorrection() {
        guard correctionTask == nil else { return }
        let current = item
        let server = service.server
        correctionTask = Task { [weak self] in
            var image: Data?
            if current.answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !current.answerImage.isEmpty {
                image = try? await server?.downloadBlob(current.answerImage)
            }
            do {
                let items = try await EnglishCorrection.request(item: current, answerImage: image)
                EnglishCorrection.store(items, recordId: current.recordId, edited: current.edited)
            } catch {
                self?.correctionError = "添削できませんでした（\(error.localizedDescription)）"
            }
            self?.correctionTask = nil
            if self?.item.recordId == current.recordId { self?.rebuild() }
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        answers[textView.tag] = textView.text
    }

    // MARK: 出す

    private func submitTapped() {
        guard !submitting else { return }
        view.endEditing(true)
        let text = ProblemBoxQuestions.answerText(questions, answers: answers)
        let hasDrawing = !canvas.drawing.strokes.isEmpty
        let unanswered = questions.indices.filter { (answers[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if text.isEmpty && !hasDrawing {
            alert("答えがまだありません", "選ぶか、書いてから出してください。")
            return
        }
        if !unanswered.isEmpty && !hasDrawing && questions.count > 1 {
            let sheet = UIAlertController(title: "まだ答えていない問題が \(unanswered.count) 問あります",
                                          message: "このまま出しますか？", preferredStyle: .alert)
            sheet.addAction(UIAlertAction(title: "戻る", style: .cancel))
            sheet.addAction(UIAlertAction(title: "出す", style: .default) { [weak self] _ in self?.submit(text: text, hasDrawing: hasDrawing) })
            present(sheet, animated: true)
            return
        }
        submit(text: text, hasDrawing: hasDrawing)
    }

    private func submit(text: String, hasDrawing: Bool) {
        submitting = true
        let png = hasDrawing ? drawingPNG() : nil
        Task { [weak self] in
            guard let self else { return }
            defer { self.submitting = false }
            do {
                self.item = try await self.service.submit(self.item, text: text, imagePNG: png)
                self.toolPicker?.setVisible(false, forFirstResponder: self.canvas)
                self.rebuild()
                self.startPolling()
            } catch {
                self.alert("出せませんでした", error.localizedDescription)
            }
        }
    }

    /// 手書きを、白い紙の上の PNG にする。
    private func drawingPNG() -> Data? {
        let drawing = canvas.drawing
        var bounds = drawing.bounds.insetBy(dx: -20, dy: -20)
        bounds = bounds.union(CGRect(origin: .zero, size: canvas.bounds.size))
        let image = drawing.image(from: bounds, scale: 2)
        let renderer = UIGraphicsImageRenderer(size: bounds.size)
        let flat = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: bounds.size))
            image.draw(in: CGRect(origin: .zero, size: bounds.size))
        }
        return flat.pngData()
    }

    /// 採点が終わるまで、少しずつ見に行く（最大で約5分）。
    private func startPolling() {
        polling?.cancel()
        let id = item.recordId
        polling = Task { [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, let self else { return }
                guard let fresh = await self.service.refresh(id) else { return }
                if fresh.status != self.item.status {
                    self.item = fresh
                    self.rebuild()
                }
                if fresh.status == .graded || fresh.status == .new { return }
            }
        }
    }

    // MARK: 部品

    /// 出した答え（「問1: ア」の行）を、問題の番号ごとに戻す。
    private func parseSubmitted(_ text: String) -> [Int: String] {
        var out: [Int: String] = [:]
        if questions.count == 1 && questions[0].label.isEmpty {
            if !text.isEmpty { out[0] = text }
            return out
        }
        for line in text.components(separatedBy: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let answer = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if let i = questions.firstIndex(where: { $0.label == name }) {
                out[i] = answer
            } else if let n = Int(name), questions.indices.contains(n - 1) {
                out[n - 1] = answer
            }
        }
        return out
    }

    private func alert(_ title: String, _ message: String) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        present(a, animated: true)
    }

    private func card(title: String?, body: UIView) -> UIView {
        var rows: [UIView] = []
        if let title { rows.append(label(title, style: .headline)) }
        rows.append(body)
        let inner = vstack(rows, spacing: 10)
        inner.translatesAutoresizingMaskIntoConstraints = false
        let box = UIView()
        box.backgroundColor = .secondarySystemGroupedBackground
        box.layer.cornerRadius = 14
        box.layer.cornerCurve = .continuous
        box.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 14),
            inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -14),
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 16),
            inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -16),
        ])
        return box
    }

    private func vstack(_ views: [UIView], spacing: CGFloat) -> UIStackView {
        let s = UIStackView(arrangedSubviews: views)
        s.axis = .vertical
        s.spacing = spacing
        return s
    }

    private func label(_ text: String, style: UIFont.TextStyle, weight: UIFont.Weight? = nil, color: UIColor = .label) -> UILabel {
        let l = UILabel()
        l.text = text
        if let weight {
            let base = UIFont.preferredFont(forTextStyle: style)
            l.font = UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: base.pointSize, weight: weight))
        } else {
            l.font = .preferredFont(forTextStyle: style)
        }
        l.adjustsFontForContentSizeCategory = true
        l.textColor = color
        l.numberOfLines = 0
        return l
    }
}
