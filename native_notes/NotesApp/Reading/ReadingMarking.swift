import UIKit

/// 長文の「わからない」の印の動き。道具の「わからない」を選ぶと、
/// - ペンでなぞった所（「指で書く」の時は指も）が、語の区切りに合わせて青くなる。1語ならタップでもよい。
/// - 付けるとすぐ、理由を書く小さな窓が出る。書かずに外を押せば、色だけ残る。
/// 付けた印は、どの道具の時も指でタップすると開ける。本文の下には「わからなかった所」の一覧が出る。
@MainActor
final class ReadingMarking: NSObject, UIPopoverPresentationControllerDelegate {
    private let book: ReadingMarkBook
    private weak var host: UIViewController?
    private weak var scroll: UIScrollView?
    private var sheets: [PassageMarks] = []

    init(book: ReadingMarkBook, host: UIViewController, scroll: UIScrollView) {
        self.book = book
        self.host = host
        self.scroll = scroll
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .agendaDataChanged, object: nil)
    }

    /// 本文の紙に印の層を付ける。返す一覧は、紙のすぐ下に置く。
    func attach(to paper: PassagePaperView, no: String, body: String) -> UIView {
        let sheet = PassageMarks(paper: paper, no: no, body: body)
        sheet.onAdd = { [weak self, weak sheet] range in
            guard let self, let sheet else { return }
            let mark = self.book.add(no: no, range: range, body: body)
            UISelectionFeedbackGenerator().selectionChanged()
            self.refresh()
            self.open(mark, on: sheet)
        }
        sheet.onOpen = { [weak self, weak sheet] mark in
            guard let self, let sheet else { return }
            self.open(mark, on: sheet)
        }
        sheet.list.onOpen = { [weak self, weak sheet] mark in
            guard let self, let sheet else { return }
            if let scroll = self.scroll, let rect = sheet.rect(of: mark) {
                scroll.scrollRectToVisible(paper.convert(rect.insetBy(dx: 0, dy: -80), to: scroll), animated: false)
            }
            self.open(mark, on: sheet)
        }
        // 印を付けている間は、なぞる動きをスクロールより先に見る。
        scroll?.panGestureRecognizer.require(toFail: sheet.pan)
        sheets.append(sheet)
        refresh()
        return sheet.list
    }

    /// 道具が「わからない」の間だけ、なぞって付けられる。
    func setActive(_ active: Bool, finger: Bool) {
        for sheet in sheets { sheet.setActive(active, finger: finger) }
    }

    func sendNow() { book.sendNow() }

    @objc private func refresh() {
        let pending = book.pending
        for sheet in sheets { sheet.show(book.marks(no: sheet.no), pending: pending) }
    }

    private func open(_ mark: ReadingMark, on sheet: PassageMarks) {
        guard let host, host.presentedViewController == nil else { return }
        let editor = ReadingMarkEditor(mark: mark)
        editor.onChange = { [weak self] kind, comment in
            self?.book.setReason(mark.id, kind: kind, comment: comment)
            self?.refresh()
        }
        editor.onRemove = { [weak self, weak host] in
            self?.book.remove(mark)
            self?.refresh()
            host?.dismiss(animated: true)
        }
        editor.modalPresentationStyle = .popover
        if let popover = editor.popoverPresentationController {
            popover.delegate = self
            // 本文に無い印（本文が差し替わった時）は、一覧から出す。
            if let rect = sheet.rect(of: mark) {
                popover.sourceView = sheet.paper
                popover.sourceRect = rect
            } else {
                popover.sourceView = sheet.list
                popover.sourceRect = sheet.list.bounds
            }
            // 狭い画面では、下から半分だけ出す（本文が見えるまま書ける）。
            let small = popover.adaptiveSheetPresentationController
            small.detents = [.medium()]
            small.prefersGrabberVisible = true
        }
        host.present(editor, animated: true)
    }
}

/// 1枚の紙の印: 色を塗る層と、なぞる・タップの動き。
@MainActor
final class PassageMarks: NSObject, UIGestureRecognizerDelegate {
    let paper: PassagePaperView
    let no: String
    let list = ReadingMarkListView()
    let pan = UIPanGestureRecognizer()
    var onAdd: ((NSRange) -> Void)?
    var onOpen: ((ReadingMark) -> Void)?

    private let body: String
    private let tap = UITapGestureRecognizer()
    private let paint = PassageMarkPaint()
    private var marks: [ReadingMark] = []
    private var active = false

    init(paper: PassagePaperView, no: String, body: String) {
        self.paper = paper
        self.no = no
        self.body = body
        super.init()
        // 文字の後ろに塗る（文字の層は透けている）。
        paint.translatesAutoresizingMaskIntoConstraints = false
        paint.rects = { [weak paper] in paper?.lineRects(of: $0) ?? [] }
        paper.insertSubview(paint, at: 0)
        NSLayoutConstraint.activate([
            paint.topAnchor.constraint(equalTo: paper.topAnchor), paint.bottomAnchor.constraint(equalTo: paper.bottomAnchor),
            paint.leadingAnchor.constraint(equalTo: paper.leadingAnchor), paint.trailingAnchor.constraint(equalTo: paper.trailingAnchor),
        ])
        pan.addTarget(self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        pan.isEnabled = false
        tap.addTarget(self, action: #selector(tapped))
        tap.delegate = self
        paper.addGestureRecognizer(pan)
        paper.addGestureRecognizer(tap)
        setActive(false, finger: false)
    }

    func setActive(_ active: Bool, finger: Bool) {
        self.active = active
        let pencil = NSNumber(value: UITouch.TouchType.pencil.rawValue), direct = NSNumber(value: UITouch.TouchType.direct.rawValue)
        pan.isEnabled = active
        pan.allowedTouchTypes = finger ? [pencil, direct] : [pencil]
        // ほかの道具の時は、指のタップで付けた印を開くだけ（「指で書く」の間は書くほうが先）。
        tap.isEnabled = active || !finger
        tap.allowedTouchTypes = active ? [pencil, direct] : [direct]
        paper.canvas.isUserInteractionEnabled = !active
    }

    func show(_ marks: [ReadingMark], pending: Bool) {
        self.marks = marks
        paint.marks = marks.compactMap { mark in mark.range(in: body).map { (range: $0, hasReason: mark.hasReason) } }
        list.show(marks, pending: pending)
    }

    /// 印の場所（紙の座標。2行にまたがる時は最初の行）。
    func rect(of mark: ReadingMark) -> CGRect? { mark.range(in: body).flatMap { paper.lineRects(of: $0).first } }

    private func mark(at point: CGPoint) -> ReadingMark? {
        marks.first { mark in
            guard let range = mark.range(in: body) else { return false }
            return paper.lineRects(of: range).contains { $0.insetBy(dx: -4, dy: -8).contains(point) }
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        active || mark(at: gestureRecognizer.location(in: paper)) != nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        otherGestureRecognizer !== pan
    }

    @objc private func tapped() {
        let point = tap.location(in: paper)
        if let mark = mark(at: point) {
            onOpen?(mark)
        } else if active, let index = paper.bodyIndex(at: point, near: true), let range = ReadingMarkText.word(at: index, in: body) {
            onAdd?(range)
        }
    }

    @objc private func panned() {
        let end = pan.location(in: paper), moved = pan.translation(in: paper)
        let start = CGPoint(x: end.x - moved.x, y: end.y - moved.y)
        // 横になぞっている間は、手が少し上下しても同じ行とみなす。
        let sameLine = abs(moved.y) < paper.lineStep * 0.6
        let range = paper.bodyIndex(at: start).flatMap { a in
            paper.bodyIndex(at: CGPoint(x: end.x, y: sameLine ? start.y : end.y)).flatMap { ReadingMarkText.snap(from: a, to: $0, in: body) }
        }
        switch pan.state {
        case .began, .changed:
            paint.preview = range
        case .ended:
            paint.preview = nil
            if let range { onAdd?(range) }
        default:
            paint.preview = nil
        }
    }
}

/// 印の色。理由を書いた印には下線も付ける（色だけに頼らない）。
@MainActor
final class PassageMarkPaint: UIView {
    var rects: (NSRange) -> [CGRect] = { _ in [] }
    var marks: [(range: NSRange, hasReason: Bool)] = [] { didSet { setNeedsDisplay() } }
    var preview: NSRange? { didSet { if preview != oldValue { setNeedsDisplay() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func draw(_ rect: CGRect) {
        let blue = UIColor(red: 0.35, green: 0.65, blue: 1, alpha: 1)
        func fill(_ range: NSRange, _ alpha: CGFloat, line: Bool) {
            for r in rects(range) {
                let box = r.insetBy(dx: -2, dy: -1)
                blue.withAlphaComponent(alpha).setFill()
                UIBezierPath(roundedRect: box, cornerRadius: 4).fill()
                guard line else { continue }
                UIColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1).setFill()
                UIBezierPath(rect: CGRect(x: box.minX, y: box.maxY, width: box.width, height: 2)).fill()
            }
        }
        for mark in marks { fill(mark.range, 0.38, line: mark.hasReason) }
        if let preview { fill(preview, 0.22, line: false) }
    }
}
