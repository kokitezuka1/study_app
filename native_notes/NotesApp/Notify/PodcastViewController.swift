import UIKit

/// 「Podcastを作る」: NotebookLM の音声概要の形式・長さ・範囲を選んで作り始める（今のアプリの PodcastSheet）。
@MainActor
final class PodcastViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case format, length, range, instructions, start, jobs
    }

    private let docId: String
    private let noteTitle: String
    private let pageCount: Int
    private let currentPage: Int
    /// 対象のページ画像を読み込む（true なら全ページ、false なら今のページ）。
    private let loadPages: @MainActor (Bool) async -> [Data]

    private var format = PodcastFormat.deepDive
    private var length = PodcastLength.standard
    private var allPages = true
    private var starting = false
    private var errorText: String?
    private let instructionsField = UITextField()

    /// シートに入れて出す。ページ画像はノートから描く（`PodcastPageImages`）。
    static func present(from presenter: UIViewController, document: StudyDocument, store: DocumentStore, currentPage: Int) {
        let controller = PodcastViewController(
            docId: document.id,
            title: document.title,
            pageCount: document.pages.count,
            currentPage: currentPage
        ) { allPages in
            await PodcastPageImages.render(document: document, store: store, allPages: allPages, currentPage: currentPage)
        }
        let navigation = UINavigationController(rootViewController: controller)
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        presenter.present(navigation, animated: true)
    }

    init(docId: String, title: String, pageCount: Int, currentPage: Int, loadPages: @escaping @MainActor (Bool) async -> [Data]) {
        self.docId = docId
        self.noteTitle = title
        self.pageCount = pageCount
        self.currentPage = currentPage
        self.loadPages = loadPages
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Podcastを作る"
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.keyboardDismissMode = .interactive
        instructionsField.placeholder = "例: テスト前の確認として、年号と人物を中心に"
        instructionsField.clearButtonMode = .whileEditing
        instructionsField.returnKeyType = .done
        instructionsField.addAction(UIAction { [weak self] _ in self?.instructionsField.resignFirstResponder() }, for: .editingDidEndOnExit)
        NotificationCenter.default.addObserver(self, selector: #selector(jobsChanged), name: PodcastService.didChange, object: nil)
        PodcastService.shared.resume()
    }

    @objc private func jobsChanged() {
        tableView.reloadData()
    }

    private var jobs: [PodcastJob] {
        PodcastService.shared.jobs(for: docId).reversed()
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .jobs: jobs.count
        case nil: 0
        default: 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .format: "形式"
        case .length: "長さ"
        case .range: "範囲"
        case .instructions: "話してほしいこと（任意）"
        case .jobs: jobs.isEmpty ? nil : "作っているPodcast"
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .format:
            "ノートの内容をNotebookLMが2人の会話の音声にします。できるまで数分〜十数分かかり、できあがると「録音の一覧」に入ります。"
        case .start:
            errorText
        default:
            nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        cell.contentConfiguration = nil
        cell.selectionStyle = .none
        cell.accessoryView = nil
        switch Section(rawValue: indexPath.section) {
        case .format:
            embed(segmented(PodcastFormat.allCases.map(\.label), selected: PodcastFormat.allCases.firstIndex(of: format) ?? 0) { [weak self] index in
                self?.format = PodcastFormat.allCases[index]
            }, in: cell)
        case .length:
            embed(segmented(PodcastLength.allCases.map(\.label), selected: PodcastLength.allCases.firstIndex(of: length) ?? 0) { [weak self] index in
                self?.length = PodcastLength.allCases[index]
            }, in: cell)
        case .range:
            embed(segmented(
                ["すべてのページ（\(min(max(pageCount, 0), PodcastService.maxPages))）", "\(currentPage + 1)ページだけ"],
                selected: allPages ? 0 : 1
            ) { [weak self] index in
                self?.allPages = index == 0
            }, in: cell)
        case .instructions:
            embed(instructionsField, in: cell)
        case .start:
            var content = UIListContentConfiguration.cell()
            content.text = starting ? "送っています…" : "作り始める"
            content.image = UIImage(systemName: "waveform.badge.mic")
            content.textProperties.color = starting ? .secondaryLabel : .tintColor
            content.textProperties.font = .preferredFont(forTextStyle: .headline)
            cell.contentConfiguration = content
            cell.selectionStyle = starting ? .none : .default
            if starting {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                cell.accessoryView = spinner
            }
        case .jobs:
            let job = jobs[indexPath.row]
            var content = UIListContentConfiguration.subtitleCell()
            content.text = job.title
            content.secondaryText = job.state == "error" ? "できませんでした: \(job.error ?? "")" : job.stage
            content.secondaryTextProperties.color = job.state == "error" ? .systemRed : .secondaryLabel
            let symbol: String
            let tint: UIColor
            switch job.state {
            case "saved", "done": symbol = "checkmark.circle.fill"; tint = .systemGreen
            case "error": symbol = "exclamationmark.circle.fill"; tint = .systemRed
            default: symbol = "hourglass"; tint = .secondaryLabel
            }
            content.image = UIImage(systemName: symbol)
            content.imageProperties.tintColor = tint
            cell.contentConfiguration = content
        case nil:
            break
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard Section(rawValue: indexPath.section) == .start, !starting else { return }
        start()
    }

    private func segmented(_ titles: [String], selected: Int, onChange: @escaping @MainActor (Int) -> Void) -> UISegmentedControl {
        let control = UISegmentedControl(items: titles)
        control.selectedSegmentIndex = selected
        control.addAction(UIAction { [weak control] _ in
            guard let control else { return }
            onChange(control.selectedSegmentIndex)
        }, for: .valueChanged)
        return control
    }

    private func embed(_ view: UIView, in cell: UITableViewCell) {
        view.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(view)
        let margins = cell.contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            view.topAnchor.constraint(equalTo: margins.topAnchor),
            view.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
            view.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
        ])
    }

    // MARK: 作り始める

    private func start() {
        instructionsField.resignFirstResponder()
        starting = true
        errorText = nil
        tableView.reloadData()
        let format = format
        let length = length
        let allPages = allPages
        let title = allPages
            ? "\(noteTitle)（\(format.label)）"
            : "\(noteTitle) \(currentPage + 1)ページ（\(format.label)）"
        let instructions = (instructionsField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let pages = await loadPages(allPages)
                guard !pages.isEmpty else { throw NotifyServerError(message: "ページ画像を読み込めませんでした") }
                try await PodcastService.shared.start(
                    docId: docId,
                    title: title,
                    pageImages: pages,
                    pageIndex: currentPage,
                    format: format,
                    length: length,
                    instructions: instructions
                )
            } catch {
                errorText = error.localizedDescription
            }
            starting = false
            tableView.reloadData()
        }
    }
}
