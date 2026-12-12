import UIKit

/// 一覧・編集画面からロックを使う所。
@MainActor
enum NoteLockFlow {
    /// ロックされていれば先に Face ID などで解除してから `open` する。解除が要らなければすぐ `open`。
    /// キャンセルなら何もしない。だめだった時は知らせる。
    static func openIfAllowed(
        noteID: String,
        presenter: UIViewController,
        lock: NoteLock = .shared,
        open: @escaping @MainActor @Sendable () -> Void
    ) {
        guard lock.needsUnlock(noteID) else {
            open()
            return
        }
        lock.unlock(noteID) { [weak presenter] result in
            switch result {
            case .success:
                open()
            case .cancelled:
                break
            case .unavailable(let message), .failed(let message):
                guard let presenter else { return }
                showMessage(title: "ノートを開けませんでした", message: message, on: presenter)
            }
        }
    }

    /// 「…」メニューの「ロックを追加」/「ロックを解除」。
    static func menuAction(
        noteID: String,
        presenter: UIViewController,
        lock: NoteLock = .shared,
        onChange: (@MainActor @Sendable () -> Void)? = nil
    ) -> UIAction {
        let locked = lock.isLocked(noteID)
        return UIAction(
            title: locked ? "ロックを解除" : "ロックを追加",
            image: UIImage(systemName: locked ? "lock.open" : "lock")
        ) { [weak presenter] _ in
            guard let presenter else { return }
            toggleLock(noteID: noteID, presenter: presenter, lock: lock, onChange: onChange)
        }
    }

    /// ロックをかける（Face ID などで確かめる）、またはロックを外す（確かめてから）。
    static func toggleLock(
        noteID: String,
        presenter: UIViewController,
        lock: NoteLock = .shared,
        onChange: (@MainActor @Sendable () -> Void)? = nil
    ) {
        if lock.isLocked(noteID) {
            let alert = UIAlertController(title: "ロックを解除", message: "このノートのロックを外しますか？", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
            alert.addAction(UIAlertAction(title: "解除", style: .default) { [weak presenter] _ in
                lock.removeLock(noteID) { [weak presenter] result in
                    switch result {
                    case .success:
                        onChange?()
                    case .cancelled:
                        break
                    case .unavailable(let message), .failed(let message):
                        guard let presenter else { return }
                        showMessage(title: "ロックを外せませんでした", message: message, on: presenter)
                    }
                }
            })
            presenter.present(alert, animated: true)
            return
        }

        let biometry: NoteLockBiometry
        switch lock.availability() {
        case .unavailable(let message):
            showMessage(title: "ロックを使えません", message: message, on: presenter)
            return
        case .available(let kind):
            biometry = kind
        }
        let method = biometry == .passcode ? "端末のパスコード" : "\(biometry.title)（または端末のパスコード）"
        let alert = UIAlertController(
            title: "ロックを追加",
            message: "ノートを開くときに\(method)を求めます。この端末だけの設定です。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "ロック", style: .default) { [weak presenter] _ in
            lock.lock(noteID) { [weak presenter] result in
                guard let presenter else { return }
                switch result {
                case .success:
                    onChange?()
                    showMessage(title: "ロックしました", message: "次に開くときから\(method)が必要です。", on: presenter)
                case .cancelled:
                    break
                case .unavailable(let message), .failed(let message):
                    showMessage(title: "ロックできませんでした", message: message, on: presenter)
                }
            }
        })
        presenter.present(alert, animated: true)
    }

    static func showMessage(title: String, message: String, on presenter: UIViewController) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        (presenter.presentedViewController ?? presenter).present(alert, animated: true)
    }
}

/// ロックされたノートの代わりに出す画面（鍵の記号・題名・「ロックを解除」）。出た時に一度だけ自動で認証を求める。
/// 一覧から開く時は `NoteLockFlow.openIfAllowed` で足りる。開いたまま再ロックした時などに、編集画面の上に重ねて使う。
@MainActor
final class NoteLockViewController: UIViewController {
    private let noteID: String
    private let noteTitle: String
    private let lock: NoteLock
    private let onUnlock: @MainActor () -> Void
    private var didPrompt = false
    private var message: String?

    init(noteID: String, title: String, lock: NoteLock = .shared, onUnlock: @escaping @MainActor () -> Void) {
        self.noteID = noteID
        self.noteTitle = title
        self.lock = lock
        self.onUnlock = onUnlock
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        view.accessibilityIdentifier = "note-lock-screen"
        setNeedsUpdateContentUnavailableConfiguration()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didPrompt else { return }
        didPrompt = true
        tryUnlock()
    }

    override func updateContentUnavailableConfiguration(using state: UIContentUnavailableConfigurationState) {
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: "lock.fill")
        config.text = noteTitle.isEmpty ? "ロックされたノート" : noteTitle
        config.secondaryText = message ?? "このノートはロックされています"
        var button = UIButton.Configuration.borderedProminent()
        let biometry: NoteLockBiometry? = {
            if case .available(let kind) = lock.availability() { return kind }
            return nil
        }()
        button.title = "ロックを解除"
        if let biometry {
            button.image = UIImage(systemName: biometry.symbolName)
            button.imagePadding = 8
        }
        config.button = button
        config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.tryUnlock() }
        contentUnavailableConfiguration = config
    }

    private func tryUnlock() {
        lock.unlock(noteID) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.message = nil
                self.onUnlock()
            case .cancelled:
                break
            case .unavailable(let text), .failed(let text):
                self.message = text
                self.setNeedsUpdateContentUnavailableConfiguration()
            }
        }
    }
}
