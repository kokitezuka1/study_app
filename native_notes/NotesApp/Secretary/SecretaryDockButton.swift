import UIKit

/// 画面の右下に浮かぶ秘書ボタン（今のアプリの SecretaryFlightButton）。
/// 見ていない声かけ・承認待ち・確認待ちの命令の数の印、返事を待っている間の小さな動き、
/// 新しい声かけの1行（6秒）、ログインの承認待ちの知らせ。ペンシルのタッチでは開かない（手のひらの誤タップ対策）。
@MainActor
final class SecretaryDockButton: UIControl {
    /// アプリ全体の「秘書を表示」（既定は表示）。
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "secretary_dock_visible") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "secretary_dock_visible")
            NotificationCenter.default.post(name: enabledDidChange, object: nil)
        }
    }
    static let enabledDidChange = Notification.Name("SecretaryDockEnabledDidChange")
    static let bannerDuration: TimeInterval = 6
    static let diameter: CGFloat = 52

    var onOpen: (() -> Void)?

    /// 下の操作バーの分だけ上へ逃げる高さ。
    var lift: CGFloat = 0 {
        didSet { bottomConstraint?.constant = -(16 + lift) }
    }

    private let environment: SecretaryEnvironment
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    private let icon = UIImageView()
    private let badge = UILabel()
    private let banner = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    private let bannerLabel = UILabel()
    private var bottomConstraint: NSLayoutConstraint?
    private var knownNotes: Set<String> = []
    private var bannerText: String?
    private var bannerTask: Task<Void, Never>?
    private var pulsing = false

    init(environment: SecretaryEnvironment) {
        self.environment = environment
        super.init(frame: .zero)
        knownNotes = Set(environment.service.notesToday().map(\.id))
        build()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refresh), name: SecretaryService.didChange, object: nil)
        center.addObserver(self, selector: #selector(refresh), name: SecretaryActionCenter.didChange, object: nil)
        center.addObserver(self, selector: #selector(refresh), name: Self.enabledDidChange, object: nil)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private func build() {
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityLabel = "秘書"
        accessibilityTraits = .button
        isAccessibilityElement = true
        showsLargeContentViewer = true
        largeContentTitle = "秘書"
        addInteraction(UILargeContentViewerInteraction())

        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.isUserInteractionEnabled = false
        blur.layer.cornerRadius = Self.diameter / 2
        blur.layer.cornerCurve = .continuous
        blur.clipsToBounds = true
        addSubview(blur)

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)

        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.image = UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold))
        icon.tintColor = .tintColor
        icon.contentMode = .center
        blur.contentView.addSubview(icon)

        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.font = .systemFont(ofSize: 12, weight: .bold)
        badge.textColor = .white
        badge.backgroundColor = .systemRed
        badge.textAlignment = .center
        badge.layer.cornerRadius = 9
        badge.clipsToBounds = true
        badge.isUserInteractionEnabled = false
        addSubview(badge)

        banner.translatesAutoresizingMaskIntoConstraints = false
        banner.isUserInteractionEnabled = false
        banner.layer.cornerRadius = 17
        banner.layer.cornerCurve = .continuous
        banner.clipsToBounds = true
        banner.alpha = 0
        addSubview(banner)
        bannerLabel.translatesAutoresizingMaskIntoConstraints = false
        bannerLabel.font = .preferredFont(forTextStyle: .footnote)
        bannerLabel.adjustsFontForContentSizeCategory = true
        bannerLabel.textColor = .label
        bannerLabel.lineBreakMode = .byTruncatingTail
        banner.contentView.addSubview(bannerLabel)

        NSLayoutConstraint.activate([
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.widthAnchor.constraint(equalToConstant: Self.diameter),
            blur.heightAnchor.constraint(equalToConstant: Self.diameter),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            icon.centerXAnchor.constraint(equalTo: blur.contentView.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: blur.contentView.centerYAnchor),
            badge.topAnchor.constraint(equalTo: blur.topAnchor, constant: -4),
            badge.trailingAnchor.constraint(equalTo: blur.trailingAnchor, constant: 4),
            badge.heightAnchor.constraint(equalToConstant: 18),
            badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 18),
            banner.trailingAnchor.constraint(equalTo: blur.leadingAnchor, constant: -10),
            banner.centerYAnchor.constraint(equalTo: blur.centerYAnchor),
            banner.widthAnchor.constraint(lessThanOrEqualToConstant: 260),
            bannerLabel.leadingAnchor.constraint(equalTo: banner.contentView.leadingAnchor, constant: 14),
            bannerLabel.trailingAnchor.constraint(equalTo: banner.contentView.trailingAnchor, constant: -14),
            bannerLabel.topAnchor.constraint(equalTo: banner.contentView.topAnchor, constant: 8),
            bannerLabel.bottomAnchor.constraint(equalTo: banner.contentView.bottomAnchor, constant: -8),
        ])
        // UIControl を直接継いだボタンは、指を離しても .primaryActionTriggered を自分では送らない
        // （送るのは UIButton など）。そのため押しても何も起きなかった。指を離した時で開く。
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    /// `view` の右下（安全な範囲の内側）に置く。
    func install(in view: UIView) {
        view.addSubview(self)
        let bottom = bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -(16 + lift))
        bottomConstraint = bottom
        NSLayoutConstraint.activate([
            trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            bottom,
        ])
    }

    // バナーはボタンの外に出ているが、押せるのはボタンだけ。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        blur.frame.insetBy(dx: -6, dy: -6).contains(point)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        // （ボタンの上で始めた時だけ来るので、ペンシルで押しても開く。誤って触れた時は、離す前に外へずらせば開かない。）
        UIView.animate(withDuration: 0.12) { self.blur.transform = CGAffineTransform(scaleX: 0.94, y: 0.94) }
        return super.beginTracking(touch, with: event)
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        super.endTracking(touch, with: event)
        UIView.animate(withDuration: 0.18) { self.blur.transform = .identity }
    }

    override func cancelTracking(with event: UIEvent?) {
        super.cancelTracking(with: event)
        UIView.animate(withDuration: 0.18) { self.blur.transform = .identity }
    }

    /// いま前に出ているのがノートの編集画面か（分からなければ true にして、今までどおり開かない）。
    private var isOverWritingScreen: Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let split = current as? LibrarySplitViewController {
                return split.currentNavigation.topViewController is NoteEditorViewController
            }
            responder = current.next
        }
        return true
    }

    override func accessibilityActivate() -> Bool {
        tapped()
        return true
    }

    @objc private func tapped() {
        hideBanner()
        onOpen?()
    }

    @objc private func refresh() {
        isHidden = !Self.enabled
        let service = environment.service
        let count = environment.badgeCount
        badge.isHidden = count == 0
        badge.text = count > 99 ? "99+" : " \(count) "
        accessibilityValue = count > 0 ? "\(count)件" : nil

        // 新しい声かけの1行。
        let fresh = service.notesToday().filter { !knownNotes.contains($0.id) }
        if let first = fresh.first {
            knownNotes.formUnion(fresh.map(\.id))
            if presentedSecretary == nil { showBanner(first.headline) }
        }
        let login = !service.pendingLogins().isEmpty
        let pendingActions = environment.actions?.pending.count ?? 0
        let text = login ? "ログインの承認待ち" : (pendingActions > 0 && bannerText == nil ? "秘書の依頼 \(pendingActions)件（確認待ち）" : bannerText)
        setBanner(text)

        // 返事を待っている間の小さな動き。
        let thinking = service.thinking
        if thinking != pulsing {
            pulsing = thinking
            if thinking {
                UIView.animate(withDuration: 0.7, delay: 0, options: [.autoreverse, .repeat, .allowUserInteraction]) {
                    self.icon.alpha = 0.45
                }
            } else {
                icon.layer.removeAllAnimations()
                icon.alpha = 1
            }
        }
    }

    private var presentedSecretary: UIViewController? {
        window?.rootViewController?.presentedViewController
    }

    private func showBanner(_ text: String) {
        bannerText = text
        bannerTask?.cancel()
        bannerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(SecretaryDockButton.bannerDuration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.hideBanner()
        }
    }

    private func hideBanner() {
        bannerTask?.cancel()
        bannerText = nil
        refreshBannerOnly()
    }

    private func refreshBannerOnly() {
        let login = !environment.service.pendingLogins().isEmpty
        setBanner(login ? "ログインの承認待ち" : bannerText)
    }

    private func setBanner(_ text: String?) {
        if let text {
            bannerLabel.text = text
            UIView.animate(withDuration: 0.22) { self.banner.alpha = 1 }
        } else {
            UIView.animate(withDuration: 0.22) { self.banner.alpha = 0 }
        }
    }
}
