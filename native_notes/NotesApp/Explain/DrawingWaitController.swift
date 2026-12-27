import UIKit

/// 「画像生成中」（DrawingWait）を、開いている編集画面に出す。アプリに1つ。
/// 図を貼る場所が決まっていて見えていれば、ページのそこに枠を、そうでなければ画面の下に札を出す。
/// 編集画面の側は変えない（外から重ねるだけ）。ペン・指は枠を通り抜けて、下のページへ行く。
@MainActor
final class DrawingWaitController {
    static let shared = DrawingWaitController()

    let wait = DrawingWait()
    private weak var editor: NoteEditorViewController?
    private var pageView: DrawingWaitPageView?
    private var badge: DrawingWaitBadge?
    private var badgeBottom: NSLayoutConstraint?
    /// 時間切れ・ページの絵の作り直し・スクロールを見る、ゆっくりした見張り。
    private var watch: Timer?

    private init() {
        wait.onChange = { [weak self] in self?.changed() }
    }

    func stage(noteID: String) -> DrawingWait? {
        guard let found = ExplainController.visibleEditor(noteID: noteID) else { return nil }
        if found !== editor { removeViews(animated: false) }
        editor = found
        return wait
    }

    private func changed() {
        guard wait.notice != nil else {
            watch?.invalidate()
            watch = nil
            removeViews(animated: true)
            editor = nil
            return
        }
        if watch == nil {
            watch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.tick()
                }
            }
            UIAccessibility.post(notification: .announcement, argument: wait.notice?.label)
        }
        refresh()
    }

    private func tick() {
        let open = editor?.viewIfLoaded?.window == nil ? nil : editor
        wait.check(now: Date(), openNoteID: open?.document.id,
                   imageIDs: Set((open?.document.pages ?? []).flatMap { $0.imageNotes.map(\.id) }))
        refresh()
    }

    private func refresh() {
        guard let editor, let notice = wait.notice else { return }
        // ページの絵は作り直されることがあるので、いつも今の絵のいちばん上に置く。
        if let place = notice.place, let page = editor.pageViews.first(where: { $0.pageID == notice.pageID }) {
            let view = pageView ?? DrawingWaitPageView(label: notice.label)
            pageView = view
            if view.superview !== page {
                view.frame = page.bounds
                page.addSubview(view)
            } else if page.subviews.last !== view {
                page.bringSubviewToFront(view)
            }
            view.imageSize = page.imageSize
            view.place = place
            let rect = page.viewRect(for: place)
            if DrawingWaitPageView.fitsBadge(rect.size), isShown(page.convert(rect, to: editor.scrollView), in: editor.scrollView) {
                removeBadge(animated: true)
                return
            }
        } else {
            pageView?.removeFromSuperview()
            pageView = nil
        }
        showBadge(in: editor, label: notice.label)
    }

    /// 枠の札が読めるくらい見えているか。
    private func isShown(_ rect: CGRect, in scroll: UIScrollView) -> Bool {
        let seen = rect.intersection(scroll.bounds.inset(by: scroll.adjustedContentInset))
        return !seen.isNull && seen.width >= rect.width * 0.6 && seen.height >= rect.height * 0.6
    }

    private func showBadge(in editor: NoteEditorViewController, label: String) {
        guard let root = editor.view else { return }
        // 解説の帯が出ていれば、その上に置く。
        let panel = root.subviews.first { $0 is ExplainPanelView }
        let raised = panel.map { max(0, root.safeAreaLayoutGuide.layoutFrame.maxY - $0.frame.minY) } ?? 0
        let bottom = -(raised + 12)
        if let badge, badge.superview === root {
            if badgeBottom?.constant != bottom { badgeBottom?.constant = bottom }
            root.bringSubviewToFront(badge)
            return
        }
        badge?.removeFromSuperview()
        let badge = DrawingWaitBadge(label: label) { [weak self] in self?.wait.hide() }
        root.addSubview(badge)
        let constraint = badge.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.bottomAnchor, constant: bottom)
        NSLayoutConstraint.activate([
            badge.centerXAnchor.constraint(equalTo: root.safeAreaLayoutGuide.centerXAnchor),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: root.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            constraint,
        ])
        badgeBottom = constraint
        self.badge = badge
        badge.alpha = 0
        UIView.animate(withDuration: 0.25) { badge.alpha = 1 }
    }

    private func removeBadge(animated: Bool) {
        fadeOut(badge, animated: animated)
        badge = nil
        badgeBottom = nil
    }

    private func removeViews(animated: Bool) {
        removeBadge(animated: animated)
        fadeOut(pageView, animated: animated)
        pageView = nil
    }

    private func fadeOut(_ view: UIView?, animated: Bool) {
        guard let view else { return }
        guard animated else { return view.removeFromSuperview() }
        view.isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.3, animations: { view.alpha = 0 }, completion: { _ in view.removeFromSuperview() })
    }
}

/// ページの上の面。図を貼る場所に、光が流れる枠を出す（スクロール・拡大に付いて動く）。
@MainActor
private final class DrawingWaitPageView: UIView {
    var imageSize: CGSize = .zero { didSet { if imageSize != oldValue { setNeedsLayout() } } }
    var place: CGRect = .zero { didSet { if place != oldValue { setNeedsLayout() } } }

    private let card = UIView()
    private let border = CAShapeLayer()
    private let shine = CAGradientLayer()
    private let badge: DrawingWaitBadge
    private var shineWidth: CGFloat = 0

    /// 札が入る大きさか（小さい枠では、札は画面の下に出す）。
    static func fitsBadge(_ size: CGSize) -> Bool { size.width >= 190 && size.height >= 56 }

    init(label: String) {
        badge = DrawingWaitBadge(label: label, onClose: nil)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        accessibilityIdentifier = "drawingWaitCard"
        let color = DrawingWaitBadge.color
        card.backgroundColor = color.withAlphaComponent(0.10)
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        addSubview(card)
        shine.colors = [color.withAlphaComponent(0).cgColor, color.withAlphaComponent(0.28).cgColor, color.withAlphaComponent(0).cgColor]
        shine.startPoint = CGPoint(x: 0, y: 0.35)
        shine.endPoint = CGPoint(x: 1, y: 0.65)
        card.layer.addSublayer(shine)
        border.fillColor = nil
        border.strokeColor = color.cgColor
        border.lineWidth = 2
        border.lineDashPattern = [7, 5]
        card.layer.addSublayer(border)
        card.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            badge.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard imageSize.width > 0, bounds.width > 0 else { return }
        let k = bounds.width / imageSize.width
        card.frame = CGRect(x: place.minX * k, y: place.minY * k, width: place.width * k, height: place.height * k)
        badge.isHidden = !Self.fitsBadge(card.bounds.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = max(traitCollection.displayScale, 2)
        border.contentsScale = scale
        border.frame = card.bounds
        border.path = UIBezierPath(roundedRect: card.bounds.insetBy(dx: 1, dy: 1), cornerRadius: 13).cgPath
        shine.frame = card.bounds
        CATransaction.commit()
        animate(width: card.bounds.width)
    }

    /// 光を左から右へ流し続ける（視差効果を減らす設定なら、止めたまま）。
    private func animate(width: CGFloat) {
        let still = UIAccessibility.isReduceMotionEnabled
        shine.isHidden = still
        guard !still, width > 0, width != shineWidth else { return }
        shineWidth = width
        let move = CABasicAnimation(keyPath: "transform.translation.x")
        move.fromValue = -width
        move.toValue = width
        move.duration = 1.6
        move.repeatCount = .infinity
        // アプリが裏へ回って戻っても続ける。
        move.isRemovedOnCompletion = false
        shine.add(move, forKey: "shine")
    }
}

/// 「画像生成中」の札（きらめく絵と文字。閉じるボタンは、画面の下に出す時だけ）。
@MainActor
private final class DrawingWaitBadge: UIView {
    static let color = InkBridge.uiColor(ExplainColor.purple.argb)

    init(label text: String, onClose: (() -> Void)?) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = "drawingWaitBadge"
        backgroundColor = Self.color
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous

        let icon = UIImageView(image: UIImage(systemName: "sparkles"))
        icon.tintColor = .white
        icon.isAccessibilityElement = false
        if !UIAccessibility.isReduceMotionEnabled {
            icon.addSymbolEffect(.breathe, options: .repeat(.continuous))
        }
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .white
        var views: [UIView] = [icon, label]
        if let onClose {
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: "xmark")
            config.baseForegroundColor = .white
            let close = UIButton(configuration: config, primaryAction: UIAction { _ in onClose() })
            close.accessibilityLabel = "この表示を消す"
            close.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            close.heightAnchor.constraint(equalToConstant: 44).isActive = true
            views.append(close)
        }
        let stack = UIStackView(arrangedSubviews: views)
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: onClose == nil ? -16 : -2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }
}

// MARK: - 命令とつなぐ

extension SecretaryDrawingWaitEnvironment {
    /// アプリの本物。
    static let app = SecretaryDrawingWaitEnvironment(
        openPage: { SecretaryOpenPage.current() },
        isLocked: { NoteLock.shared.needsUnlock($0) },
        stage: { DrawingWaitController.shared.stage(noteID: $0) },
        current: { DrawingWaitController.shared.wait }
    )
}
