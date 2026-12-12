import UIKit

/// 「機能を探す」の1行: 機能の名前と、ふだんどこにあるか（「⋯ › 覚える」など）。
@MainActor
struct FeatureEntry {
    let title: String
    let place: String
    let image: UIImage?
    let action: UIAction
}

/// 「機能を探す」: 画面のボタンとメニューを全部たどって、名前で探せる一覧にする。
/// 実際のメニューから作るので、機能を足したり場所を変えたりしても、ここを直す必要はない。
/// 選ぶとその機能をそのまま動かす。行の下に置き場所を出すので、次からは自分で開ける。
@MainActor
enum FeatureFinder {
    /// メニューの木を平らにする。題名のある UIMenu は道筋に入れ、題名の無い塊はそのまま中を見る。
    /// 使えない（灰色の）項目と、あとから中身を作るメニュー（UIDeferredMenuElement）は入れない。
    static func entries(from elements: [UIMenuElement], place: [String]) -> [FeatureEntry] {
        var result: [FeatureEntry] = []
        for element in elements {
            if let menu = element as? UIMenu {
                let next = menu.title.isEmpty ? place : place + [menu.title]
                result += entries(from: menu.children, place: next)
            } else if let action = element as? UIAction {
                if action.attributes.contains(.disabled) || action.attributes.contains(.hidden) { continue }
                if action.title.isEmpty { continue }
                result.append(FeatureEntry(
                    title: action.title,
                    place: place.joined(separator: " › "),
                    image: action.image,
                    action: action
                ))
            }
        }
        return result
    }

    /// ボタン1つ（押すと動くもの）を1行にする。
    static func entry(_ title: String, place: String, symbol: String, run: @escaping @MainActor () -> Void) -> FeatureEntry {
        FeatureEntry(
            title: title,
            place: place,
            image: UIImage(systemName: symbol),
            action: UIAction(title: title, image: UIImage(systemName: symbol)) { _ in run() }
        )
    }

    /// 探す画面をシートで出す。同じ名前で同じ場所の行は1つにまとめる。
    static func present(from presenter: UIViewController, entries: [FeatureEntry]) {
        var seen = Set<String>()
        let unique = entries.filter { seen.insert($0.title + "\u{1F}" + $0.place).inserted }
        let list = FeatureFinderViewController(entries: unique)
        let nav = UINavigationController(rootViewController: list)
        nav.modalPresentationStyle = .formSheet
        presenter.present(nav, animated: true)
    }

    /// 探すための形にそろえる（ひらがなとカタカナ、全角と半角、大文字と小文字を同じに見る）。
    static func normalize(_ text: String) -> String {
        let katakana = text.applyingTransform(.hiraganaToKatakana, reverse: false) ?? text
        return katakana.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    /// 空白で区切った言葉が、名前か置き場所に全部入っている行だけを残す。
    static func filter(_ entries: [FeatureEntry], query: String) -> [FeatureEntry] {
        let words = normalize(query).split(whereSeparator: { $0 == " " || $0 == "　" }).map(String.init)
        guard !words.isEmpty else { return entries }
        return entries.filter { entry in
            let haystack = normalize(entry.title + " " + entry.place)
            return words.allSatisfy { haystack.contains($0) }
        }
    }
}

/// 「機能を探す」の画面。上の検索欄に打つと絞り込み、行を押すと閉じてからその機能を動かす。
@MainActor
final class FeatureFinderViewController: UITableViewController, UISearchResultsUpdating {
    private let allEntries: [FeatureEntry]
    private var shown: [FeatureEntry]
    private let searchController = UISearchController(searchResultsController: nil)
    /// 閉じ終わってから動かす機能（閉じる前に別の画面を出すと失敗するため）。
    private var pendingAction: UIAction?

    init(entries: [FeatureEntry]) {
        allEntries = entries
        shown = entries
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "機能を探す"
        tableView.accessibilityIdentifier = "featureFinder"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "feature")
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.hidesNavigationBarDuringPresentation = false
        searchController.searchBar.placeholder = "機能の名前（例: 単語帳、録音、定規）"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 開いたらすぐ打てるようにする。
        searchController.isActive = true
        DispatchQueue.main.async { [weak self] in
            self?.searchController.searchBar.becomeFirstResponder()
        }
    }

    func updateSearchResults(for searchController: UISearchController) {
        shown = FeatureFinder.filter(allEntries, query: searchController.searchBar.text ?? "")
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        shown.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        shown.isEmpty ? "見つかりませんでした。ほかの言い方でも探せます。" : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "feature", for: indexPath)
        let entry = shown[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = entry.title
        content.secondaryText = entry.place.isEmpty ? nil : "場所: \(entry.place)"
        content.secondaryTextProperties.color = .secondaryLabel
        content.image = entry.image
        cell.contentConfiguration = content
        cell.accessibilityIdentifier = "feature-\(entry.title)"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        pendingAction = shown[indexPath.row].action
        // 検索欄が開いていても、出してくれた画面からまとめて閉じる。
        let host = navigationController?.presentingViewController ?? presentingViewController ?? self
        host.dismiss(animated: true) { [self] in
            let action = pendingAction
            pendingAction = nil
            action?.performWithSender(nil, target: nil)
        }
    }
}
