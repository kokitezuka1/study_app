import UIKit

// 秘書の画面の部品（吹き出し・日付・届いたかの1行・カード）。メッセージアプリに寄せた見た目。

@MainActor
enum SecretaryStyle {
    /// 声かけ・報告の level の色。
    static func levelColor(_ level: String) -> UIColor {
        switch level {
        case "warn": .systemOrange
        case "praise": .systemGreen
        case "alert", "bad": .systemRed
        case "ok": .systemGreen
        case "info": .systemBlue
        default: .systemGray
        }
    }

    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "H:mm"
        return f.string(from: date)
    }

    /// 「12月12日(土)」。
    static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "M月d日(E)"
        return f.string(from: date)
    }

    /// 角丸の面（カードの土台）。
    static func card(_ content: UIView, insets: NSDirectionalEdgeInsets = .init(top: 12, leading: 14, bottom: 12, trailing: 14),
                     background: UIColor = .secondarySystemBackground) -> UIView {
        let box = UIView()
        box.backgroundColor = background
        box.layer.cornerRadius = 14
        box.layer.cornerCurve = .continuous
        content.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: box.topAnchor, constant: insets.top),
            content.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -insets.bottom),
            content.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: insets.leading),
            content.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -insets.trailing),
        ])
        return box
    }

    static func label(_ text: String, style: UIFont.TextStyle, weight: UIFont.Weight? = nil, color: UIColor = .label, lines: Int = 0) -> UILabel {
        let l = UILabel()
        l.text = text
        if let weight {
            let base = UIFont.preferredFont(forTextStyle: style)
            l.font = UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: base.pointSize, weight: weight))
        } else {
            l.font = .preferredFont(forTextStyle: style)
        }
        l.adjustsFontForContentSizeCategory = true
        l.textColor = color
        l.numberOfLines = lines
        return l
    }

    static func vstack(_ views: [UIView], spacing: CGFloat = 4, alignment: UIStackView.Alignment = .fill) -> UIStackView {
        let s = UIStackView(arrangedSubviews: views)
        s.axis = .vertical
        s.spacing = spacing
        s.alignment = alignment
        return s
    }

    static func hstack(_ views: [UIView], spacing: CGFloat = 8, alignment: UIStackView.Alignment = .center) -> UIStackView {
        let s = UIStackView(arrangedSubviews: views)
        s.axis = .horizontal
        s.spacing = spacing
        s.alignment = alignment
        return s
    }

    static func button(_ title: String, prominent: Bool, destructive: Bool = false, action: @escaping () -> Void) -> UIButton {
        var config: UIButton.Configuration = prominent ? .borderedProminent() : .bordered()
        config.title = title
        config.cornerStyle = .large
        config.buttonSize = .medium
        if destructive { config.baseForegroundColor = prominent ? .white : .systemRed }
        if destructive && prominent { config.baseBackgroundColor = .systemRed }
        let b = LiquidGlass.button(configuration: config, primaryAction: UIAction { _ in action() })
        return b
    }
}

// MARK: - 会話の行

/// 吹き出し1つ（自分は右の青、秘書は左の灰色）。
final class SecretaryBubbleCell: UITableViewCell {
    static let reuseID = "bubble"
    private let bubble = UIView()
    private let body = UILabel()
    private let caption = UILabel()
    private var leading: NSLayoutConstraint!
    private var trailing: NSLayoutConstraint!
    private var leadingMin: NSLayoutConstraint!
    private var trailingMin: NSLayoutConstraint!

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        bubble.translatesAutoresizingMaskIntoConstraints = false
        bubble.layer.cornerRadius = 18
        bubble.layer.cornerCurve = .continuous
        body.translatesAutoresizingMaskIntoConstraints = false
        body.numberOfLines = 0
        body.font = .preferredFont(forTextStyle: .body)
        body.adjustsFontForContentSizeCategory = true
        caption.translatesAutoresizingMaskIntoConstraints = false
        caption.font = .preferredFont(forTextStyle: .caption2)
        caption.adjustsFontForContentSizeCategory = true
        caption.textColor = .secondaryLabel
        contentView.addSubview(caption)
        contentView.addSubview(bubble)
        bubble.addSubview(body)
        leading = bubble.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor)
        trailing = bubble.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor)
        leadingMin = bubble.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.layoutMarginsGuide.leadingAnchor, constant: 48)
        trailingMin = bubble.trailingAnchor.constraint(lessThanOrEqualTo: contentView.layoutMarginsGuide.trailingAnchor, constant: -48)
        NSLayoutConstraint.activate([
            caption.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            caption.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 10),
            caption.trailingAnchor.constraint(lessThanOrEqualTo: contentView.layoutMarginsGuide.trailingAnchor),
            bubble.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 2),
            bubble.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, multiplier: 0.78),
            body.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 8),
            body.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -8),
            body.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 12),
            body.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func configure(_ m: SecretaryMessage, claudeCode: Bool) {
        body.text = m.text
        var tags: [String] = [SecretaryStyle.time(m.at)]
        if m.isVoice { tags.append("音声") }
        if claudeCode { tags.append("Claude Code") }
        if !m.isUser && m.from == "secretary" { tags.insert("秘書", at: 0) }
        caption.text = tags.joined(separator: " · ")
        caption.textAlignment = m.isUser ? .right : .left
        if m.isUser {
            bubble.backgroundColor = claudeCode ? .systemIndigo : .systemBlue
            body.textColor = .white
            NSLayoutConstraint.deactivate([leading, trailingMin])
            NSLayoutConstraint.activate([trailing, leadingMin])
        } else {
            bubble.backgroundColor = claudeCode ? UIColor.systemIndigo.withAlphaComponent(0.15) : .systemGray5
            body.textColor = .label
            NSLayoutConstraint.deactivate([trailing, leadingMin])
            NSLayoutConstraint.activate([leading, trailingMin])
        }
        accessibilityLabel = (m.isUser ? "自分: " : "秘書: ") + m.text
    }
}

/// 小さな中央寄せの文字の行（日付・届いたか・空のとき）。
final class SecretaryCaptionCell: UITableViewCell {
    static let reuseID = "caption"
    private let label = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .preferredFont(forTextStyle: .caption1)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        spinner.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        contentView.addSubview(label)
        contentView.addSubview(spinner)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.layoutMarginsGuide.leadingAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: contentView.layoutMarginsGuide.trailingAnchor),
            spinner.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            spinner.trailingAnchor.constraint(equalTo: label.leadingAnchor, constant: -2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private var alignConstraint: NSLayoutConstraint?

    func configure(_ text: String, color: UIColor = .secondaryLabel, alignment: NSTextAlignment = .center, busy: Bool = false, bold: Bool = false) {
        label.text = text
        label.textColor = color
        label.textAlignment = alignment
        label.font = bold
            ? UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .semibold))
            : .preferredFont(forTextStyle: .caption1)
        alignConstraint?.isActive = false
        switch alignment {
        case .right: alignConstraint = label.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor, constant: -6)
        case .left: alignConstraint = label.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor, constant: 6)
        default: alignConstraint = label.centerXAnchor.constraint(equalTo: contentView.centerXAnchor)
        }
        alignConstraint?.isActive = true
        if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
    }
}

// MARK: - 上のカード

/// 秘書から届いた、データを変える命令の確認カード。「実行」を押すまで何も変わらない。
final class SecretaryActionCardView: UIView {
    init(card: SecretaryPendingAction, onRun: @escaping () -> Void, onDecline: @escaping () -> Void) {
        super.init(frame: .zero)
        let iconView = UIImageView(image: UIImage(systemName: "wand.and.stars"))
        iconView.tintColor = .systemIndigo
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        let caption = SecretaryStyle.label("秘書からの依頼・\(SecretaryStyle.time(card.receivedAt))", style: .caption1, color: .secondaryLabel)
        let title = SecretaryStyle.label(card.title, style: .headline)
        let text = [card.detail, card.reason].filter { !$0.isEmpty }.joined(separator: "\n")
        let detail = SecretaryStyle.label(text, style: .subheadline, color: .secondaryLabel)
        detail.isHidden = text.isEmpty
        let note = SecretaryStyle.label("実行すると、やる前の控えを取るので、あとで元に戻せます。", style: .caption2, color: .tertiaryLabel)
        let destructive = SecretaryActionCardView.isDestructive(card)
        let decline = SecretaryStyle.button("やめる", prominent: false, action: onDecline)
        let run = SecretaryStyle.button("実行", prominent: true, destructive: destructive, action: onRun)
        let buttons = SecretaryStyle.hstack([decline, run], spacing: 10, alignment: .fill)
        buttons.distribution = .fillEqually
        let head = SecretaryStyle.hstack([iconView, caption], spacing: 6)
        let stack = SecretaryStyle.vstack([head, title, detail, note, buttons], spacing: 6)
        stack.setCustomSpacing(12, after: note)
        let box = SecretaryStyle.card(stack)
        box.layer.borderWidth = 1
        box.layer.borderColor = UIColor.systemIndigo.withAlphaComponent(0.35).cgColor
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor), box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor), box.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        accessibilityElements = [title, detail, decline, run]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 消す・ゴミ箱へ入れる命令（「実行」を赤くし、もう一度たずねる）。定義で destructive の命令も同じ。
    static let destructive: Set<String> = ["page_delete", "note_trash", "text_delete", "outline_delete", "restore_snapshot"]

    static func isDestructive(_ card: SecretaryPendingAction) -> Bool {
        card.destructive || destructive.contains(card.name)
    }
}

/// 「claude.ai からログインしようとしています」のカード（5分以内に答える。確認なしでその場で押せる）。
final class SecretaryLoginCardView: UIView {
    init(approval: SecretaryApproval, onDecide: @escaping (Bool) -> Void) {
        super.init(frame: .zero)
        let iconView = UIImageView(image: UIImage(systemName: "lock.shield.fill"))
        iconView.tintColor = .systemRed
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        let title = SecretaryStyle.label("claude.ai からログインしようとしています。あなたですか？", style: .headline)
        let sub = SecretaryStyle.label("5分以内に答えてください。心当たりがなければ「やめる」。", style: .footnote, color: .secondaryLabel)
        var rows: [UIView] = [SecretaryStyle.hstack([iconView, title], spacing: 8, alignment: .top), sub]
        let code = approval.confirmCode
        if !code.isEmpty {
            rows.append(SecretaryStyle.label("ブラウザに出ているコードと同じか確かめてください:", style: .subheadline, weight: .semibold))
            let codeLabel = UILabel()
            codeLabel.attributedText = NSAttributedString(string: code, attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 34, weight: .heavy), .kern: 6, .foregroundColor: UIColor.systemRed,
            ])
            codeLabel.accessibilityLabel = "確認コード \(code.map(String.init).joined(separator: " "))"
            rows.append(codeLabel)
        }
        let no = SecretaryStyle.button("やめる", prominent: false) { onDecide(false) }
        let ok = SecretaryStyle.button("OK", prominent: true) { onDecide(true) }
        let buttons = SecretaryStyle.hstack([no, ok], spacing: 10, alignment: .fill)
        buttons.distribution = .fillEqually
        rows.append(buttons)
        let stack = SecretaryStyle.vstack(rows, spacing: 6)
        let box = SecretaryStyle.card(stack, background: UIColor.systemRed.withAlphaComponent(0.12))
        box.layer.borderWidth = 1
        box.layer.borderColor = UIColor.systemRed.withAlphaComponent(0.5).cgColor
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor), box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor), box.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }
}

/// 状態の知らせ（止まっている・つながらない）。
final class SecretaryBannerView: UIView {
    init(symbol: String, text: String, color: UIColor) {
        super.init(frame: .zero)
        let iconView = UIImageView(image: UIImage(systemName: symbol))
        iconView.tintColor = color
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        let label = SecretaryStyle.label(text, style: .footnote, weight: .semibold, color: color)
        let row = SecretaryStyle.hstack([iconView, label], spacing: 8)
        let box = SecretaryStyle.card(row, insets: .init(top: 8, leading: 12, bottom: 8, trailing: 12),
                                      background: color.withAlphaComponent(0.12))
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor), box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor), box.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }
}

/// 声かけ1件（左に色の帯、題・時刻・本文、戻せるものは「元に戻す」）。
final class SecretaryNoteView: UIView {
    init(note: SecretaryNote, undo: UIView?) {
        super.init(frame: .zero)
        let bar = UIView()
        bar.backgroundColor = SecretaryStyle.levelColor(note.level)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.widthAnchor.constraint(equalToConstant: 4).isActive = true
        bar.layer.cornerRadius = 2
        let title = SecretaryStyle.label(note.headline, style: .subheadline, weight: .semibold)
        let time = SecretaryStyle.label(SecretaryStyle.time(note.at), style: .caption2, color: .tertiaryLabel)
        time.setContentHuggingPriority(.required, for: .horizontal)
        var rows: [UIView] = [SecretaryStyle.hstack([title, time], spacing: 8, alignment: .firstBaseline)]
        if !note.title.isEmpty && !note.body.isEmpty {
            rows.append(SecretaryStyle.label(note.body, style: .footnote, color: .secondaryLabel))
        }
        if let undo { rows.append(undo) }
        let text = SecretaryStyle.vstack(rows, spacing: 3, alignment: .fill)
        let row = SecretaryStyle.hstack([bar, text], spacing: 10, alignment: .fill)
        let box = SecretaryStyle.card(row, insets: .init(top: 10, leading: 10, bottom: 10, trailing: 12))
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor), box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor), box.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }
}

/// 秘書の報告（各節は1行目の要約、タップで全行）。畳んだかどうかは覚える。
final class SecretaryReportView: UIView {
    private static let openKey = "secretaryReportOpen"
    private let report: SecretaryReport
    private let stack = UIStackView()
    private var expanded: Set<String> = []

    init(report: SecretaryReport) {
        self.report = report
        super.init(frame: .zero)
        stack.axis = .vertical
        stack.spacing = 6
        let box = SecretaryStyle.card(stack)
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor), box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor), box.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private var isOpen: Bool {
        get { UserDefaults.standard.object(forKey: Self.openKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.openKey) }
    }

    private func rebuild() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let bad = report.badSections.count
        var config = LiquidGlass.plain()
        config.title = report.heading + (bad > 0 ? "・要対応 \(bad)" : "")
        config.image = UIImage(systemName: isOpen ? "chevron.up" : "chevron.down")
        config.imagePlacement = .trailing
        config.imagePadding = 6
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        config.contentInsets = .zero
        config.baseForegroundColor = bad > 0 ? .systemRed : .label
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var a = incoming
            a.font = UIFont.preferredFont(forTextStyle: .headline)
            return a
        }
        let header = LiquidGlass.button(configuration: config, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.isOpen.toggle()
            self.rebuild()
        })
        header.contentHorizontalAlignment = .leading
        stack.addArrangedSubview(header)
        guard isOpen else { return }
        for s in report.sections {
            // 点は見出しの1行目の高さにそろえる（firstBaseline だと行の高さが決まらず、行どうしが重なっていた）。
            let dot = UIView()
            dot.backgroundColor = SecretaryStyle.levelColor(s.level)
            dot.layer.cornerRadius = 4
            dot.translatesAutoresizingMaskIntoConstraints = false
            let dotBox = UIView()
            dotBox.translatesAutoresizingMaskIntoConstraints = false
            dotBox.addSubview(dot)
            let lineHeight = UIFont.preferredFont(forTextStyle: .subheadline).lineHeight
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8),
                dotBox.widthAnchor.constraint(equalToConstant: 8),
                dotBox.heightAnchor.constraint(equalToConstant: max(8, lineHeight)),
                dot.centerXAnchor.constraint(equalTo: dotBox.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: dotBox.centerYAnchor),
            ])
            let open = expanded.contains(s.key + s.title)
            let body = open ? s.lines.joined(separator: "\n") : s.summary
            let title = SecretaryStyle.label(s.title, style: .subheadline, weight: .semibold)
            let text = SecretaryStyle.label(body, style: .footnote, color: .secondaryLabel)
            text.isHidden = body.isEmpty
            for l in [title, text] { l.setContentCompressionResistancePriority(.required, for: .vertical) }
            let row = SecretaryStyle.hstack([dotBox, SecretaryStyle.vstack([title, text], spacing: 2)], spacing: 8, alignment: .top)
            let key = s.key + s.title
            let tap = UITapGestureRecognizer(target: self, action: #selector(toggleSection(_:)))
            row.addGestureRecognizer(tap)
            row.accessibilityIdentifier = key
            row.isAccessibilityElement = true
            row.accessibilityLabel = "\(s.title)。\(body)"
            row.accessibilityHint = s.lines.count > 1 ? "タップで全部を表示" : nil
            stack.addArrangedSubview(row)
        }
    }

    @objc private func toggleSection(_ g: UITapGestureRecognizer) {
        guard let key = g.view?.accessibilityIdentifier else { return }
        if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) }
        rebuild()
    }
}

/// 「元に戻す」ボタン、または今の状態（戻しています… / 戻しました / 戻せませんでした）。
@MainActor
enum SecretaryUndoControl {
    static func make(state: SecretaryUndoState, failedNote: String, onUndo: @escaping () -> Void) -> UIView? {
        switch state {
        case .available, .unknown:
            var config = LiquidGlass.plain()
            config.title = "元に戻す"
            config.image = UIImage(systemName: "arrow.uturn.backward")
            config.imagePadding = 4
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12)
            config.contentInsets = .init(top: 4, leading: 0, bottom: 4, trailing: 0)
            let b = LiquidGlass.button(configuration: config, primaryAction: UIAction { _ in onUndo() })
            b.contentHorizontalAlignment = .leading
            return b
        case .undoing:
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            return SecretaryStyle.hstack([spinner, SecretaryStyle.label("戻しています…", style: .caption1, color: .secondaryLabel)], spacing: 4)
        case .undone:
            return SecretaryStyle.label("戻しました", style: .caption1, weight: .semibold, color: .secondaryLabel)
        case .reverted:
            return SecretaryStyle.label("自動で戻されました", style: .caption1, weight: .semibold, color: .secondaryLabel)
        case .failed:
            return SecretaryStyle.label(failedNote.isEmpty ? "戻せませんでした" : "戻せませんでした（\(failedNote)）",
                                        style: .caption1, weight: .semibold, color: .systemRed)
        case .other:
            return nil
        }
    }
}
