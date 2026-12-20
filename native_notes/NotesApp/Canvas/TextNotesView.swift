import UIKit

/// テキストボックス1つの見た目。中身は TextNoteDrawing で描く（PDF・サムネイルと同じ描き方）。
@MainActor
final class TextNoteBoxView: UIView {
    var note: TextNote {
        didSet { if note != oldValue { setNeedsDisplay(); updateAccessibility() } }
    }
    /// 画像座標1あたりの pt。
    var scale: CGFloat = 1 {
        didSet { if scale != oldValue { setNeedsDisplay() } }
    }

    init(note: TextNote) {
        self.note = note
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "textNote"
        accessibilityTraits = .staticText
        updateAccessibility()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    private func updateAccessibility() {
        accessibilityLabel = note.text.isEmpty ? "テキスト（空）" : note.text
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        TextNoteDrawing.drawUnrotated(note, in: bounds, scale: scale, context: context)
    }
}

/// 1ページ分のテキストボックスの層。表示・選ぶ・動かす・幅を変える・文字を打つを受け持つ。
/// 指やペンシルの動きはページ（PageCanvasView）のジェスチャーが受け、ここのメソッドを呼ぶ。
/// この層自身は、文字を打っている間の入力欄だけが触れる（それ以外の場所は下のキャンバスへ通す）。
@MainActor
final class TextNotesView: UIView, UITextViewDelegate {
    /// 右の辺の取っ手をつかめる半径（pt）。
    static let handleGrabRadius: CGFloat = 28

    enum DragMode: Equatable {
        case move
        case resizeWidth
    }

    private(set) var notes: [TextNote] = []
    private(set) var selectedID: String?
    private(set) var editingID: String?
    /// 画像座標1あたりの pt。
    private(set) var scale: CGFloat = 0

    /// 変わった時（before は変わる前。変わった後は notes）。
    var onChange: ((_ before: [TextNote]) -> Void)?
    /// 選んだ・打ち始めた時（ほかのページの選びを外してもらう）。
    var onSelect: (() -> Void)?

    private var boxViews: [String: TextNoteBoxView] = [:]
    private let selectionFrame = UIView()
    private let handle = UIView()
    /// 文字を打つ欄（打っていない時は隠す）。テストから文字を入れるために読めるようにしてある。
    private(set) var editor: UITextView?
    /// 打ち始める前の状態（打ち終わりに、変わったかを比べる）。
    private var editBefore: [TextNote]?
    private var drag: (id: String, mode: DragMode, before: [TextNote], start: CGRect)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        selectionFrame.isUserInteractionEnabled = false
        selectionFrame.layer.borderColor = UIColor.systemBlue.cgColor
        selectionFrame.layer.borderWidth = 1.5
        selectionFrame.layer.cornerRadius = 4
        selectionFrame.isHidden = true
        addSubview(selectionFrame)
        handle.isUserInteractionEnabled = false
        handle.backgroundColor = .white
        handle.layer.borderColor = UIColor.systemBlue.cgColor
        handle.layer.borderWidth = 1.5
        handle.layer.cornerRadius = 4
        handle.isHidden = true
        handle.accessibilityIdentifier = "textNoteHandle"
        addSubview(handle)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// 入力欄の上だけ触れる。ほかは下（キャンバス・ページ）へ通す。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let editor, !editor.isHidden else { return nil }
        let p = convert(point, to: editor)
        return editor.point(inside: p, with: event) ? editor.hitTest(p, with: event) : nil
    }

    // MARK: 中身

    /// 全部差し替える（読み込み・元に戻す・やり直しで使う。知らせない）。
    func setNotes(_ list: [TextNote]) {
        if editingID != nil { cancelEditing() }
        notes = list
        if let id = selectedID, !list.contains(where: { $0.id == id }) { selectedID = nil }
        syncViews()
        layoutNotes()
    }

    func layout(scale: CGFloat) {
        self.scale = scale
        layoutNotes()
    }

    var selectedNote: TextNote? { notes.first { $0.id == selectedID } }

    /// 点（この層の pt）にある一番手前の箱。
    func noteID(at point: CGPoint) -> String? {
        guard scale > 0 else { return nil }
        let p = CGPoint(x: point.x / scale, y: point.y / scale)
        return notes.last(where: { TextNoteGeometry.contains($0, p) })?.id
    }

    func select(_ id: String?) {
        guard selectedID != id else { return }
        if editingID != nil, editingID != id { endEditing() }
        selectedID = id
        layoutNotes()
        if id != nil { onSelect?() }
    }

    /// 選んでいる箱を消す。
    func deleteSelected() {
        guard let id = selectedID else { return }
        if editingID == id { cancelEditing() }
        let before = notes
        notes.removeAll { $0.id == id }
        selectedID = nil
        syncViews()
        layoutNotes()
        onChange?(before)
    }

    /// 選んでいる箱に見た目を当てる（打っている最中なら、その箱）。
    func applyStyle(_ style: TextStyleSettings) {
        guard let id = editingID ?? selectedID, let index = notes.firstIndex(where: { $0.id == id }) else { return }
        var note = notes[index]
        style.apply(to: &note)
        note = TextNoteDrawing.fitted(note)
        guard note != notes[index] else { return }
        if editingID == id {
            // 打っている最中は、打ち終わりにまとめて1つの変更にする。
            notes[index] = note
            styleEditor(for: note)
            layoutNotes()
            return
        }
        let before = notes
        notes[index] = note
        layoutNotes()
        onChange?(before)
    }

    /// しまえる付箋の見出しの上か（点はこの層の pt）。
    func foldHeaderID(at point: CGPoint) -> String? {
        guard scale > 0 else { return nil }
        let p = CGPoint(x: point.x / scale, y: point.y / scale)
        guard let note = notes.last(where: { TextNoteGeometry.contains($0, p) }),
              FoldingStickyGeometry.headerContains(note, p) else { return nil }
        return note.id
    }

    /// しまえる付箋を、しまう ⇄ 広げる（元に戻せる変更として知らせる）。
    func toggleFold(_ id: String) {
        guard let index = notes.firstIndex(where: { $0.id == id }), notes[index].isFoldable else { return }
        if editingID == id { endEditing() }
        let before = notes
        notes[index].setFolded(!notes[index].isFolded)
        layoutNotes()
        onChange?(before)
    }

    // MARK: 文字を打つ

    /// 点（画像座標）に新しい箱を作り、すぐ打てるようにする。空のまま終えたら、作らなかったことになる。
    func addAndEdit(at point: CGPoint, pageSize: CGSize, style: TextStyleSettings, area: CGRect? = nil) {
        endEditing()
        let before = notes
        var note = TextNote(
            id: NoteID.make(),
            rect: TextNoteGeometry.newBox(at: point, pageSize: pageSize, fontSize: style.fontSize, area: area),
            text: "",
            color: style.color,
            fontSize: style.fontSize
        )
        style.apply(to: &note)
        notes.append(note)
        syncViews()
        beginEditing(note.id, before: before)
    }

    /// 箱の文字を打ち直す。
    func beginEditing(_ id: String, before: [TextNote]? = nil) {
        guard var note = notes.first(where: { $0.id == id }) else { return }
        if editingID != nil, editingID != id { endEditing() }
        editBefore = before ?? notes
        // しまってある付箋は、打つ前に広げる（取り消したら、しまった形に戻る）。
        if note.isFolded, let index = notes.firstIndex(where: { $0.id == id }) {
            notes[index].setFolded(false)
            note = notes[index]
        }
        editingID = id
        selectedID = id
        let field = editor ?? makeEditor()
        field.isHidden = false
        styleEditor(for: note)
        field.text = note.text
        layoutNotes()
        field.becomeFirstResponder()
        onSelect?()
    }

    /// 打ち終える（変わっていれば知らせる）。
    func endEditing() {
        guard editingID != nil else { return }
        if editor?.isFirstResponder == true {
            editor?.resignFirstResponder()  // textViewDidEndEditing から commitEditing が呼ばれる
        } else {
            commitEditing()
        }
    }

    var isEditing: Bool { editingID != nil }

    private func cancelEditing() {
        guard editingID != nil else { return }
        if let before = editBefore { notes = before }
        editingID = nil
        editBefore = nil
        editor?.delegate = nil
        editor?.resignFirstResponder()
        editor?.delegate = self
        editor?.isHidden = true
        syncViews()
        layoutNotes()
    }

    private func commitEditing() {
        guard let id = editingID else { return }
        let before = editBefore ?? notes
        editingID = nil
        editBefore = nil
        let text = editor?.text ?? ""
        editor?.isHidden = true
        if let index = notes.firstIndex(where: { $0.id == id }) {
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                notes.remove(at: index)
                if selectedID == id { selectedID = nil }
            } else {
                var note = notes[index]
                // 打っている間に notes の文字も直しているので、打ち始める前の文字と比べる。
                let original = before.first(where: { $0.id == id })?.text
                note.text = text
                if original != text {
                    note.editedAt = Int(Date().timeIntervalSince1970 * 1000)
                }
                notes[index] = TextNoteDrawing.fitted(note)
            }
        }
        syncViews()
        layoutNotes()
        if notes != before { onChange?(before) }
    }

    private func makeEditor() -> UITextView {
        let field = UITextView()
        field.backgroundColor = UIColor.white.withAlphaComponent(0.85)
        field.isScrollEnabled = false
        field.textContainer.lineFragmentPadding = 0
        field.autocorrectionType = .default
        field.layer.borderColor = UIColor.systemBlue.cgColor
        field.layer.borderWidth = 1.5
        field.layer.cornerRadius = 4
        field.accessibilityIdentifier = "textNoteEditor"
        field.delegate = self
        addSubview(field)
        editor = field
        return field
    }

    private func styleEditor(for note: TextNote) {
        guard let field = editor else { return }
        let k = max(scale, 0.01)
        let pad = CGFloat(TextNoteGeometry.padding(fontSize: note.fontSize)) * k
        field.textContainerInset = UIEdgeInsets(top: pad, left: pad, bottom: pad, right: pad)
        let attributes = TextNoteDrawing.attributes(for: note, scale: k)
        field.typingAttributes = attributes
        if !field.text.isEmpty {
            let selection = field.selectedRange
            field.attributedText = NSAttributedString(string: field.text, attributes: attributes)
            field.selectedRange = selection
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        guard let id = editingID, let index = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[index].text = textView.text
        notes[index] = TextNoteDrawing.fitted(notes[index])
        layoutNotes()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        commitEditing()
    }

    // MARK: 動かす・幅を変える（指）

    /// 点（この層の pt）からドラッグを始めたら、選んでいる箱をどう動かすか（nil なら動かさない）。
    func dragMode(at point: CGPoint) -> DragMode? {
        guard editingID == nil, let note = selectedNote, scale > 0, note.rotation == 0 else { return nil }
        let r = viewRect(note.rect)
        let handleCenter = CGPoint(x: r.maxX, y: r.midY)
        if hypot(point.x - handleCenter.x, point.y - handleCenter.y) <= Self.handleGrabRadius { return .resizeWidth }
        return r.contains(point) ? .move : nil
    }

    func beginDrag(at point: CGPoint) -> Bool {
        guard let mode = dragMode(at: point), let note = selectedNote else { return false }
        drag = (note.id, mode, notes, note.rect)
        return true
    }

    /// translation は始めた所からの移動（pt）。
    func updateDrag(translation t: CGPoint) {
        guard let drag, scale > 0, let index = notes.firstIndex(where: { $0.id == drag.id }) else { return }
        let dx = t.x / scale, dy = t.y / scale
        var note = notes[index]
        switch drag.mode {
        case .move:
            note.rect = drag.start.offsetBy(dx: dx, dy: dy)
        case .resizeWidth:
            note.rect = TextNoteGeometry.resizedWidth(drag.start, by: dx, fontSize: note.fontSize)
            note = TextNoteDrawing.fitted(note)
        }
        notes[index] = note
        layoutNotes()
    }

    func endDrag(cancelled: Bool) {
        guard let drag else { return }
        self.drag = nil
        if cancelled {
            notes = drag.before
            layoutNotes()
        } else if notes != drag.before {
            onChange?(drag.before)
        }
    }

    var isDragging: Bool { drag != nil }

    // MARK: 配置

    func viewRect(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
    }

    /// 箱の見えている枠（この層の pt）。確かめ用。
    func displayedRect(id: String) -> CGRect? {
        boxViews[id]?.frame
    }

    private func syncViews() {
        let ids = Set(notes.map(\.id))
        for (id, view) in boxViews where !ids.contains(id) {
            view.removeFromSuperview()
            boxViews[id] = nil
        }
        for note in notes {
            if let view = boxViews[note.id] {
                view.note = note
            } else {
                let view = TextNoteBoxView(note: note)
                insertSubview(view, belowSubview: selectionFrame)
                boxViews[note.id] = view
            }
        }
        // 配列の順（後ろほど前面）に並べ直す。
        for note in notes {
            if let view = boxViews[note.id] { insertSubview(view, belowSubview: selectionFrame) }
        }
    }

    private func layoutNotes() {
        guard scale > 0 else { return }
        for note in notes {
            guard let view = boxViews[note.id] else { continue }
            view.note = note
            view.scale = scale
            let r = viewRect(note.rect)
            view.transform = .identity
            view.bounds = CGRect(origin: .zero, size: r.size)
            view.center = CGPoint(x: r.midX, y: r.midY)
            view.transform = CGAffineTransform(rotationAngle: CGFloat(note.rotation) * .pi / 180)
            view.isHidden = note.id == editingID
        }

        if let id = editingID, let note = notes.first(where: { $0.id == id }), let field = editor {
            let r = viewRect(note.rect)
            field.transform = .identity
            field.frame = r
            field.transform = CGAffineTransform(rotationAngle: CGFloat(note.rotation) * .pi / 180)
            if field.textContainerInset.top != CGFloat(TextNoteGeometry.padding(fontSize: note.fontSize)) * scale {
                styleEditor(for: note)
            }
            bringSubviewToFront(field)
        }

        if editingID == nil, let note = selectedNote {
            let r = viewRect(note.rect)
            selectionFrame.transform = .identity
            selectionFrame.frame = r.insetBy(dx: -3, dy: -3)
            selectionFrame.transform = CGAffineTransform(rotationAngle: CGFloat(note.rotation) * .pi / 180)
            selectionFrame.isHidden = false
            handle.frame = CGRect(x: r.maxX - 4, y: r.midY - 12, width: 8, height: 24)
            handle.isHidden = note.rotation != 0
            bringSubviewToFront(selectionFrame)
            bringSubviewToFront(handle)
        } else {
            selectionFrame.isHidden = true
            handle.isHidden = true
        }
    }
}
