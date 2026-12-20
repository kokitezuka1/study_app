import UIKit

/// 共有シートの「ノートに送る」。小さなシートに何を送るかを出し、「送る」で App Group の受信箱へ写して閉じる。
/// ノートに取り込むのはアプリ（次に前面に来たとき。SharedImportCoordinator）。
final class ShareViewController: UIViewController {
    private let navigationBar = UINavigationBar()
    private let barItem = UINavigationItem(title: "ノートに送る")
    private lazy var sendButton = UIBarButtonItem(title: "送る", style: .done, target: self, action: #selector(send))
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let nameField = UITextField()
    private let footnoteLabel = UILabel()
    /// 送り先（nil は新しいノート）。
    private var destination: SharedRecentNote?
    private let destinationButton = UIButton(type: .system)
    private var fieldCard: UIView?

    private var attachments: [ShareAttachment] = []
    private var writer: SharedInboxWriter?
    private var sendTask: Task<Void, Never>?
    private var isCancelling = false
    private var didWarnUnavailable = false

    override func viewDidLoad() {
        super.viewDidLoad()
        writer = SharedInboxWriter()
        if let writer {
            // 前に途中で終わった残りを片付ける（1日より古いものだけ）。
            Task.detached(priority: .utility) { writer.sweepOrphans() }
        }
        let inputItems = extensionContext?.inputItems ?? []
        attachments = ShareAttachment.collect(from: inputItems)
        var contentText: String?
        for case let item as NSExtensionItem in inputItems {
            if let text = (item.attributedContentText ?? item.attributedTitle)?.string, SharedInboxItem.clean(text) != nil {
                contentText = text
                break
            }
        }
        configureUI(summary: ShareSummary(attachments, contentText: contentText))
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if writer == nil, !didWarnUnavailable {
            didWarnUnavailable = true
            showAlert(
                title: "ノートに送れません",
                message: "アプリとの受け渡しの場所（App Group）を開けませんでした。アプリの署名の設定を確かめてください。"
            )
        }
    }

    // MARK: 見た目

    private func configureUI(summary: ShareSummary) {
        view.backgroundColor = .systemGroupedBackground
        preferredContentSize = CGSize(width: 540, height: 300)

        navigationBar.translatesAutoresizingMaskIntoConstraints = false
        navigationBar.items = [barItem]
        barItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        barItem.rightBarButtonItem = sendButton
        sendButton.isEnabled = writer != nil && summary.sendableCount > 0
        spinner.hidesWhenStopped = false

        // 送るもの（記号・種類と数・名前）。
        iconView.image = UIImage(systemName: summary.symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .regular))
        iconView.contentMode = .center
        iconView.tintColor = .tintColor
        iconView.backgroundColor = .tertiarySystemFill
        iconView.layer.cornerRadius = 10
        iconView.layer.cornerCurve = .continuous
        iconView.clipsToBounds = true
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = summary.title
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 2

        detailLabel.text = summary.detail
        detailLabel.isHidden = summary.detail == nil
        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 3

        let texts = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        texts.axis = .vertical
        texts.spacing = 2
        let row = UIStackView(arrangedSubviews: [iconView, texts])
        row.axis = .horizontal
        row.spacing = 12
        row.alignment = .center
        let itemCard = Self.card(containing: row, insets: NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))

        // 新しいノートの名前（空ならアプリが付ける）。
        nameField.placeholder = "ノートの名前（なくてもよい）"
        nameField.font = .preferredFont(forTextStyle: .body)
        nameField.adjustsFontForContentSizeCategory = true
        nameField.clearButtonMode = .whileEditing
        nameField.returnKeyType = .done
        nameField.accessibilityLabel = "新しいノートの名前"
        nameField.addTarget(self, action: #selector(nameFieldDidEnd), for: .editingDidEndOnExit)
        let fieldCard = Self.card(containing: nameField, insets: NSDirectionalEdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14))
        self.fieldCard = fieldCard

        // 送り先: 新しいノート、または最近のノート（アプリが App Group に書いた一覧）。
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "chevron.up.chevron.down")
        config.imagePlacement = .trailing
        config.imagePadding = 6
        config.contentInsets = .zero
        destinationButton.configuration = config
        destinationButton.showsMenuAsPrimaryAction = true
        destinationButton.contentHorizontalAlignment = .leading
        let destinationLabel = UILabel()
        destinationLabel.text = "送り先"
        destinationLabel.font = .preferredFont(forTextStyle: .body)
        destinationLabel.setContentHuggingPriority(.required, for: .horizontal)
        let destinationRow = UIStackView(arrangedSubviews: [destinationLabel, destinationButton])
        destinationRow.axis = .horizontal
        destinationRow.spacing = 12
        let destinationCard = Self.card(containing: destinationRow, insets: NSDirectionalEdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14))
        updateDestination(nil)

        footnoteLabel.text = "ノートを開くと、新しいノートとして取り込まれます。"
        footnoteLabel.font = .preferredFont(forTextStyle: .footnote)
        footnoteLabel.adjustsFontForContentSizeCategory = true
        footnoteLabel.textColor = .secondaryLabel
        footnoteLabel.numberOfLines = 0

        let content = UIStackView(arrangedSubviews: [itemCard, destinationCard, fieldCard, footnoteLabel])
        content.axis = .vertical
        content.spacing = 12
        content.setCustomSpacing(8, after: fieldCard)
        content.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(navigationBar)
        view.addSubview(content)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            navigationBar.topAnchor.constraint(equalTo: guide.topAnchor),
            navigationBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            navigationBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 48),
            iconView.heightAnchor.constraint(equalToConstant: 48),
            content.topAnchor.constraint(equalTo: navigationBar.bottomAnchor, constant: 16),
            content.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            content.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor, constant: -16),
        ])
    }

    /// 送り先を変える（nil は新しいノート）。今あるノートを選んだら、名前の欄は隠す。
    private func updateDestination(_ note: SharedRecentNote?) {
        destination = note
        destinationButton.configuration?.title = note?.title ?? "新しいノート"
        fieldCard?.isHidden = note != nil
        footnoteLabel.text = note == nil
            ? "ノートを開くと、新しいノートとして取り込まれます。"
            : "ノートを開くと、「\(note!.title)」の最後に足されます。"
        let recent = SharedRecentNotes.read()
        var items: [UIMenuElement] = [
            UIAction(title: "新しいノート", image: UIImage(systemName: "plus"), state: note == nil ? .on : .off) { [weak self] _ in
                self?.updateDestination(nil)
            },
        ]
        if !recent.isEmpty {
            items.append(UIMenu(title: "最近のノートに足す", options: .displayInline, children: recent.map { entry in
                UIAction(title: entry.title, state: entry.id == note?.id ? .on : .off) { [weak self] _ in
                    self?.updateDestination(entry)
                }
            }))
        }
        destinationButton.menu = UIMenu(children: items)
    }

    /// 設定アプリのような角丸の札。
    private static func card(containing child: UIView, insets: NSDirectionalEdgeInsets) -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 12
        card.layer.cornerCurve = .continuous
        child.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: card.topAnchor, constant: insets.top),
            child.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -insets.bottom),
            child.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: insets.leading),
            child.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -insets.trailing),
        ])
        return card
    }

    private func setBusy(_ busy: Bool) {
        if busy {
            spinner.startAnimating()
            barItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
        } else {
            spinner.stopAnimating()
            barItem.rightBarButtonItem = sendButton
        }
        nameField.isEnabled = !busy
    }

    private func showAlert(title: String, message: String) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: 操作

    @objc private func nameFieldDidEnd() {
        nameField.resignFirstResponder()
    }

    @objc private func send() {
        guard sendTask == nil, let writer else { return }
        let targets = attachments.filter { $0.kind != .unsupported }
        guard !targets.isEmpty else { return }
        view.endEditing(true)
        let title = SharedInboxItem.clean(nameField.text).map { String($0.prefix(80)) }
        let destinationID = destination?.id
        setBusy(true)
        sendTask = Task { [weak self] in
            let outcome = await ShareStaging.stageAll(targets, writer: writer,
                                                      destinationTitle: destinationID == nil ? title : nil,
                                                      destinationDocumentId: destinationID)
            self?.finish(outcome, writer: writer)
        }
    }

    @objc private func cancel() {
        if let sendTask {
            // 写している途中なら、今の1つが終わるのを待ってから、写した分を消して閉じる（finish）。
            isCancelling = true
            sendTask.cancel()
            barItem.leftBarButtonItem?.isEnabled = false
            return
        }
        cancelRequest()
    }

    private func finish(_ outcome: ShareStaging.Outcome, writer: SharedInboxWriter) {
        sendTask = nil
        if isCancelling {
            writer.discard(outcome.items)
            cancelRequest()
            return
        }
        if outcome.items.isEmpty {
            setBusy(false)
            showAlert(title: "送れませんでした", message: outcome.firstError ?? "共有されたものを読み込めませんでした。")
            return
        }
        if outcome.failures > 0 {
            var message = "\(outcome.items.count)件は送れます。\(outcome.failures)件は送れませんでした。"
            if let reason = outcome.firstError, !reason.isEmpty { message += "\n\n\(reason)" }
            let alert = UIAlertController(title: "一部を送れませんでした", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "やめる", style: .cancel) { [weak self] _ in
                writer.discard(outcome.items)
                self?.cancelRequest()
            })
            let sendAction = UIAlertAction(title: "送れた分を送る", style: .default) { [weak self] _ in
                self?.commit(outcome.items, writer: writer)
            }
            alert.addAction(sendAction)
            alert.preferredAction = sendAction
            present(alert, animated: true)
            return
        }
        commit(outcome.items, writer: writer)
    }

    /// manifest を書いてアプリに渡し、シートを閉じる。
    private func commit(_ items: [SharedInboxItem], writer: SharedInboxWriter) {
        do {
            try writer.commit(items)
            extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        } catch {
            writer.discard(items)
            setBusy(false)
            showAlert(title: "送れませんでした", message: error.localizedDescription)
        }
    }

    private func cancelRequest() {
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }
}
