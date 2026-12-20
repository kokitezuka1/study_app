import UIKit

/// 道具（消しゴム・投げ縄・テキスト・暗記マーカー）の細かい設定を、ふきだしの表で出す。
/// 選んでいる道具をもう一度押した時に開く。中身は、その道具の長押しのメニューと同じ（同じ処理を呼ぶ）。
/// 項目を押すと、そのメニューの項目を押した時と同じことをして閉じる。
@MainActor
final class ToolDetailViewController: UITableViewController {
    private struct Section {
        var title: String?
        var elements: [UIMenuElement]
    }

    private let menu: UIMenu
    private var sections: [Section] = []
    /// UIAction を、メニューの外から呼ぶための見えないボタン（sendAction で同じ処理を動かす）。
    private let invoker = UIButton(type: .system)

    init(title: String, menu: UIMenu) {
        self.menu = menu
        super.init(style: .insetGrouped)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        // 上に並ぶ項目と、まとまり（区切りのあるメニュー）を、表の区分にする。
        var loose: [UIMenuElement] = []
        for element in menu.children {
            if let sub = element as? UIMenu, sub.options.contains(.displayInline) {
                if !loose.isEmpty { sections.append(Section(title: nil, elements: loose)); loose = [] }
                let shown = sub.children.filter(Self.isShowable)
                if !shown.isEmpty { sections.append(Section(title: sub.title.isEmpty ? nil : sub.title, elements: shown)) }
            } else if Self.isShowable(element) {
                loose.append(element)
            }
        }
        if !loose.isEmpty { sections.append(Section(title: nil, elements: loose)) }
        if navigationController?.viewControllers.first === self {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
    }

    /// 表に出せる項目（あとで中身が決まる項目は出せない）。
    private static func isShowable(_ element: UIMenuElement) -> Bool {
        element is UIAction || element is UIMenu
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].elements.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let element = sections[indexPath.section].elements[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.secondaryTextProperties.color = .secondaryLabel
        cell.accessoryType = .none
        cell.selectionStyle = .default
        if let action = element as? UIAction {
            content.text = action.title
            content.secondaryText = action.subtitle
            content.image = action.image
            if action.attributes.contains(.destructive) {
                content.textProperties.color = .systemRed
                content.imageProperties.tintColor = .systemRed
            }
            if action.attributes.contains(.disabled) {
                content.textProperties.color = .tertiaryLabel
                cell.selectionStyle = .none
            }
            cell.accessoryType = action.state == .on ? .checkmark : .none
        } else if let sub = element as? UIMenu {
            content.text = sub.title
            content.image = sub.image
            // 今選んでいるものを右に出す（中の ✓ の付いた項目）。
            content.secondaryText = sub.children.compactMap { $0 as? UIAction }.first { $0.state == .on }?.title
            cell.accessoryType = .disclosureIndicator
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let element = sections[indexPath.section].elements[indexPath.row]
        if let action = element as? UIAction {
            guard !action.attributes.contains(.disabled) else { return }
            invoker.sendAction(action)
            dismiss(animated: true)
        } else if let sub = element as? UIMenu {
            navigationController?.pushViewController(ToolDetailViewController(title: sub.title, menu: sub), animated: true)
        }
    }

    /// ふきだし（狭い画面では下からのシート）で出す。
    static func present(title: String, menu: UIMenu, from host: UIViewController, item: UIBarButtonItem?) {
        let detail = ToolDetailViewController(title: title, menu: menu)
        let navigation = UINavigationController(rootViewController: detail)
        navigation.modalPresentationStyle = .popover
        navigation.preferredContentSize = CGSize(width: 340, height: 480)
        if let popover = navigation.popoverPresentationController {
            if let item {
                popover.sourceItem = item
            } else {
                popover.sourceView = host.view
                popover.sourceRect = CGRect(x: host.view.bounds.midX, y: 0, width: 1, height: 1)
            }
            let sheet = popover.adaptiveSheetPresentationController
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        host.present(navigation, animated: true)
    }
}
