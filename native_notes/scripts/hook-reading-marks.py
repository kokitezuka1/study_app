#!/usr/bin/env python3
"""長文の「わからない」の印（Reading/ReadingMark*.swift）を、長文の画面につなぐ。1回だけ動かす。

長文の画面（ab1ac27 で足した NotesApp/Reading/PassagePaperView.swift など）はまだ GitHub に無いので、
差分ではなく、目印の行を探して書き足す形にした。目印が1つでも合わなければ、何も書かずに止まる。

    cd native_notes && python3 scripts/hook-reading-marks.py          # 書く
    cd native_notes && python3 scripts/hook-reading-marks.py --check  # 合うかだけ見る

つないだら、このファイルは消してよい。
"""
import sys

EDITS = {
    "NotesApp/Agenda/AgendaHub.swift": [
        ("    lazy var problemBox = ProblemBoxService(hub: self)\n",
         "    lazy var problemBox = ProblemBoxService(hub: self)\n"
         "    /// 長文の「わからない」の印。\n"
         "    lazy var readingMarks = ReadingMarkSync(service: assignments)\n"),
        ("        goals.remote = remote\n",
         "        goals.remote = remote\n"
         "        // つながっていない間に付けた長文の印を送る。\n"
         "        Task { [readingMarks] in await readingMarks.sendAll() }\n"),
    ],
    "NotesApp/Agenda/AssignmentsViewController.swift": [
        ("        let service = hub.assignments\n        let send: @MainActor ([String: String]) async throws -> Void = { answers in\n",
         "        let service = hub.assignments\n        let marks = hub.readingMarks\n"
         "        let send: @MainActor ([String: String]) async throws -> Void = { answers in\n"),
        ("            let latest = service.assignment(id: a.assignmentId) ?? a\n"
         "            _ = try await service.submitTyped(latest, answers: answers)\n",
         "            // 印を送っている途中の中身が答えを上書きしないよう、同じ列に並べて提出する。\n"
         "            try await marks.submit(a.assignmentId, fallback: a, answers: answers)\n"),
        ("passages: a.readingPassages, submitted: !a.todo, answers: a.typedAnswers,\n",
         "passages: a.readingPassages, submitted: !a.todo, answers: a.typedAnswers,\n"
         "            marks: ReadingMarkBook(sync: marks, assignmentID: a.assignmentId),\n"),
    ],
    "NotesApp/Reading/ReadingPracticeViewController.swift": [
        ("    private(set) var papers: [PassagePaperView] = []\n",
         "    private(set) var papers: [PassagePaperView] = []\n"
         "    /// 「わからない」の印（ReadingMarking.swift）。\n"
         "    private var marks: ReadingMarkBook?\n"
         "    private var marking: ReadingMarking?\n"),
        ("    private enum Tool: CaseIterable { case black, red, marker, eraser }\n",
         "    private enum Tool: CaseIterable { case black, red, marker, eraser, unknown }\n"),
        ("submitted: Bool, answers: [String: String] = [:],\n",
         "submitted: Bool, answers: [String: String] = [:],\n         marks: ReadingMarkBook? = nil,\n"),
        ("        self.submit = submit\n        super.init(nibName: nil, bundle: nil)\n",
         "        self.submit = submit\n        self.marks = marks\n        super.init(nibName: nil, bundle: nil)\n"),
        ("    private func buildContent() {\n",
         "    private func buildContent() {\n"
         "        marking = marks.map { ReadingMarking(book: $0, host: self, scroll: textScroll) }\n"),
        ("            textStack.addArrangedSubview(paper)\n",
         "            textStack.addArrangedSubview(paper)\n"
         "            if let marking { textStack.addArrangedSubview(marking.attach(to: paper, no: passage.no, body: passage.body)) }\n"),
        ("        papers.forEach { $0.saveNow() }\n",
         "        papers.forEach { $0.saveNow() }\n        marking?.sendNow()\n"),
        ("            .flexibleSpace(), undo, .flexibleSpace(), fingerItem,\n        ]\n",
         "            .flexibleSpace(), undo, .flexibleSpace(), fingerItem,\n        ]\n"
         "        if marks != nil { toolbarItems?.insert(item(.unknown, \"わからない\", \"questionmark.bubble\", .systemBlue), at: 0) }\n"),
        ("        fingerItem.isSelected = fingerWrites\n",
         "        fingerItem.isSelected = fingerWrites\n"
         "        marking?.setActive(tool == .unknown && (!onPhone || fingerWrites), finger: fingerWrites)\n"),
        ("            case .eraser: paper.canvas.tool = PKEraserTool(.vector)\n",
         "            case .eraser: paper.canvas.tool = PKEraserTool(.vector)\n"
         "            case .unknown: break\n"),
    ],
    "NotesApp/Reading/PassagePaperView.swift": [
        ("    func rect(of range: NSRange) -> CGRect? { textView.rect(of: range) }\n",
         "    func rect(of range: NSRange) -> CGRect? { textView.rect(of: range) }\n\n"
         "    // 印（ReadingMarking.swift）のため。どれもこの紙の座標。\n"
         "    func bodyIndex(at point: CGPoint, near: Bool = false) -> Int? { textView.bodyIndex(at: point, near: near) }\n"
         "    func lineRects(of range: NSRange) -> [CGRect] { textView.lineRects(of: range) }\n"
         "    var lineStep: CGFloat { textView.lineStep }\n"),
        ("    override func draw(_ rect: CGRect) {\n        guard let context = UIGraphicsGetCurrentContext(), scale > 0 else { return }\n",
         '''    private var bodyFont: UIFont? {
        bodyStart < storage.length ? storage.attribute(.font, at: bodyStart, effectiveRange: nil) as? UIFont : nil
    }

    private var bodyLineSpacing: CGFloat {
        guard bodyStart < storage.length else { return 0 }
        return (storage.attribute(.paragraphStyle, at: bodyStart, effectiveRange: nil) as? NSParagraphStyle)?.lineSpacing ?? 0
    }

    /// 本文の1行の高さ（行の間の空きを含む）。
    var lineStep: CGFloat { ((bodyFont?.lineHeight ?? 0) + bodyLineSpacing) * scale }

    /// その場所の文字（本文の中の位置）。行の間は近いほうの行とみなす。
    /// - Parameter near: 文字から離れた余白では nil にする（タップの時）。
    func bodyIndex(at point: CGPoint, near: Bool) -> Int? {
        guard scale > 0, bodyStart < storage.length else { return nil }
        // 行の空きは字の下に付くので、半分だけ下へずらして「字の上下に半分ずつ」にする。
        let p = CGPoint(x: point.x / scale - inset, y: point.y / scale - inset + bodyLineSpacing / 2)
        let glyph = manager.glyphIndex(for: p, in: container)
        if near, !manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).insetBy(dx: -10, dy: -6).contains(p) { return nil }
        let index = manager.characterIndexForGlyph(at: glyph) - bodyStart
        return index >= 0 ? index : nil
    }

    /// 範囲の、行ごとの四角（行の間の空きは含まない）。
    func lineRects(of range: NSRange) -> [CGRect] {
        guard let range = shifted(range), range.length > 0 else { return [] }
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let height = bodyFont?.lineHeight ?? .greatestFiniteMagnitude
        var out: [CGRect] = []
        manager.enumerateLineFragments(forGlyphRange: glyphs) { _, _, container, line, _ in
            let part = NSIntersectionRange(line, glyphs)
            guard part.length > 0 else { return }
            let r = self.manager.boundingRect(forGlyphRange: part, in: container)
            out.append(CGRect(x: (r.minX + self.inset) * self.scale, y: (r.minY + self.inset) * self.scale,
                              width: r.width * self.scale, height: min(r.height, height) * self.scale))
        }
        return out
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), scale > 0 else { return }
'''),
    ],
}


def main():
    done, problems = {}, []
    for path, pairs in EDITS.items():
        try:
            text = open(path, encoding="utf-8").read()
        except FileNotFoundError:
            problems.append(f"{path}: ファイルがありません")
            continue
        for old, new in pairs:
            if text.count(old) != 1:
                problems.append(f"{path}: 目印が{text.count(old)}か所\n    {old.strip().splitlines()[0]}")
                continue
            text = text.replace(old, new)
        done[path] = text
    if problems:
        print("合わない所があるので、何も書いていません:\n" + "\n".join(problems))
        return 1
    if "--check" in sys.argv:
        print("全部合います")
        return 0
    for path, text in done.items():
        open(path, "w", encoding="utf-8").write(text)
    print("つなぎました: " + ", ".join(done))
    return 0


sys.exit(main())
