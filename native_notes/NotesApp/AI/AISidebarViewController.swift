import UIKit

// 横に出す「学習アシスタント」（今のアプリの ai_sidebar.dart）。今のアプリは「4択・記述・学習ガイド・チャット」のタブ。
// ここではチャットを持ち、ほかのタブ（4択・記述・学習ガイドなど、別の画面）は呼ぶ側から渡す。

/// 学習アシスタントのタブ1つ（ほかの AI の画面）。
struct AISidebarTab {
    var title: String
    var symbolName: String
    var make: @MainActor () -> UIViewController
}

final class AISidebarViewController: UIViewController {
    private weak var host: NoteAIHost?
    private let extraTabs: [AISidebarTab]
    private let onClose: (() -> Void)?
    private let tabControl = UISegmentedControl()
    private let container = UIView()
    private var children_: [Int: UIViewController] = [:]
    private var current: UIViewController?

    init(host: NoteAIHost, extraTabs: [AISidebarTab], onClose: (() -> Void)?) {
        self.host = host
        self.extraTabs = extraTabs
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground

        let icon = UIImageView(image: UIImage(systemName: "text.bubble.fill"))
        icon.tintColor = .tintColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let titleLabel = UILabel()
        titleLabel.text = "学習アシスタント"
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        var items: [UIView] = [icon, titleLabel]
        if onClose != nil {
            let close = UIButton(type: .close, primaryAction: UIAction { [weak self] _ in self?.onClose?() })
            close.setContentHuggingPriority(.required, for: .horizontal)
            items.append(close)
        }
        let header = UIStackView(arrangedSubviews: items)
        header.axis = .horizontal
        header.spacing = 8
        header.alignment = .center
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        let titles = ["チャット"] + extraTabs.map(\.title)
        for (index, title) in titles.enumerated() {
            tabControl.insertSegment(withTitle: title, at: index, animated: false)
        }
        tabControl.selectedSegmentIndex = 0
        tabControl.isHidden = titles.count < 2
        tabControl.translatesAutoresizingMaskIntoConstraints = false
        tabControl.addAction(UIAction { [weak self] _ in self?.showTab(self?.tabControl.selectedSegmentIndex ?? 0) }, for: .valueChanged)
        view.addSubview(tabControl)

        container.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(container)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            tabControl.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            tabControl.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            tabControl.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            container.topAnchor.constraint(equalTo: (titles.count < 2 ? header.bottomAnchor : tabControl.bottomAnchor), constant: 8),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        showTab(0)
    }

    private func controller(for index: Int) -> UIViewController? {
        if let existing = children_[index] { return existing }
        let made: UIViewController
        if index == 0 {
            guard let host else { return nil }
            let chat = AIChatViewController(host: host)
            chat.showsCloseButton = false
            made = UINavigationController(rootViewController: chat)
        } else {
            let tab = extraTabs[index - 1]
            made = UINavigationController(rootViewController: tab.make())
        }
        children_[index] = made
        return made
    }

    private func showTab(_ index: Int) {
        guard let next = controller(for: index), next !== current else { return }
        if let current {
            current.willMove(toParent: nil)
            current.view.removeFromSuperview()
            current.removeFromParent()
        }
        addChild(next)
        next.view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(next.view)
        NSLayoutConstraint.activate([
            next.view.topAnchor.constraint(equalTo: container.topAnchor),
            next.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            next.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            next.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        next.didMove(toParent: self)
        current = next
    }
}
