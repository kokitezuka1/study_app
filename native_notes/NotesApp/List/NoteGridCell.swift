import UIKit

/// 一覧の1枚。上にページの絵（角を丸め、薄い影で浮かせる）、下に題名と更新日時。
/// 文字はシステムの文字の型（Dynamic Type）に合わせる。
final class NoteGridCell: UICollectionViewCell {
    static let reuseID = "noteCell"

    /// いま出しているノート（絵が後から届いた時、別のノートに使い回されていないかを確かめる）。
    var noteID: String?

    private let paper = UIView()
    private let thumbnail = UIImageView()
    private let titleLabel = UILabel()
    private let dateLabel = UILabel()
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

        paper.addSubview(thumbnail)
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

    func configure(title: String, date: String, pageAspect: CGFloat) {
        titleLabel.text = title
        dateLabel.text = date
        thumbnail.image = nil
        aspectConstraint?.isActive = false
        // ページの縦横比のまま（横長の PDF も歪めない）。ただし極端に細長い時は 0.5〜1.6 に収める。
        let ratio = min(max(pageAspect, 0.5), 1.6)
        aspectConstraint = paper.heightAnchor.constraint(equalTo: paper.widthAnchor, multiplier: ratio)
        aspectConstraint?.isActive = true
    }

    func setThumbnail(_ image: UIImage) {
        thumbnail.image = image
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

private extension UIFont {
    /// 文字の型を保ったまま太さだけ変える。
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight],
        ])
        return UIFont(descriptor: descriptor, size: 0)
    }
}
