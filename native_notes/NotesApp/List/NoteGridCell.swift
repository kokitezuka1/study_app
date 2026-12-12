import UIKit

/// 一覧の1枚。上にページの絵（角を丸め、薄い影で浮かせる）、下に題名と、教科・更新日時・ページ数。
/// お気に入りは右上の星、ゴミ箱では右上に「あと N日」。選ぶ時は右下に丸い印（写真・ファイルと同じ）。
/// 文字はシステムの文字の型（Dynamic Type）に合わせる。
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
    private let daysBadge = UILabel()
    private let daysBackground = UIView()
    private let checkmark = UIImageView()
    private var aspectConstraint: NSLayoutConstraint?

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

        paper.addSubview(thumbnail)
        paper.addSubview(favoriteBadge)
        daysBackground.addSubview(daysBadge)
        paper.addSubview(daysBackground)
        paper.addSubview(checkmark)
        contentView.addSubview(paper)
        contentView.addSubview(titleLabel)
        contentView.addSubview(dateLabel)

        NSLayoutConstraint.activate([
            paper.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            paper.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            paper.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            thumbnail.topAnchor.constraint(equalTo: paper.topAnchor),
            thumbnail.leadingAnchor.constraint(equalTo: paper.leadingAnchor),
            thumbnail.trailingAnchor.constraint(equalTo: paper.trailingAnchor),
            thumbnail.bottomAnchor.constraint(equalTo: paper.bottomAnchor),
            favoriteBadge.topAnchor.constraint(equalTo: paper.topAnchor, constant: 8),
            favoriteBadge.trailingAnchor.constraint(equalTo: paper.trailingAnchor, constant: -8),
            daysBackground.topAnchor.constraint(equalTo: paper.topAnchor, constant: 8),
            daysBackground.trailingAnchor.constraint(equalTo: paper.trailingAnchor, constant: -8),
            daysBadge.topAnchor.constraint(equalTo: daysBackground.topAnchor, constant: 3),
            daysBadge.bottomAnchor.constraint(equalTo: daysBackground.bottomAnchor, constant: -3),
            daysBadge.leadingAnchor.constraint(equalTo: daysBackground.leadingAnchor, constant: 8),
            daysBadge.trailingAnchor.constraint(equalTo: daysBackground.trailingAnchor, constant: -8),
            checkmark.trailingAnchor.constraint(equalTo: paper.trailingAnchor, constant: -8),
            checkmark.bottomAnchor.constraint(equalTo: paper.bottomAnchor, constant: -8),
            titleLabel.topAnchor.constraint(equalTo: paper.bottomAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            dateLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            dateLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            dateLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            dateLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])

        // CGColor はダークモードの切り替えで自動で変わらないので、付け直す。
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: NoteGridCell, _: UITraitCollection) in
            cell.paper.layer.borderColor = UIColor.separator.resolvedColor(with: cell.traitCollection).cgColor
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// - Parameters:
    ///   - date: 題名の下の小さな行（教科・更新日時・ページ数など）。
    ///   - daysLeft: ゴミ箱のとき、完全に消えるまでの日数（それ以外は nil）。
    func configure(title: String, date: String, pageAspect: CGFloat, isFavorite: Bool = false, daysLeft: Int? = nil) {
        titleLabel.text = title
        dateLabel.text = date
        thumbnail.image = nil
        favoriteBadge.isHidden = !isFavorite || daysLeft != nil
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
        paper.layer.borderWidth = isSelectionMode && state.isSelected ? 3 : 0.5
        paper.layer.borderColor = (isSelectionMode && state.isSelected ? UIColor.tintColor : UIColor.separator)
            .resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        paper.layer.shadowPath = UIBezierPath(roundedRect: paper.bounds, cornerRadius: 10).cgPath
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.15) {
                self.paper.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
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
