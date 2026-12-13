import UIKit

// 2本指・3本指のタップで元に戻した・やり直した時の小さな知らせ（Goodnotes・フリーボードと同じく、何を戻したかを一瞬出す）。
// 前のアプリの失敗: 指のタップの取り消しは目に見えず、手のひらで勝手に戻っても気づけなかった。
// ボタンの「元に戻す」は押した所が見えているので出さない（指のタップの時だけ）。

/// 知らせの文（決まりだけ。テストで確かめる）。
enum UndoFeedbackText {
    /// - actionName: 元に戻す履歴の操作名（PencilKit の線は空のことが多い）。
    static func message(_ step: FingerTapStep, actionName: String) -> String {
        let name = actionName.trimmingCharacters(in: .whitespacesAndNewlines)
        switch step {
        case .undo: return name.isEmpty ? "元に戻しました" : "元に戻しました：\(name)"
        case .redo: return name.isEmpty ? "やり直しました" : "やり直しました：\(name)"
        }
    }
}

/// 画面の上のほうに一瞬出す、すりガラスのカプセル（触れない。下の操作のじゃまをしない）。
@MainActor
final class EditorToastPresenter {
    private let toast = EditorToastView()
    private var hideTask: Task<Void, Never>?
    private let feedback = UISelectionFeedbackGenerator()

    /// 出す。続けて呼ぶと文を替えて、消えるまでの時間を延ばす。
    func show(_ text: String, in view: UIView) {
        if toast.superview !== view {
            toast.removeFromSuperview()
            toast.translatesAutoresizingMaskIntoConstraints = false
            toast.alpha = 0
            view.addSubview(toast)
            NSLayoutConstraint.activate([
                toast.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
                toast.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
                toast.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -32),
            ])
        }
        view.bringSubviewToFront(toast)
        toast.text = text
        UIAccessibility.post(notification: .announcement, argument: text)
        feedback.selectionChanged()
        if toast.alpha < 1 {
            UIView.animate(withDuration: 0.15) { self.toast.alpha = 1 }
        }
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, let self else { return }
            UIView.animate(withDuration: 0.3) { self.toast.alpha = 0 }
        }
    }
}

/// 「元に戻しました」のカプセル（ページ番号の「3 / 12」と同じ見た目）。
final class EditorToastView: UIView {
    private let label = UILabel()
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))

    var text: String? {
        get { label.text }
        set { label.text = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.clipsToBounds = true
        addSubview(blur)
        label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(label)
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -7),
            label.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -14),
        ])
        accessibilityIdentifier = "editorToast"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        blur.layer.cornerRadius = bounds.height / 2
        blur.layer.cornerCurve = .continuous
    }
}
