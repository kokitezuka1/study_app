import UIKit

/// ノートの一覧。新規作成・開く・名前の変更・削除。
@MainActor
final class NotesListViewController: UITableViewController {
    private let store: DocumentStore
    private var notes: [StudyDocument] = []
    private static let cellID = "noteCell"

    init(store: DocumentStore) {
        self.store = store
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "ノート試作"
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .add,
            primaryAction: UIAction { [weak self] _ in self?.createNote() }
        )
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "newNoteButton"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.cellID)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    private func reload() {
        notes = store.listNotes()
        tableView.reloadData()
    }

    // MARK: 行

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        notes.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellID, for: indexPath)
        let note = notes[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = note.title
        content.secondaryText = note.updatedAt.formatted(date: .abbreviated, time: .shortened)
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "noteRow"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let id = notes[indexPath.row].id
        guard let document = try? store.load(id: id) else {
            showMessage("ノートを開けませんでした。")
            return
        }
        navigationController?.pushViewController(
            NoteEditorViewController(store: store, document: document),
            animated: true
        )
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let id = notes[indexPath.row].id
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            self?.confirmDelete(id: id)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    override func tableView(_ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let note = notes[indexPath.row]
        let rename = UIContextualAction(style: .normal, title: "名前を変える") { [weak self] _, _, done in
            self?.askNewTitle(for: note)
            done(true)
        }
        rename.backgroundColor = .systemBlue
        return UISwipeActionsConfiguration(actions: [rename])
    }

    // MARK: 操作

    private func createNote() {
        do {
            let document = try store.create(title: "無題のノート")
            navigationController?.pushViewController(
                NoteEditorViewController(store: store, document: document),
                animated: true
            )
        } catch {
            showMessage("ノートを作れませんでした: \(error.localizedDescription)")
        }
    }

    private func confirmDelete(id: String) {
        let alert = UIAlertController(
            title: "このノートを削除しますか？",
            message: "削除すると元に戻せません。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            do {
                try self.store.delete(id: id)
            } catch {
                self.showMessage("削除できませんでした: \(error.localizedDescription)")
            }
            self.reload()
        })
        present(alert, animated: true)
    }

    private func askNewTitle(for note: StudyDocument) {
        let alert = UIAlertController(title: "名前を変える", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = note.title
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "変える", style: .default) { [weak self, weak alert] _ in
            let title = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let self, !title.isEmpty else { return }
            do {
                try self.store.rename(id: note.id, to: title)
            } catch {
                self.showMessage("名前を変えられませんでした: \(error.localizedDescription)")
            }
            self.reload()
        })
        present(alert, animated: true)
    }

    private func showMessage(_ text: String) {
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
