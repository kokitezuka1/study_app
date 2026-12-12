import UIKit

/// ノートの一覧: 新規作成・開く・名前の変更・削除。
final class NoteListViewController: UITableViewController {
  private let store: NoteStore
  private let environment: AppEnvironment
  private var notes: [NoteSummary] = []

  private static let dateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "ja_JP")
    f.dateFormat = "M月d日 H:mm"
    return f
  }()

  init(store: NoteStore, environment: AppEnvironment) {
    self.store = store
    self.environment = environment
    super.init(style: .insetGrouped)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = "ノート試作"
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "note")
    tableView.accessibilityIdentifier = "noteList"
    let add = UIBarButtonItem(primaryAction: UIAction(
      image: UIImage(systemName: "plus")) { [weak self] _ in self?.createNote() })
    add.accessibilityIdentifier = "newNoteButton"
    add.accessibilityLabel = "新しいノート"
    navigationItem.rightBarButtonItem = add
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    reload()
  }

  private func reload() {
    notes = store.loadSummaries()
    tableView.reloadData()
    updateEmptyState()
  }

  private func updateEmptyState() {
    guard notes.isEmpty else {
      tableView.backgroundView = nil
      return
    }
    var config = UIContentUnavailableConfiguration.empty()
    config.image = UIImage(systemName: "square.and.pencil")
    config.text = "ノートがありません"
    config.secondaryText = "右上の＋で新しいノートを作れます。"
    tableView.backgroundView = UIContentUnavailableView(configuration: config)
  }

  // MARK: - 操作

  private func createNote() {
    let doc = StudyDocument.new(title: defaultTitle())
    store.saveNow(doc)
    open(doc)
  }

  private func defaultTitle() -> String {
    let base = "新しいノート"
    let titles = Set(notes.map(\.title))
    if !titles.contains(base) { return base }
    var n = 2
    while titles.contains("\(base) \(n)") { n += 1 }
    return "\(base) \(n)"
  }

  private func open(_ doc: StudyDocument) {
    let vc = NoteViewController(document: doc, store: store, environment: environment)
    navigationController?.pushViewController(vc, animated: true)
  }

  private func rename(_ summary: NoteSummary) {
    let alert = UIAlertController(title: "名前の変更", message: nil, preferredStyle: .alert)
    alert.addTextField { field in
      field.text = summary.title
      field.clearButtonMode = .whileEditing
      field.accessibilityIdentifier = "renameField"
    }
    alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
    alert.addAction(UIAlertAction(title: "変更", style: .default) { [weak self, weak alert] _ in
      guard let self else { return }
      let text = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty, var doc = self.store.load(id: summary.id) else { return }
      doc.title = text
      doc.touch()
      self.store.saveNow(doc)
      self.reload()
    })
    present(alert, animated: true)
  }

  private func confirmDelete(_ summary: NoteSummary, completion: ((Bool) -> Void)? = nil) {
    let alert = UIAlertController(
      title: "「\(summary.title)」を削除しますか？",
      message: "このノートは元に戻せません。",
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { _ in completion?(false) })
    alert.addAction(UIAlertAction(title: "削除", style: .destructive) { [weak self] _ in
      self?.store.delete(id: summary.id)
      self?.reload()
      completion?(true)
    })
    present(alert, animated: true)
  }

  // MARK: - 表

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    notes.count
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "note", for: indexPath)
    let note = notes[indexPath.row]
    var content = UIListContentConfiguration.subtitleCell()
    content.text = note.title
    if let date = StudyDocument.parseDate(note.updated) {
      content.secondaryText = "更新 " + Self.dateFormatter.string(from: date)
    }
    content.secondaryTextProperties.color = .secondaryLabel
    content.image = UIImage(systemName: "doc.text")
    cell.contentConfiguration = content
    cell.accessoryType = .disclosureIndicator
    cell.accessibilityIdentifier = "note-\(indexPath.row)"
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard let doc = store.load(id: notes[indexPath.row].id) else {
      reload()
      return
    }
    open(doc)
  }

  override func tableView(
    _ tableView: UITableView,
    trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
  ) -> UISwipeActionsConfiguration? {
    let note = notes[indexPath.row]
    let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
      self?.confirmDelete(note) { done($0) }
    }
    let rename = UIContextualAction(style: .normal, title: "名前の変更") { [weak self] _, _, done in
      self?.rename(note)
      done(true)
    }
    rename.backgroundColor = .systemBlue
    return UISwipeActionsConfiguration(actions: [delete, rename])
  }

  override func tableView(
    _ tableView: UITableView,
    contextMenuConfigurationForRowAt indexPath: IndexPath,
    point: CGPoint
  ) -> UIContextMenuConfiguration? {
    let note = notes[indexPath.row]
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      UIMenu(children: [
        UIAction(title: "名前の変更", image: UIImage(systemName: "pencil")) { _ in self?.rename(note) },
        UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
          self?.confirmDelete(note)
        },
      ])
    }
  }
}
