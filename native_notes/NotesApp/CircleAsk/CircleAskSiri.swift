import AppIntents
import CoreTransferable
import UIKit
import UniformTypeIdentifiers

// 「囲んで質問」を Siri（Apple Intelligence）に回すとき（設定「AI」→「囲んで質問の送り先」）。
//
// アプリから Siri に質問や絵を送る公開の口は無い。そこで、できるところまでする:
// 1. 囲んだところ（絵と読み取った文字）をクリップボードにコピーする（Siri の入力欄に貼れる）。
// 2. iOS 18.2 から、囲んだところを「画面の内容」として Siri・Apple Intelligence に見せる
//    （NSUserActivity.appEntityIdentifier と、絵を渡せる AppEntity）。Siri に「これを説明して」と聞ける。
// 3. 聞き方を短く出し、「ノートのAIで聞く」にすぐ切り替えられるようにする。

// MARK: - 画面の内容として見せる「囲んだところ」

/// 囲んだところ（絵と文字）。Siri・Apple Intelligence が画面の内容として受け取る。
struct CircledAreaEntity: AppEntity, Transferable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { TypeDisplayRepresentation(name: "囲んだところ") }
    static var defaultQuery: CircledAreaQuery { CircledAreaQuery() }

    var id: String
    var title: String
    var text: String
    var jpeg: Data

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .jpeg) { entity in entity.jpeg }
        DataRepresentation(exportedContentType: .utf8PlainText) { entity in Data(entity.text.utf8) }
    }
}

/// 最近囲んだところ（アプリが動いている間だけ。5件まで）。
final class CircledAreaStore: @unchecked Sendable {
    static let shared = CircledAreaStore()
    private let lock = NSLock()
    private var items: [CircledAreaEntity] = []

    func add(_ entity: CircledAreaEntity) {
        lock.withLock {
            items.removeAll { $0.id == entity.id }
            items.append(entity)
            if items.count > 5 { items.removeFirst(items.count - 5) }
        }
    }

    func entities(_ ids: [String]) -> [CircledAreaEntity] {
        lock.withLock { items.filter { ids.contains($0.id) } }
    }

    func latest() -> [CircledAreaEntity] {
        lock.withLock { Array(items.reversed()) }
    }
}

struct CircledAreaQuery: EntityQuery {
    init() {}

    func entities(for identifiers: [String]) async throws -> [CircledAreaEntity] {
        CircledAreaStore.shared.entities(identifiers)
    }

    func suggestedEntities() async throws -> [CircledAreaEntity] {
        CircledAreaStore.shared.latest()
    }
}

// MARK: - Siri に聞く画面

@MainActor
final class CircleAskSiriViewController: UIViewController {
    /// 閉じた時（「ノートのAIで聞く」に切り替えた時は呼ばない）。囲みの面を外すのに使う。
    var onFinish: (() -> Void)?
    /// 「ノートのAIで聞く」を押した時。
    var onUseNoteAI: (() -> Void)?

    private weak var host: CircleAskHost?
    private let region: CircleAskRegion
    private var preparation: Task<Void, Never>?
    private var jpeg: Data?
    private var text = ""
    private var finished = false
    private var switching = false

    private let thumbnailView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusLabel = UILabel()
    private let stepsLabel = UILabel()
    private let copyButton = UIButton(configuration: .gray())
    private let noteAIButton = UIButton(configuration: .borderedProminent())

    init(host: CircleAskHost, region: CircleAskRegion) {
        self.host = host
        self.region = region
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 400, height: 520)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 聞き方（画面に出す文）。
    nonisolated static let steps = [
        "1. Siri を呼びます（サイドボタンを長押し、または「Siri」と話しかける。画面の下の端をダブルタップすると文字で聞けます）。",
        "2. 「画面のこれを説明して」「この問題の解き方は？」のように聞きます。",
        "3. Siri が画面を読めないときは、コピーした囲んだところを Siri の入力欄に貼り付けてください。",
    ].joined(separator: "\n")

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = "Siri に聞く"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })

        thumbnailView.contentMode = .scaleAspectFit
        thumbnailView.backgroundColor = .secondarySystemBackground
        thumbnailView.layer.cornerRadius = 12
        thumbnailView.layer.cornerCurve = .continuous
        thumbnailView.clipsToBounds = true
        thumbnailView.isAccessibilityElement = true
        thumbnailView.accessibilityLabel = "囲んだところ"
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        spinner.startAnimating()
        thumbnailView.addSubview(spinner)

        statusLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.numberOfLines = 0
        statusLabel.text = "囲んだところを読み取っています…"

        stepsLabel.font = .preferredFont(forTextStyle: .subheadline)
        stepsLabel.adjustsFontForContentSizeCategory = true
        stepsLabel.textColor = .secondaryLabel
        stepsLabel.numberOfLines = 0
        stepsLabel.text = Self.steps

        var copyConfig = UIButton.Configuration.gray()
        copyConfig.title = "もう一度コピー"
        copyConfig.image = UIImage(systemName: "doc.on.doc")
        copyConfig.imagePadding = 6
        copyConfig.cornerStyle = .large
        copyButton.configuration = copyConfig
        copyButton.isEnabled = false
        copyButton.addAction(UIAction { [weak self] _ in self?.copyToPasteboard(announce: true) }, for: .primaryActionTriggered)

        var aiConfig = UIButton.Configuration.borderedProminent()
        aiConfig.title = "ノートのAIで聞く"
        aiConfig.image = UIImage(systemName: "sparkles")
        aiConfig.imagePadding = 6
        aiConfig.cornerStyle = .large
        noteAIButton.configuration = aiConfig
        noteAIButton.addAction(UIAction { [weak self] _ in self?.switchToNoteAI() }, for: .primaryActionTriggered)

        let buttons = UIStackView(arrangedSubviews: [copyButton, noteAIButton])
        buttons.axis = .vertical
        buttons.spacing = 10

        let stack = UIStackView(arrangedSubviews: [thumbnailView, statusLabel, stepsLabel, buttons])
        stack.axis = .vertical
        stack.spacing = 14
        stack.setCustomSpacing(20, after: stepsLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = true
        scroll.addSubview(stack)
        view.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
            thumbnailView.heightAnchor.constraint(equalToConstant: 180),
            spinner.centerXAnchor.constraint(equalTo: thumbnailView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: thumbnailView.centerYAnchor),
        ])
        prepare()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            finish()
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        preparation?.cancel()
        userActivity?.invalidate()
        if !switching { onFinish?() }
    }

    private func switchToNoteAI() {
        switching = true
        let next = onUseNoteAI
        dismiss(animated: true) {
            next?()
        }
    }

    // MARK: 用意（絵・文字）してコピーする

    private func prepare() {
        guard let host else { return }
        let region = self.region
        let itemsText = host.circleAskTextInRect(pageID: region.pageID, rect: region.rect)
        let context = host.circleAskPageContext(pageID: region.pageID)
        preparation = Task { [weak self] in
            guard let host = self?.host else { return }
            let box = await host.circleAskPageImage(pageID: region.pageID, rect: region.rect,
                                                   maxPixel: CircleAskImageProcessing.renderPixels)
            var prepared: CircleAskPreparedImage?
            var ocr = ""
            if let box {
                async let image = CircleAskImageProcessing.prepare(box, region: region)
                async let read = CircleAskTextReader.shared.recognize(box)
                prepared = await image
                ocr = await read
            }
            guard let self, !Task.isCancelled else { return }
            self.spinner.stopAnimating()
            self.thumbnailView.image = prepared.map { UIImage(cgImage: $0.image) }
            self.jpeg = prepared?.jpeg
            self.text = Self.combinedText(ocr: ocr, items: itemsText)
            self.copyToPasteboard(announce: false)
            self.showOnScreen(title: context.noteTitle.isEmpty ? "囲んだところ" : "「\(context.noteTitle)」の囲んだところ")
        }
    }

    /// 読み取った文字とテキストボックスの文字（同じ行は1回だけ）。
    nonisolated static func combinedText(ocr: String, items: String) -> String {
        var lines: [String] = []
        for line in (items + "\n" + ocr).components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, !lines.contains(t) { lines.append(t) }
        }
        return lines.joined(separator: "\n")
    }

    private func copyToPasteboard(announce: Bool) {
        var item: [String: Any] = [:]
        if let jpeg { item[UTType.jpeg.identifier] = jpeg }
        if !text.isEmpty { item[UTType.utf8PlainText.identifier] = text }
        guard !item.isEmpty else {
            statusLabel.text = "囲んだところを読み取れませんでした。ノートのAIで聞いてください"
            return
        }
        UIPasteboard.general.setItems([item])
        copyButton.isEnabled = true
        statusLabel.text = announce
            ? "もう一度コピーしました。Siri を呼んで聞いてください"
            : "囲んだところをコピーしました。Siri を呼んで聞いてください"
        UIAccessibility.post(notification: .announcement, argument: statusLabel.text)
    }

    /// iOS 18.2 から、囲んだところを画面の内容として Siri・Apple Intelligence に見せる。
    private func showOnScreen(title: String) {
        guard let jpeg else { return }
        let entity = CircledAreaEntity(id: UUID().uuidString, title: title, text: text, jpeg: jpeg)
        CircledAreaStore.shared.add(entity)
        guard #available(iOS 18.2, *) else { return }
        let activity = NSUserActivity(activityType: "com.kokitezuka.printnote.notes.circle-ask")
        activity.title = title
        activity.appEntityIdentifier = EntityIdentifier(for: CircledAreaEntity.self, identifier: entity.id)
        userActivity = activity
        activity.becomeCurrent()
    }
}
