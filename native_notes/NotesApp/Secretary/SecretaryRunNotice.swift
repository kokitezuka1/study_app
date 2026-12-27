import UIKit

// 秘書（Duet）が確認なしでノートを変えた時の、小さな知らせ（「元に戻す」つき）。
// - 画面の上のほうに数秒だけ出す。押せるのはボタンだけで、ほかの所は下のノートに触れる（書くじゃまをしない）。
// - ボタンはペンシルでは押せない（書いている途中のペンで、知らないうちに戻さないため）。
// - 続けて動いた分は1つの知らせにまとめ、「元に戻す」1回で、新しいものから全部戻す。
// - 消えたあとは、秘書の画面の「秘書がやったこと」から戻せる。

/// 知らせの文（決まりだけ。テストで確かめる）。
enum SecretaryRunNoticeText {
    /// - records: まとめて出す記録（古い順）。
    static func message(_ records: [SecretaryActionRecord]) -> String {
        guard let last = records.last else { return "" }
        if records.count == 1, last.name == "restore_snapshot" { return "Duetが前の版に戻しました" }
        return records.count == 1 ? "Duet：\(last.summary)" : "Duetが\(records.count)か所変えました：\(last.summary)"
    }

    static func button(_ records: [SecretaryActionRecord]) -> String {
        records.count == 1 && records[0].name == "restore_snapshot" ? "やり直す" : "元に戻す"
    }
}

/// ボタンのほかは触れない（下のノートに通す）知らせの面。
final class SecretaryRunNoticeView: UIView {
    let label = UILabel()
    let button = SecretaryFingerButton(type: .system)
    private let blur = UIVisualEffectView(effect: LiquidGlass.effect())

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = "secretaryRunNotice"
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.clipsToBounds = true
        blur.layer.cornerRadius = 22
        blur.layer.cornerCurve = .continuous
        addSubview(blur)
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.titleLabel?.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        for v in [label, button] {
            v.translatesAutoresizingMaskIntoConstraints = false
            blur.contentView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor), blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor), blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 18),
            label.topAnchor.constraint(greaterThanOrEqualTo: blur.contentView.topAnchor, constant: 8),
            label.bottomAnchor.constraint(lessThanOrEqualTo: blur.contentView.bottomAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: blur.contentView.centerYAnchor),
            button.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
            button.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -8),
            button.topAnchor.constraint(equalTo: blur.contentView.topAnchor),
            button.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit?.isDescendant(of: button) == true ? hit : nil
    }
}

/// 指（とポインタ）だけで押せるボタン。
final class SecretaryFingerButton: UIButton {
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        touch.type == .pencil ? false : super.beginTracking(touch, with: event)
    }
}

/// 知らせを出す係（アプリに1つ）。
@MainActor
final class SecretaryRunNotice: NSObject {
    static let shared = SecretaryRunNotice()
    static let duration: TimeInterval = 8

    private weak var environment: SecretaryEnvironment?
    private let notice = SecretaryRunNoticeView()
    private var recordIDs: [String] = []
    private var hideTask: Task<Void, Never>?

    func start(environment: SecretaryEnvironment) {
        guard self.environment == nil else { return }
        self.environment = environment
        notice.alpha = 0
        notice.button.addAction(UIAction { [weak self] _ in self?.undoShown() }, for: .touchUpInside)
        NotificationCenter.default.addObserver(self, selector: #selector(didAutoRun(_:)),
                                               name: SecretaryActionCenter.didAutoRun, object: nil)
    }

    private var records: [SecretaryActionRecord] {
        let history = environment?.actions?.history ?? []
        return recordIDs.compactMap { id in history.first { $0.id == id } }.filter { !$0.undone }
    }

    @objc private func didAutoRun(_ notification: Notification) {
        guard let id = notification.userInfo?["record"] as? String,
              let record = environment?.actions?.history.first(where: { $0.id == id }) else { return }
        // 「戻す」は、前のまとまりに入れない（1回で「やり直す」だけにする）。
        if record.name == "restore_snapshot" || records.contains(where: { $0.name == "restore_snapshot" }) { recordIDs = [] }
        recordIDs.append(id)
        let shown = records
        show(SecretaryRunNoticeText.message(shown), button: shown.contains { $0.inverseToken != nil } ? SecretaryRunNoticeText.button(shown) : nil,
             seconds: Self.duration)
    }

    private func undoShown() {
        guard let actions = environment?.actions else { return }
        let ids = records.filter { $0.inverseToken != nil }.reversed().map(\.id)
        let redo = records.count == 1 && records[0].name == "restore_snapshot"
        recordIDs = []
        hideTask?.cancel()
        notice.button.isEnabled = false
        Task { @MainActor in
            var failed: String?
            for id in ids where failed == nil {
                if await actions.undo(id) == nil { failed = actions.undoFailure ?? "控えが読めませんでした。" }
            }
            show(failed.map { "戻せませんでした。\($0)" } ?? (redo ? "やり直しました" : "元に戻しました"), button: nil,
                 seconds: failed == nil ? 2 : Self.duration)
        }
    }

    private func show(_ text: String, button title: String?, seconds: TimeInterval) {
        guard let window = ExternalConfirmationPresenter.topViewController()?.view.window else { return }
        if notice.superview !== window {
            notice.removeFromSuperview()
            window.addSubview(notice)
            let wide = notice.widthAnchor.constraint(lessThanOrEqualToConstant: 520)
            NSLayoutConstraint.activate([
                notice.centerXAnchor.constraint(equalTo: window.safeAreaLayoutGuide.centerXAnchor),
                // 上のバーと、「元に戻しました」の知らせ（EditorToastPresenter）の下。
                notice.topAnchor.constraint(equalTo: window.safeAreaLayoutGuide.topAnchor, constant: 108),
                notice.widthAnchor.constraint(lessThanOrEqualTo: window.safeAreaLayoutGuide.widthAnchor, constant: -32),
                wide,
            ])
        }
        window.bringSubviewToFront(notice)
        notice.label.text = text
        notice.button.isHidden = title == nil
        notice.button.isEnabled = title != nil
        notice.button.setTitle(title ?? "", for: .normal)
        UIAccessibility.post(notification: .announcement, argument: title.map { "\(text)。\($0)のボタンがあります" } ?? text)
        if notice.alpha < 1 { UIView.animate(withDuration: 0.2) { self.notice.alpha = 1 } }
        hideTask?.cancel()
        // 読み上げを使っている時は、押す所まで動く時間を長く取る。
        let wait = title != nil && UIAccessibility.isVoiceOverRunning ? max(seconds, 25) : seconds
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.recordIDs = []
            UIView.animate(withDuration: 0.3) { self.notice.alpha = 0 }
        }
    }
}
