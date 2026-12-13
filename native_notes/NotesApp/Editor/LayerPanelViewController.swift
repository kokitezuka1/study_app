import UIKit

/// ページのレイヤーのシート（今のアプリの「ページのレイヤー」と、このアプリで足した手書きのレイヤー）。
/// - 上の段: 手書きのレイヤー（上のレイヤーほど上に出す）。タップで書くレイヤーを選ぶ。目で表示、鍵でロック。
///   左上の＋で足す。横にスワイプで名前の変更・削除。「並べ替え」でドラッグして並べ替える。
/// - 下の段: 今のアプリと同じ5つの層（元ページ・配置画像・手書き・テキスト・付箋と質問）の表示とロック。
/// 変更はどれも、編集画面の「元に戻す」で戻せる（Editor/PageBoardController.swift から渡す apply）。
@MainActor
final class LayerPanelViewController: UITableViewController {
    struct Source {
        /// 今のページのレイヤーの設定（ページが無くなっていれば nil）。
        var settings: () -> PageLayerSettings?
        /// そのレイヤーの線の数。
        var strokeCount: (String) -> Int
        /// ページを変える（操作の名前・変え方）。
        var apply: (String, (inout StudyPage) -> Void) -> Void
    }

    private enum Section: Int, CaseIterable {
        case ink, content
    }

    private let source: Source
    private var settings = PageLayerSettings()
    private static let cellID = "layer"

    init(source: Source) {
        self.source = source
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "ページのレイヤー"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.cellID)
        tableView.allowsSelectionDuringEditing = false
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .add,
            primaryAction: UIAction(title: "レイヤーを追加") { [weak self] _ in self?.addLayer() }
        )
        navigationItem.leftBarButtonItem?.accessibilityIdentifier = "addInkLayer"
        updateRightItems()
        reload()
    }

    private func updateRightItems() {
        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let reorder = UIBarButtonItem(
            title: tableView.isEditing ? "並べ替え終了" : "並べ替え",
            primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.tableView.setEditing(!self.tableView.isEditing, animated: true)
                self.updateRightItems()
            }
        )
        reorder.isEnabled = settings.inkLayers.count > 1 || tableView.isEditing
        navigationItem.rightBarButtonItems = [done, reorder]
    }

    /// ページの今の設定を読み直して表を作り直す。
    private func reload() {
        guard let current = source.settings() else {
            dismiss(animated: true)
            return
        }
        settings = current
        tableView.reloadData()
        updateRightItems()
    }

    private func apply(_ actionName: String, _ change: (inout StudyPage) -> Void) {
        source.apply(actionName, change)
        reload()
    }

    // MARK: 手書きのレイヤー（表の行 ↔ 下からの番号）

    /// 表の行（上のレイヤーが先）→ レイヤー。
    private func inkLayer(row: Int) -> InkLayer? {
        let index = settings.inkLayers.count - 1 - row
        return settings.inkLayers.indices.contains(index) ? settings.inkLayers[index] : nil
    }

    private func addLayer() {
        apply("レイヤーを追加") { page in
            page.layerSettings.addInkLayer()
        }
    }

    private func setActive(_ id: String) {
        guard id != settings.activeInkLayerID else { return }
        apply("書くレイヤーの変更") { page in
            page.layerSettings.setActive(id)
        }
    }

    private func toggleVisible(_ id: String) {
        apply("レイヤーの表示") { page in
            page.layerSettings.updateInkLayer(id: id) { $0.visible.toggle() }
        }
    }

    private func toggleLocked(_ id: String) {
        apply("レイヤーのロック") { page in
            page.layerSettings.updateInkLayer(id: id) { $0.locked.toggle() }
        }
    }

    private func rename(_ layer: InkLayer) {
        let alert = UIAlertController(title: "レイヤーの名前", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = layer.name
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "変更", style: .default) { [weak self, weak alert] _ in
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty, text != layer.name else { return }
            let id = layer.id
            self?.apply("レイヤーの名前の変更") { page in
                page.layerSettings.updateInkLayer(id: id) { $0.name = text }
            }
        })
        present(alert, animated: true)
    }

    private func delete(_ layer: InkLayer) {
        let id = layer.id
        let count = source.strokeCount(id)
        guard count > 0 else {
            apply("レイヤーの削除") { page in page.removeInkLayer(id: id) }
            return
        }
        let alert = UIAlertController(
            title: "「\(layer.name)」を削除しますか？",
            message: "このレイヤーの線（\(count)本）も消えます。元に戻すで戻せます。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { [weak self] _ in
            self?.apply("レイヤーの削除") { page in page.removeInkLayer(id: id) }
        })
        present(alert, animated: true)
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .ink: "手書きのレイヤー"
        case .content: "ページの層"
        case nil: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .ink: "タップで書くレイヤーを選びます。上のレイヤーほど手前に重なります。"
        case .content: "このページだけに当たります。隠した層は PDF などの書き出しにも出しません。"
        case nil: nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .ink: settings.inkLayers.count
        case .content: PageContentLayer.sheetOrder.count
        case nil: 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellID, for: indexPath)
        var content = cell.defaultContentConfiguration()
        content.secondaryTextProperties.color = .secondaryLabel
        switch Section(rawValue: indexPath.section) {
        case .ink:
            guard let layer = inkLayer(row: indexPath.row) else { break }
            let active = layer.id == settings.activeInkLayerID
            content.text = layer.name
            let count = source.strokeCount(layer.id)
            content.secondaryText = active ? "書くレイヤー・線 \(count)本" : "線 \(count)本"
            content.image = UIImage(systemName: active ? "pencil.circle.fill" : "circle")
            let accent: UIColor = DotTheme.isOn ? DotTheme.accent : UIColor.tintColor
            content.imageProperties.tintColor = active ? accent : UIColor.tertiaryLabel
            let id = layer.id
            cell.accessoryView = toggleButtons(
                visible: layer.visible, locked: layer.locked, lockEnabled: true,
                onVisible: { [weak self] in self?.toggleVisible(id) },
                onLock: { [weak self] in self?.toggleLocked(id) }
            )
            cell.accessibilityIdentifier = "inkLayer"
            cell.selectionStyle = .default
        case .content:
            let layer = PageContentLayer.sheetOrder[indexPath.row]
            content.text = layer.title
            content.secondaryText = settings.isLocked(layer) ? "ロック中" : "編集可能"
            content.image = UIImage(systemName: layer.symbolName)
            content.imageProperties.tintColor = .secondaryLabel
            cell.accessoryView = toggleButtons(
                visible: settings.isVisible(layer), locked: settings.isLocked(layer),
                // 元ページは、いつもロック（今のアプリと同じ）。
                lockEnabled: layer != .background,
                onVisible: { [weak self] in
                    guard let self else { return }
                    let next = !self.settings.isVisible(layer)
                    self.apply("レイヤーの表示") { page in page.layerSettings.visible[layer] = next }
                },
                onLock: { [weak self] in
                    guard let self else { return }
                    let next = !self.settings.isLocked(layer)
                    self.apply("レイヤーのロック") { page in page.layerSettings.locked[layer] = next }
                }
            )
            cell.accessibilityIdentifier = "contentLayer"
            cell.selectionStyle = .none
        case nil:
            break
        }
        cell.contentConfiguration = content
        return cell
    }

    /// 行の右の、目（表示）と鍵（ロック）のボタン。
    private func toggleButtons(visible: Bool, locked: Bool, lockEnabled: Bool,
                               onVisible: @escaping () -> Void, onLock: @escaping () -> Void) -> UIView {
        func button(_ symbol: String, label: String, action: @escaping () -> Void) -> UIButton {
            let button = UIButton(type: .system, primaryAction: UIAction { _ in action() })
            button.setImage(UIImage(systemName: symbol), for: .normal)
            button.accessibilityLabel = label
            button.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
            return button
        }
        let eye = button(visible ? "eye" : "eye.slash", label: visible ? "非表示にする" : "表示する", action: onVisible)
        let lock = button(locked ? "lock.fill" : "lock.open", label: locked ? "ロック解除" : "ロック", action: onLock)
        lock.isEnabled = lockEnabled
        if !visible { eye.tintColor = .secondaryLabel }
        let stack = UIStackView(arrangedSubviews: [eye, lock])
        stack.axis = .horizontal
        stack.spacing = 4
        stack.frame = CGRect(x: 0, y: 0, width: 84, height: 40)
        return stack
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard Section(rawValue: indexPath.section) == .ink, let layer = inkLayer(row: indexPath.row) else { return }
        setActive(layer.id)
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard Section(rawValue: indexPath.section) == .ink, let layer = inkLayer(row: indexPath.row) else { return nil }
        let renameAction = UIContextualAction(style: .normal, title: "名前") { [weak self] _, _, done in
            self?.rename(layer)
            done(true)
        }
        var actions = [renameAction]
        if settings.inkLayers.count > 1 {
            let deleteAction = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
                self?.delete(layer)
                done(true)
            }
            actions.insert(deleteAction, at: 0)
        }
        return UISwipeActionsConfiguration(actions: actions)
    }

    // MARK: 並べ替え（手書きのレイヤーだけ）

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        Section(rawValue: indexPath.section) == .ink && settings.inkLayers.count > 1
    }

    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
        .none
    }

    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool {
        false
    }

    override func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath,
                            toProposedIndexPath proposedDestinationIndexPath: IndexPath) -> IndexPath {
        guard proposedDestinationIndexPath.section == Section.ink.rawValue else {
            let last = max(settings.inkLayers.count - 1, 0)
            return IndexPath(row: proposedDestinationIndexPath.section < Section.ink.rawValue ? 0 : last, section: Section.ink.rawValue)
        }
        return proposedDestinationIndexPath
    }

    override func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        let count = settings.inkLayers.count
        let from = count - 1 - sourceIndexPath.row
        let to = count - 1 - destinationIndexPath.row
        guard from != to else { return }
        source.apply("レイヤーの並べ替え") { page in
            page.moveInkLayer(from: from, to: to)
        }
        // 表は動かした後の並びになっているので、設定だけ読み直す（行を作り直すのは次の回り）。
        if let current = source.settings() { settings = current }
        Task { @MainActor [weak self] in self?.tableView.reloadData() }
    }
}
