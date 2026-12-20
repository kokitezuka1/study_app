import UIKit

/// 一覧の1枚。上にページの絵（角を丸め、薄い影で浮かせる）、下に題名と、教科・更新日時・ページ数。
/// お気に入りは右上の星、ゴミ箱では右上に「あと N日」。選ぶ時は右下に丸い印（写真・ファイルと同じ）。
/// 「この端末だけに保存」のノートは左上に雲に斜線の印（今のアプリと同じ）。
/// 文字はシステムの文字の型（Dynamic Type）に合わせる。ドットのテーマ（黒）の時は、黒いタイルに番号とページ数（点の数字）。
final class NoteGridCell: UICollectionViewCell {
    static let reuseID = "noteCell"

    /// いま出しているノート（絵が後から届いた時、別のノートに使い回されていないかを確かめる）。
    var noteID: String?

    /// 選ぶ状態（一覧の「選択」）。選んだかどうかは isSelected。
    var isSelectionMode = false {
        didSet { if oldValue != isSelectionMode { setNeedsUpdateConfiguration() } }
    }

    private let paper = UIView()
    private let thumbnail = UIImageView()
    private let titleLabel = UILabel()
    private let dateLabel = UILabel()
    private let favoriteBadge = UIImageView()
    /// この端末だけに保存（同期しない）の印。
    private let localBadge = UIImageView()
    private let daysBadge = UILabel()
    private let daysBackground = UIView()
    private let checkmark = UIImageView()
    private var aspectConstraint: NSLayoutConstraint?
    // ドットのテーマ（黒）の時だけ使う: 黒いタイル、左上の番号、右上のページ数（点の数字）。
    private let tile = DotTileView()
    private let indexLabel = DotMatrixLabel(pitch: 1.6, color: DotTheme.textSecondary)
    private let pagesLabel = DotMatrixLabel(pitch: 1.6, color: DotTheme.dotNeutral)
    private var standardConstraints: [NSLayoutConstraint] = []
    private var dotConstraints: [NSLayoutConstraint] = []
    /// iPadOS 26: 紙の絵と名前・日付を、ガラスのカードに入れる（12/21「2で」）。
    private var glassConstraints: [NSLayoutConstraint] = []
    private var activeConstraints: [NSLayoutConstraint] = []
    private(set) var isDotStyle = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "noteRow"

        paper.translatesAutoresizingMaskIntoConstraints = false
        paper.backgroundColor = .white
        paper.layer.cornerRadius = 10
        paper.layer.cornerCurve = .continuous
        paper.layer.shadowColor = UIColor.black.cgColor
        paper.layer.shadowOpacity = 0.14
        paper.layer.shadowRadius = 5
        paper.layer.shadowOffset = CGSize(width: 0, height: 2)
        paper.layer.borderWidth = 0.5
        paper.layer.borderColor = UIColor.separator.cgColor

        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = 10
        thumbnail.layer.cornerCurve = .continuous
        thumbnail.isAccessibilityElement = false

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2

        dateLabel.translatesAutoresizingMaskIntoConstraints = false
        dateLabel.font = .preferredFont(forTextStyle: .caption1)
        dateLabel.adjustsFontForContentSizeCategory = true
        dateLabel.textColor = .secondaryLabel
        dateLabel.textAlignment = .center
        dateLabel.numberOfLines = 2

        favoriteBadge.translatesAutoresizingMaskIntoConstraints = false
        favoriteBadge.image = UIImage(systemName: "star.fill")
        favoriteBadge.tintColor = .systemYellow
        favoriteBadge.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote)
        favoriteBadge.layer.shadowColor = UIColor.black.cgColor
        favoriteBadge.layer.shadowOpacity = 0.3
        favoriteBadge.layer.shadowRadius = 2
        favoriteBadge.layer.shadowOffset = .zero
        favoriteBadge.isHidden = true
        favoriteBadge.accessibilityLabel = "お気に入り"
        favoriteBadge.isAccessibilityElement = true

        localBadge.translatesAutoresizingMaskIntoConstraints = false
        localBadge.image = UIImage(systemName: "icloud.slash.fill")
        localBadge.contentMode = .center
        localBadge.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        localBadge.tintColor = .white
        localBadge.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        localBadge.layer.cornerRadius = 11
        localBadge.clipsToBounds = true
        localBadge.isHidden = true
        localBadge.accessibilityLabel = "この端末だけに保存"
        localBadge.isAccessibilityElement = true

        daysBackground.translatesAutoresizingMaskIntoConstraints = false
        daysBackground.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        daysBackground.layer.cornerRadius = 9
        daysBackground.layer.cornerCurve = .continuous
        daysBackground.isHidden = true
        daysBadge.translatesAutoresizingMaskIntoConstraints = false
        daysBadge.font = .preferredFont(forTextStyle: .caption2)
        daysBadge.textColor = .white

        checkmark.translatesAutoresizingMaskIntoConstraints = false
        checkmark.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .title2)
        checkmark.isHidden = true

        tile.translatesAutoresizingMaskIntoConstraints = false
        tile.isUserInteractionEnabled = false
        tile.isHidden = true
        indexLabel.translatesAutoresizingMaskIntoConstraints = false
        indexLabel.isAccessibilityElement = false
        indexLabel.isHidden = true
        pagesLabel.translatesAutoresizingMaskIntoConstraints = false
        pagesLabel.isHidden = true
        contentView.addSubview(tile)
        contentView.addSubview(indexLabel)
        contentView.addSubview(pagesLabel)

        paper.addSubview(thumbnail)
        paper.addSubview(favoriteBadge)
        paper.addSubview(localBadge)
        daysBackground.addSubview(daysBadge)
        paper.addSubview(daysBackground)
        paper.addSubview(checkmark)
        contentView.addSubview(paper)
        contentView.addSubview(titleLabel)
        contentView.addSubview(dateLabel)

        // 標準とドットで変わる位置（ドットはタイルの内側に 14 点の余白）。
        standardConstraints = [
            paper.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            paper.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            paper.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            dateLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            dateLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            dateLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ]
        let inset: CGFloat = 14
        dotConstraints = [
            indexLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: inset),
            indexLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: inset),
            pagesLabel.centerYAnchor.constraint(equalTo: indexLabel.centerYAnchor),
            pagesLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -inset),
            paper.topAnchor.constraint(equalTo: indexLabel.bottomAnchor, constant: 12),
            paper.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: inset),
            paper.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -inset),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: inset),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -inset),
            dateLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: inset),
            dateLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -inset),
            dateLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -inset),
        ]
        let card: CGFloat = 12
        glassConstraints = [
            paper.topAnchor.constraint(equalTo: contentView.topAnchor, constant: card),
            paper.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: card),
            paper.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -card),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: card),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -card),
            dateLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: card),
            dateLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -card),
            dateLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -card),
        ]
        activeConstraints = LiquidGlass.isAvailable ? glassConstraints : standardConstraints
        NSLayoutConstraint.activate(activeConstraints)
        if LiquidGlass.isAvailable {
            // 紙はそのまま見せ、その周りをガラスのカードで包む。ペンを近づけると浮く。
            tile.usesGlass = true
            tile.cornerRadius = 20
            tile.isHidden = false
            LiquidGlass.addHover(to: self)
        }
        NSLayoutConstraint.activate([
            tile.topAnchor.constraint(equalTo: contentView.topAnchor),
            tile.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            tile.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            tile.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            thumbnail.topAnchor.constraint(equalTo: paper.topAnchor),
            thumbnail.leadingAnchor.constraint(equalTo: paper.leadingAnchor),
            thumbnail.trailingAnchor.constraint(equalTo: paper.trailingAnchor),
            thumbnail.bottomAnchor.constraint(equalTo: paper.bottomAnchor),
            favoriteBadge.topAnchor.constraint(equalTo: paper.topAnchor, constant: 8),
            favoriteBadge.trailingAnchor.constraint(equalTo: paper.trailingAnchor, constant: -8),
            localBadge.topAnchor.constraint(equalTo: paper.topAnchor, constant: 8),
            localBadge.leadingAnchor.constraint(equalTo: paper.leadingAnchor, constant: 8),
            localBadge.widthAnchor.constraint(equalToConstant: 22),
            localBadge.heightAnchor.constraint(equalToConstant: 22),
            daysBackground.topAnchor.constraint(equalTo: paper.topAnchor, constant: 8),
            daysBackground.trailingAnchor.constraint(equalTo: paper.trailingAnchor, constant: -8),
            daysBadge.topAnchor.constraint(equalTo: daysBackground.topAnchor, constant: 3),
            daysBadge.bottomAnchor.constraint(equalTo: daysBackground.bottomAnchor, constant: -3),
            daysBadge.leadingAnchor.constraint(equalTo: daysBackground.leadingAnchor, constant: 8),
            daysBadge.trailingAnchor.constraint(equalTo: daysBackground.trailingAnchor, constant: -8),
            checkmark.trailingAnchor.constraint(equalTo: paper.trailingAnchor, constant: -8),
            checkmark.bottomAnchor.constraint(equalTo: paper.bottomAnchor, constant: -8),
            titleLabel.topAnchor.constraint(equalTo: paper.bottomAnchor, constant: 10),
            dateLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
        ])

        // CGColor はダークモードの切り替えで自動で変わらないので、付け直す。
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: NoteGridCell, _: UITraitCollection) in
            cell.setNeedsUpdateConfiguration()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// - Parameters:
    ///   - date: 題名の下の小さな行（教科・更新日時・ページ数など）。
    ///   - daysLeft: ゴミ箱のとき、完全に消えるまでの日数（それ以外は nil）。
    ///   - isLocalOnly: この端末だけに保存（同期しない）ノート。
    func configure(title: String, date: String, pageAspect: CGFloat, isFavorite: Bool = false, daysLeft: Int? = nil,
                   isLocalOnly: Bool = false) {
        titleLabel.text = title
        dateLabel.text = date
        thumbnail.image = nil
        favoriteBadge.isHidden = !isFavorite || daysLeft != nil
        localBadge.isHidden = !isLocalOnly
        if let daysLeft {
            daysBadge.text = "あと\(daysLeft)日"
            daysBackground.isHidden = false
            paper.alpha = 0.75
        } else {
            daysBackground.isHidden = true
            paper.alpha = 1
        }
        aspectConstraint?.isActive = false
        // ページの縦横比のまま（横長の PDF も歪めない）。ただし極端に細長い時は 0.5〜1.6 に収める。
        let ratio = min(max(pageAspect, 0.5), 1.6)
        aspectConstraint = paper.heightAnchor.constraint(equalTo: paper.widthAnchor, multiplier: ratio)
        aspectConstraint?.isActive = true
    }

    func setThumbnail(_ image: UIImage) {
        thumbnail.image = image
    }

    /// ドットのテーマ（黒）の見た目にする・戻す。
    /// - Parameters:
    ///   - index: 左上に出す番号（1から）。
    ///   - pages: 右上に出すページ数。
    func setDotStyle(_ on: Bool, index: Int? = nil, pages: Int? = nil) {
        if on != isDotStyle {
            isDotStyle = on
            let next = on ? dotConstraints : (LiquidGlass.isAvailable ? glassConstraints : standardConstraints)
            NSLayoutConstraint.deactivate(activeConstraints)
            NSLayoutConstraint.activate(next)
            activeConstraints = next
        }
        tile.isHidden = !(on || LiquidGlass.isAvailable)
        indexLabel.isHidden = !on
        pagesLabel.isHidden = !on
        indexLabel.text = on ? index.map(DotHeading.number) ?? "" : ""
        pagesLabel.text = on ? pages.map { "\($0)P" } ?? "" : ""
        pagesLabel.spokenText = pages.map { "\($0)ページ" }
        titleLabel.textAlignment = on ? .natural : .center
        dateLabel.textAlignment = on ? .natural : .center
        titleLabel.textColor = on ? DotTheme.text : .label
        dateLabel.textColor = on ? DotTheme.textSecondary : .secondaryLabel
        let radius: CGFloat = on ? 12 : 10
        paper.layer.cornerRadius = radius
        thumbnail.layer.cornerRadius = radius
        paper.layer.shadowOpacity = on ? 0 : 0.14
        favoriteBadge.tintColor = on ? DotTheme.accent : .systemYellow
        // ドット: 印は白い点の色のまま、黒い丸に載せる。
        localBadge.tintColor = on ? DotTheme.dotNeutral : .white
        localBadge.backgroundColor = on ? DotTheme.tile.withAlphaComponent(0.85) : UIColor.black.withAlphaComponent(0.45)
        setNeedsUpdateConfiguration()
        setNeedsLayout()
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        checkmark.isHidden = !isSelectionMode
        if state.isSelected {
            checkmark.image = UIImage(systemName: "checkmark.circle.fill")
            checkmark.tintColor = .tintColor
            checkmark.backgroundColor = .white
            checkmark.layer.cornerRadius = 12
        } else {
            checkmark.image = UIImage(systemName: "circle")
            checkmark.tintColor = .white
            checkmark.backgroundColor = UIColor.black.withAlphaComponent(0.15)
            checkmark.layer.cornerRadius = 12
        }
        let selected = isSelectionMode && state.isSelected
        paper.layer.borderWidth = selected ? 3 : (isDotStyle ? 0 : 0.5)
        paper.layer.borderColor = (selected ? UIColor.tintColor : UIColor.separator)
            .resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        paper.layer.shadowPath = UIBezierPath(roundedRect: paper.bounds, cornerRadius: paper.layer.cornerRadius).cgPath
    }

    /// 長押しのメニューで持ち上げる所（セル全体の四角ではなく、紙・タイルの形だけ。ファイル・写真と同じ）。
    var contextMenuPreview: (view: UIView, cornerRadius: CGFloat) {
        // ドットの時は、タイルの上の番号・題名ごと（タイルはセルいっぱい）。
        if isDotStyle { return (view: contentView, cornerRadius: tile.cornerRadius) }
        return (view: paper, cornerRadius: paper.layer.cornerRadius)
    }

    override var isHighlighted: Bool {
        didSet {
            let pressed = isHighlighted ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
            UIView.animate(withDuration: 0.15) {
                // ドットの時はタイルごと沈める。
                self.paper.transform = self.isDotStyle ? .identity : pressed
                self.contentView.transform = self.isDotStyle ? pressed : .identity
            }
        }
    }
}

/// アプリ全体で使う（検索・AIの画面からも呼ぶので private にしない）。
extension UIFont {
    /// 文字の型を保ったまま太さだけ変える。
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight],
        ])
        return UIFont(descriptor: descriptor, size: 0)
    }
}
