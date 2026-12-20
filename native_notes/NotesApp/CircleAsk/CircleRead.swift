import UIKit
import Vision

// 「囲んで文字を読む」: 囲んだ所の文字（印刷の文字も手書きも）を読み取り、コピー・このノートで探す・全部のノートで探す。
// 囲む面は「囲んで質問」と同じ（CircleAskOverlayView）。読むのはこの端末の中（Vision）で、サーバーには送らない。

@MainActor
enum CircleRead {
    static let title = "囲んで文字を読む"
    static var menuImage: UIImage? {
        UIImage(systemName: "text.viewfinder") ?? UIImage(systemName: "doc.text.viewfinder")
    }

    /// 囲む面を出す。読めたら結果の画面を出す。
    static func begin(in containerView: UIView, host: CircleAskHost, onSearchNote: @escaping @MainActor (String) -> Void,
                      onSearchAll: @escaping @MainActor (String) -> Void) {
        for old in containerView.subviews.compactMap({ $0 as? CircleAskOverlayView }) {
            old.dismiss(animated: false)
        }
        let overlay = CircleAskOverlayView(frame: containerView.bounds)
        overlay.hint = "読み取りたい文字を囲んでください"
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        containerView.addSubview(overlay)
        overlay.onCancel = { [weak overlay] in overlay?.dismiss(animated: true) }
        overlay.onLoop = { [weak overlay, weak host] points in
            guard let overlay, let host else { return }
            let hits = points.compactMap { host.circleAskLocate($0, in: overlay) }
            guard let region = CircleAskGeometry.region(from: hits) else {
                overlay.reject(message: "ページの上を囲んでください")
                return
            }
            overlay.lock()
            let sourceRect = overlay.loopBounds
            Task { @MainActor in
                let typed = host.circleAskTextInRect(pageID: region.pageID, rect: region.rect)
                let box = await host.circleAskPageImage(pageID: region.pageID, rect: region.rect, maxPixel: 2400)
                let read: String? = await Task.detached(priority: .userInitiated) {
                    box.flatMap { CircleRead.recognize($0.image) }
                }.value
                let text = [read, typed].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty } ?? ""
                let result = CircleReadViewController(text: text, onSearchNote: onSearchNote, onSearchAll: onSearchAll)
                result.onFinish = { [weak overlay] in overlay?.dismiss(animated: true) }
                let navigation = UINavigationController(rootViewController: result)
                navigation.modalPresentationStyle = .popover
                if let popover = navigation.popoverPresentationController {
                    popover.sourceView = overlay
                    popover.sourceRect = sourceRect
                    popover.permittedArrowDirections = [.left, .right, .up, .down]
                    popover.delegate = result
                    let sheet = popover.adaptiveSheetPresentationController
                    sheet.detents = [.medium(), .large()]
                    sheet.prefersGrabberVisible = true
                }
                var top = host.circleAskPresenter
                while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
                top.present(navigation, animated: true)
            }
        }
        overlay.present()
    }

    /// 読み終えた文字を、指した所の吹き出しで出す（長押しで文字を選んだ時）。
    static func presentResult(text: String, selecting: NSRange?, from presenter: UIViewController,
                              sourceView: UIView, sourceRect: CGRect,
                              onSearchNote: @escaping @MainActor (String) -> Void,
                              onSearchAll: @escaping @MainActor (String) -> Void,
                              onFinish: (@MainActor () -> Void)? = nil) {
        let result = CircleReadViewController(text: text, selecting: selecting, onSearchNote: onSearchNote, onSearchAll: onSearchAll)
        result.onFinish = onFinish
        let navigation = UINavigationController(rootViewController: result)
        navigation.modalPresentationStyle = .popover
        if let popover = navigation.popoverPresentationController {
            popover.sourceView = sourceView
            popover.sourceRect = sourceRect
            popover.permittedArrowDirections = [.up, .down, .left, .right]
            popover.delegate = result
            let sheet = popover.adaptiveSheetPresentationController
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        var top = presenter
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(navigation, animated: true)
    }

    /// 文字の並びの中で、index を含む語の範囲（英数字の続き、または日本語の文字の続き）。
    nonisolated static func wordRange(in text: String, at index: Int) -> NSRange? {
        let ns = text as NSString
        guard index >= 0, index < ns.length else { return nil }
        func kind(_ i: Int) -> Int {
            guard let scalar = UnicodeScalar(ns.character(at: i)) else { return 0 }
            if CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII { return 1 }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.punctuationCharacters.contains(scalar) { return 0 }
            return 2
        }
        let k = kind(index)
        guard k != 0 else { return nil }
        var start = index, end = index
        while start > 0, kind(start - 1) == k { start -= 1 }
        while end + 1 < ns.length, kind(end + 1) == k { end += 1 }
        return NSRange(location: start, length: end - start + 1)
    }

    /// 絵の文字を読む（日本語・英語。手書きも読む）。行ごとに改行。
    nonisolated static func recognize(_ image: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = HandwritingRecognizer.languages(for: request)
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return nil
        }
        let lines = (request.results ?? [])
            .sorted { lhs, rhs in
                // 上の行から、同じ高さなら左から。
                let dy = lhs.boundingBox.midY - rhs.boundingBox.midY
                return abs(dy) > 0.01 ? dy > 0 : lhs.boundingBox.minX < rhs.boundingBox.minX
            }
            .compactMap { $0.topCandidates(1).first?.string }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// 読み取った文字。直してからコピー・検索できる。
@MainActor
final class CircleReadViewController: UIViewController, UIPopoverPresentationControllerDelegate {
    var onFinish: (@MainActor () -> Void)?
    private let textView = UITextView()
    private let onSearchNote: @MainActor (String) -> Void
    private let onSearchAll: @MainActor (String) -> Void

    /// 開いた時に選んでおく所（長押しした語）。
    private let initialSelection: NSRange?

    init(text: String, selecting initialSelection: NSRange? = nil,
         onSearchNote: @escaping @MainActor (String) -> Void, onSearchAll: @escaping @MainActor (String) -> Void) {
        self.onSearchNote = onSearchNote
        self.onSearchAll = onSearchAll
        self.initialSelection = initialSelection
        super.init(nibName: nil, bundle: nil)
        textView.text = text
        preferredContentSize = CGSize(width: 380, height: 360)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "読み取った文字"
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.close()
        })
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = .secondarySystemBackground
        textView.layer.cornerRadius = 10
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        textView.translatesAutoresizingMaskIntoConstraints = false
        let empty = textView.text.isEmpty
        if empty { textView.text = "" }

        let note = UILabel()
        note.text = empty ? "文字を読み取れませんでした。もう少し大きく囲むと読めることがあります。"
            : "間違っている所は、ここで直してから使えます。調べたい語だけを選んで「調べる」もできます。"
        note.font = .preferredFont(forTextStyle: .footnote)
        note.textColor = .secondaryLabel
        note.numberOfLines = 0

        func button(_ title: String, _ symbol: String, _ action: @escaping @MainActor (String) -> Void) -> UIButton {
            var config = UIButton.Configuration.tinted()
            config.title = title
            config.image = UIImage(systemName: symbol)
            config.imagePadding = 6
            config.cornerStyle = .capsule
            return UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                action(self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines))
            })
        }
        let copy = button("コピー", "doc.on.doc") { [weak self] text in
            UIPasteboard.general.string = text
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            self?.close()
        }
        let searchNote = button("このノートで探す", "magnifyingglass") { [weak self] text in
            guard let self else { return }
            let words = self.selectedOr(text)
            self.close { self.onSearchNote(words) }
        }
        let searchAll = button("全部のノートで探す", "doc.text.magnifyingglass") { [weak self] text in
            guard let self else { return }
            let words = self.selectedOr(text)
            self.close { self.onSearchAll(words) }
        }
        // 調べる（辞書）: 選んだ所（選んでいなければ全部）を辞書で引き、英単語なら「調べた英単語のカード」にその場で足す
        // （前のアプリのページの文字を選んで「調べる」と同じ）。
        let lookUp = button("調べる", "character.book.closed") { [weak self] text in
            guard let self else { return }
            let selected = (self.textView.text as NSString).substring(with: self.textView.selectedRange)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let term = selected.isEmpty ? Self.searchWords(text) : String(selected.prefix(80))
            guard !term.isEmpty else { return }
            // 英単語なら、単語帳の「調べた英単語のカード」にも足す（意味は AI に聞く）。
            LookupWordCards.add(term, context: text)
            let dictionary = UIReferenceLibraryViewController(term: term)
            self.present(dictionary, animated: true)
        }
        for b in [copy, searchNote, searchAll, lookUp] { b.isEnabled = !empty }
        let row = UIStackView(arrangedSubviews: [copy, lookUp])
        row.axis = .horizontal
        row.spacing = 8
        row.distribution = .fillEqually
        let row2 = UIStackView(arrangedSubviews: [searchNote, searchAll])
        row2.axis = .horizontal
        row2.spacing = 8
        row2.distribution = .fillEqually
        let stack = UIStackView(arrangedSubviews: [textView, note, row, row2])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 長押しした語を選んだ形で出す（前のアプリの、長押しで文字を選ぶのと同じ）。
        if let initialSelection, NSMaxRange(initialSelection) <= (textView.text as NSString).length {
            textView.becomeFirstResponder()
            textView.selectedRange = initialSelection
        }
    }

    /// 選んでいる所（無ければ全体の頭）を、検索に使う形で。
    private func selectedOr(_ text: String) -> String {
        let selected = (textView.text as NSString).substring(with: textView.selectedRange)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return selected.isEmpty ? Self.searchWords(text) : String(selected.prefix(40))
    }

    /// 検索に使う文字（長い時は最初の1行・40文字まで。改行は空白に）。
    nonisolated static func searchWords(_ text: String) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return String(firstLine.trimmingCharacters(in: .whitespaces).prefix(40))
    }

    private func close(then: (@MainActor () -> Void)? = nil) {
        let finish = onFinish
        onFinish = nil
        dismiss(animated: true) {
            finish?()
            then?()
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        onFinish?()
        onFinish = nil
    }
}
