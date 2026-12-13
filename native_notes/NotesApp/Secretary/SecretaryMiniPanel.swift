import UIKit

// 小さな秘書の窓（今のアプリの secretary_dock.dart の小さなパネル）。
// 右下の秘書ボタンを押すと、ボタンの上に幅 340 の窓が出る。今日の声かけ（上から3つ）・最近の会話（4つ）・
// 承認待ち・朝のまとめの気になる所・秘書が最後にやったこと（戻せる）と、ひとこと送る欄。
// 「全部を開く」で秘書の画面（Secretary.present）。中身の部品は秘書の画面と同じサービスを読む。

/// 窓に出す中身（画面から切り離して試せるように）。
struct SecretaryMiniSummary: Equatable {
    var notes: [SecretaryNote]
    var messages: [SecretaryMessage]
    var logins: Int
    var approvals: Int
    var badSections: [String]
    var lastDid: SecretaryUndoItem?

    static let noteLimit = 3
    static let messageLimit = 4

    /// - notes: 今日の声かけ（新しい順）。messages: 会話（古い順）。undo: 秘書がやったこと（新しい順）。
    static func make(notes: [SecretaryNote], messages: [SecretaryMessage], logins: Int, approvals: Int,
                     report: SecretaryReport?, undo: [SecretaryUndoItem], canUndo: (String) -> Bool) -> SecretaryMiniSummary {
        SecretaryMiniSummary(
            notes: Array(notes.prefix(noteLimit)),
            messages: Array(messages.suffix(messageLimit)),
            logins: logins,
            approvals: approvals,
            badSections: report?.badSections.map(\.title) ?? [],
            lastDid: undo.first { canUndo($0.id) }
        )
    }

    var isEmpty: Bool {
        notes.isEmpty && messages.isEmpty && logins == 0 && approvals == 0 && badSections.isEmpty && lastDid == nil
    }
}

@MainActor
enum SecretaryMiniPanel {
    /// 外枠に秘書ボタンを置き、押したら小さな窓を出す（ボタンは置いたままにする）。
    @discardableResult
    static func installDock(in host: UIViewController, environment: SecretaryEnvironment) -> SecretaryDockButton {
        let button = Secretary.installDock(in: host, environment: environment)
        button.onOpen = { [weak host, weak button] in
            guard let host, let button else { return }
            present(from: host, source: button, environment: environment)
        }
        return button
    }

    /// ボタンの上に小さな窓を出す（iPhone でもシートにしない）。
    static func present(from host: UIViewController, source: UIView, environment: SecretaryEnvironment) {
        // 前に出しているものがあれば、その上に出す。
        var presenter = host
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        let panel = SecretaryMiniPanelViewController(environment: environment) { [weak host] in
            guard let host else { return }
            Secretary.present(from: host, environment: environment)
        }
        panel.modalPresentationStyle = .popover
        panel.preferredContentSize = CGSize(width: 340, height: 440)
        if let popover = panel.popoverPresentationController {
            popover.sourceView = source
            popover.sourceRect = source.bounds
            popover.permittedArrowDirections = [.down, .right]
            popover.delegate = panel
        }
        presenter.present(panel, animated: true)
    }
}

@MainActor
final class SecretaryMiniPanelViewController: UIViewController, UIPopoverPresentationControllerDelegate, UITextFieldDelegate {
    private let environment: SecretaryEnvironment
    private let openFull: @MainActor () -> Void
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let field = UITextField()
    private let sendButton = UIButton(type: .system)

    init(environment: SecretaryEnvironment, openFull: @escaping @MainActor () -> Void) {
        self.environment = environment
        self.openFull = openFull
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private var service: SecretaryService { environment.service }

    private var deviceName: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    }

    // iPhone でもシートにせず、ボタンの上の窓のままにする。
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let title = UILabel()
        title.text = "秘書"
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        var openConfig = UIButton.Configuration.plain()
        openConfig.title = "全部を開く"
        openConfig.image = UIImage(systemName: "arrow.up.left.and.arrow.down.right")
        openConfig.imagePadding = 4
        openConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 0)
        let openButton = UIButton(configuration: openConfig, primaryAction: UIAction { [weak self] _ in self?.expand() })
        openButton.accessibilityIdentifier = "secretaryMiniOpenAll"
        let header = UIStackView(arrangedSubviews: [title, UIView(), openButton])
        header.alignment = .center

        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = true
        scroll.addSubview(stack)

        field.placeholder = "秘書にひとこと"
        field.borderStyle = .roundedRect
        field.returnKeyType = .send
        field.delegate = self
        field.accessibilityIdentifier = "secretaryMiniField"
        var sendConfig = UIButton.Configuration.filled()
        sendConfig.image = UIImage(systemName: "arrow.up")
        sendConfig.cornerStyle = .capsule
        sendButton.configuration = sendConfig
        sendButton.accessibilityLabel = "送る"
        sendButton.addAction(UIAction { [weak self] _ in self?.send() }, for: .primaryActionTriggered)
        let input = UIStackView(arrangedSubviews: [field, sendButton])
        input.spacing = 8
        input.alignment = .center

        for v in [header, scroll, input] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: guide.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            input.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            input.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            input.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            input.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
            sendButton.widthAnchor.constraint(equalToConstant: 36),
            sendButton.heightAnchor.constraint(equalToConstant: 36),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16),
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(serviceChanged), name: SecretaryService.didChange, object: nil)
        rebuild()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        service.markNotesSeen()
    }

    @objc private func serviceChanged() { rebuild() }

    private var summary: SecretaryMiniSummary {
        let service = self.service
        return SecretaryMiniSummary.make(
            notes: service.notesToday(),
            messages: service.conversation(),
            logins: service.pendingLogins().count,
            approvals: service.pendingApprovals().count,
            report: service.report(),
            undo: service.undoItems(),
            canUndo: { service.canUndo($0) }
        )
    }

    private func rebuild() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let s = summary
        sendButton.isEnabled = environment.isConnected
        field.isEnabled = environment.isConnected

        if !environment.isConnected {
            stack.addArrangedSubview(caption("秘書のサーバーにつながっていません。設定の「秘書」でつなぐと、ここから話しかけられます。"))
        }
        if s.logins + s.approvals > 0 {
            var parts: [String] = []
            if s.logins > 0 { parts.append("ログインの承認待ち \(s.logins)件") }
            if s.approvals > 0 { parts.append("承認待ち \(s.approvals)件") }
            stack.addArrangedSubview(rowButton(parts.joined(separator: "・"), symbol: "exclamationmark.bubble", tint: .systemOrange) { [weak self] in
                self?.expand()
            })
        }
        if !s.badSections.isEmpty {
            stack.addArrangedSubview(rowButton("朝のまとめ: " + s.badSections.joined(separator: "・"), symbol: "sun.max.trianglebadge.exclamationmark", tint: .systemRed) { [weak self] in
                self?.expand()
            })
        }
        if !s.notes.isEmpty {
            stack.addArrangedSubview(sectionTitle("今日の声かけ"))
            for note in s.notes {
                stack.addArrangedSubview(body(note.headline, symbol: Self.symbol(for: note)))
            }
        }
        if let did = s.lastDid {
            let line = UIStackView(arrangedSubviews: [body("やったこと: \(did.title)", symbol: "checkmark.circle")])
            var undoConfig = UIButton.Configuration.bordered()
            undoConfig.title = "戻す"
            undoConfig.buttonSize = .mini
            let undo = UIButton(configuration: undoConfig, primaryAction: UIAction { [weak self] _ in self?.confirmUndo(did) })
            undo.setContentHuggingPriority(.required, for: .horizontal)
            line.addArrangedSubview(undo)
            line.alignment = .center
            line.spacing = 8
            stack.addArrangedSubview(line)
        }
        if !s.messages.isEmpty {
            stack.addArrangedSubview(sectionTitle("最近の会話"))
            for message in s.messages {
                let label = body((message.isUser ? "あなた: " : "秘書: ") + message.text, symbol: nil)
                label.textColor = message.isUser ? .secondaryLabel : .label
                stack.addArrangedSubview(label)
            }
        }
        if service.thinking {
            stack.addArrangedSubview(caption("考えています…"))
        }
        if s.isEmpty, environment.isConnected, !service.thinking {
            stack.addArrangedSubview(caption("今日はまだ声かけがありません。下の欄から話しかけられます。"))
        }
    }

    // MARK: 部品

    private static func symbol(for note: SecretaryNote) -> String {
        switch note.level {
        case "warn": "exclamationmark.triangle"
        case "alert": "exclamationmark.octagon"
        case "praise": "hand.thumbsup"
        default: "bubble.left"
        }
    }

    private func sectionTitle(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .caption1)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        return label
    }

    private func caption(_ text: String) -> UILabel {
        let label = sectionTitle(text)
        label.numberOfLines = 0
        return label
    }

    private func body(_ text: String, symbol: String?) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 3
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        if let symbol, let image = UIImage(systemName: symbol) {
            let attachment = NSTextAttachment(image: image.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal))
            let line = NSMutableAttributedString(attachment: attachment)
            line.append(NSAttributedString(string: " " + text))
            line.addAttribute(.font, value: label.font as Any, range: NSRange(location: 0, length: line.length))
            label.attributedText = line
        } else {
            label.text = text
        }
        return label
    }

    private func rowButton(_ title: String, symbol: String, tint: UIColor, action: @escaping @MainActor () -> Void) -> UIButton {
        var config = UIButton.Configuration.tinted()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 6
        config.baseForegroundColor = tint
        config.baseBackgroundColor = tint
        config.titleLineBreakMode = .byTruncatingTail
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.contentHorizontalAlignment = .leading
        return button
    }

    // MARK: 操作

    private func expand() {
        let open = openFull
        dismiss(animated: true) { open() }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        send()
        return false
    }

    private func send() {
        let text = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, environment.isConnected else { return }
        field.text = ""
        let service = self.service
        let device = deviceName
        Task {
            _ = await service.send(text, device: device)
        }
        rebuild()
    }

    private func confirmUndo(_ item: SecretaryUndoItem) {
        let alert = UIAlertController(title: "戻しますか？", message: item.title, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "戻す", style: .destructive) { [weak self] _ in
            guard let service = self?.service else { return }
            Task { await service.undo(item.id) }
        })
        present(alert, animated: true)
    }
}
