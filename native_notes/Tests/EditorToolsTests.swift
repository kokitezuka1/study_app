import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// エディタの道具（EditorTools/）の決まり: 図形の幾何、ショートカットの文字、レーザーの消え方、指のタップ、
/// コピー＆貼り付け、あとで質問、ページの回転。画面を出さずに確かめる。
@MainActor
final class EditorToolsTests: XCTestCase {
    private let pageSize = CGSize(width: 1000, height: 1400)

    private func stroke(_ points: [CGPoint], id: String = "s", shape: String? = nil) -> Stroke {
        Stroke(id: id, color: 0xFF00_0000, width: 4, isMarker: false, points: points, pressures: nil, shape: shape)
    }

    private func page(strokes: [Stroke] = [], images: [ImageNote] = [], texts: [TextNote] = [], stickers: [MarkerSticker] = []) -> StudyPage {
        var page = StudyPage(id: "p", imageKey: "", imageWidth: Double(pageSize.width), imageHeight: Double(pageSize.height))
        page.strokes = strokes
        page.imageNotes = images
        page.textNotes = texts
        page.stickers = stickers
        return page
    }

    private func assertPoint(_ a: CGPoint, _ b: CGPoint, accuracy: CGFloat = 0.001, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, file: file, line: line)
    }

    // MARK: レーザーの消え方

    func testLaserStaysThenFades() {
        XCTAssertEqual(LaserFade.opacity(elapsed: 0), 1)
        XCTAssertEqual(LaserFade.opacity(elapsed: LaserFade.hold), 1)
        XCTAssertEqual(LaserFade.opacity(elapsed: LaserFade.hold + LaserFade.fade / 2), 0.5, accuracy: 1e-9)
        XCTAssertEqual(LaserFade.opacity(elapsed: LaserFade.hold + LaserFade.fade), 0, accuracy: 1e-9)
        XCTAssertEqual(LaserFade.opacity(elapsed: 10), 0)
        XCTAssertFalse(LaserFade.isGone(elapsed: LaserFade.hold + LaserFade.fade - 0.01))
        XCTAssertTrue(LaserFade.isGone(elapsed: LaserFade.hold + LaserFade.fade))
    }

    func testLaserWidthFollowsPageWidthWithAMinimum() {
        XCTAssertEqual(LaserFade.width(pageWidthInPoints: 1000), 6, accuracy: 1e-9)
        XCTAssertEqual(LaserFade.width(pageWidthInPoints: 100), 3)
    }

    // MARK: 1文字のショートカット

    func testShortcutLettersMatchTheOldApp() {
        XCTAssertEqual(EditorShortcut.forInput("p"), .pen1)
        XCTAssertEqual(EditorShortcut.forInput("P"), .pen1)
        XCTAssertEqual(EditorShortcut.forInput("2"), .pen2)
        XCTAssertEqual(EditorShortcut.forInput("e"), .eraser)
        XCTAssertEqual(EditorShortcut.forInput("v"), .lasso)
        XCTAssertEqual(EditorShortcut.forInput("s"), .shape)
        XCTAssertEqual(EditorShortcut.forInput("t"), .text)
        XCTAssertEqual(EditorShortcut.forInput("r"), .ruler)
        XCTAssertEqual(EditorShortcut.forInput("i"), .photo)
        XCTAssertEqual(EditorShortcut.forInput("m"), .marker)
        XCTAssertEqual(EditorShortcut.forInput("q"), .question)
        XCTAssertEqual(EditorShortcut.forInput("l"), .laser)
        // 外したペンのキー（蛍光ペンの H）は何もしない。
        XCTAssertNil(EditorShortcut.forInput("h"))
        XCTAssertNil(EditorShortcut.forInput("x"))
    }

    func testEveryShortcutKeyMapsBackToItself() {
        for shortcut in EditorShortcut.allCases {
            XCTAssertEqual(EditorShortcut.forInput(shortcut.input), shortcut)
            XCTAssertFalse(shortcut.title.isEmpty)
        }
        XCTAssertEqual(Set(EditorShortcut.allCases.map(\.input)).count, EditorShortcut.allCases.count)
    }

    // MARK: 指のタップ

    func testFingerTapsUndoAndRedo() {
        XCTAssertEqual(FingerTapPolicy.steps(fingers: 2, undoEnabled: true, redoEnabled: true, sincePencil: nil,
                                             editingText: false, strokeAddedDuringTap: false), [.undo])
        XCTAssertEqual(FingerTapPolicy.steps(fingers: 3, undoEnabled: true, redoEnabled: true, sincePencil: 5,
                                             editingText: false, strokeAddedDuringTap: false), [.redo])
        XCTAssertEqual(FingerTapPolicy.steps(fingers: 4, undoEnabled: true, redoEnabled: true, sincePencil: nil,
                                             editingText: false, strokeAddedDuringTap: false), [])
    }

    func testFingerTapsAreIgnoredRightAfterPencilWhileTypingOrWhenOff() {
        XCTAssertEqual(FingerTapPolicy.steps(fingers: 2, undoEnabled: true, redoEnabled: true, sincePencil: 0.3,
                                             editingText: false, strokeAddedDuringTap: false), [])
        XCTAssertEqual(FingerTapPolicy.steps(fingers: 2, undoEnabled: true, redoEnabled: true, sincePencil: nil,
                                             editingText: true, strokeAddedDuringTap: false), [])
        XCTAssertEqual(FingerTapPolicy.steps(fingers: 2, undoEnabled: false, redoEnabled: true, sincePencil: nil,
                                             editingText: false, strokeAddedDuringTap: false), [])
        XCTAssertEqual(FingerTapPolicy.steps(fingers: 3, undoEnabled: true, redoEnabled: false, sincePencil: nil,
                                             editingText: false, strokeAddedDuringTap: false), [])
    }

    func testFingerTapThatDrewADotRemovesItFirst() {
        XCTAssertEqual(FingerTapPolicy.steps(fingers: 2, undoEnabled: true, redoEnabled: true, sincePencil: nil,
                                             editingText: false, strokeAddedDuringTap: true), [.undo, .undo])
        XCTAssertEqual(FingerTapPolicy.steps(fingers: 3, undoEnabled: true, redoEnabled: true, sincePencil: nil,
                                             editingText: false, strokeAddedDuringTap: true), [.undo])
    }

    func testFingerTapSettingsDefaultOnAndRemembered() throws {
        let suite = "EditorToolsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(FingerTapSettings.undoEnabled(defaults))
        XCTAssertTrue(FingerTapSettings.redoEnabled(defaults))
        FingerTapSettings.setRedo(false, defaults)
        XCTAssertFalse(FingerTapSettings.redoEnabled(defaults))
        XCTAssertTrue(FingerTapSettings.undoEnabled(defaults))
    }

    // MARK: 図形の道具

    func testShapeStrokeKeepsTheOldAppShape() throws {
        let s = try XCTUnwrap(ShapeToolGeometry.stroke(kind: .rectangle, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 200),
                                                       color: 0xFF11_2233, width: 3, isMarker: false, inkKind: nil, pageWidth: 1000))
        XCTAssertEqual(s.shape, "rectangle")
        XCTAssertEqual(s.points, [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200)])
        XCTAssertEqual(s.color, 0xFF11_2233)
        XCTAssertNil(s.pressures)
        // 輪郭は四角の4つの角（閉じている）。
        let outline = StrokeShapeGeometry.polyline(s, imageWidth: 1000)
        XCTAssertTrue(outline.closed)
        XCTAssertEqual(outline.points.count, 4)
    }

    func testTooShortDragMakesNoShape() {
        XCTAssertNil(ShapeToolGeometry.stroke(kind: .line, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 15, y: 12),
                                              color: 0, width: 2, isMarker: false, inkKind: nil, pageWidth: 1000))
        XCTAssertNotNil(ShapeToolGeometry.stroke(kind: .line, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 25, y: 12),
                                                 color: 0, width: 2, isMarker: false, inkKind: nil, pageWidth: 1000))
    }

    func testEveryShapeKindIsAKnownStrokeShape() {
        for kind in ShapeToolKind.allCases {
            XCTAssertEqual(StrokeShapeKind(rawValue: kind.rawValue), kind.shapeKind)
            XCTAssertFalse(kind.label.isEmpty)
        }
        XCTAssertTrue(ShapeToolKind.line.isSegment)
        XCTAssertTrue(ShapeToolKind.arrow.isSegment)
        XCTAssertFalse(ShapeToolKind.ellipse.isSegment)
    }

    func testShapeHandlesAndGrab() {
        let rect = ShapeEditGeometry(kind: .rectangle, start: CGPoint(x: 300, y: 200), end: CGPoint(x: 100, y: 100))
        XCTAssertEqual(rect.rect, CGRect(x: 100, y: 100, width: 200, height: 100))
        XCTAssertEqual(rect.handles, [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 200), CGPoint(x: 100, y: 200)])
        XCTAssertEqual(rect.moveHandle(offset: 20), CGPoint(x: 200, y: 80))
        XCTAssertEqual(rect.grab(at: CGPoint(x: 302, y: 198), radius: 10, moveOffset: 20), .handle(2))
        XCTAssertEqual(rect.grab(at: CGPoint(x: 200, y: 82), radius: 10, moveOffset: 20), .move)
        XCTAssertNil(rect.grab(at: CGPoint(x: 200, y: 150), radius: 10, moveOffset: 20))

        let line = ShapeEditGeometry(kind: .arrow, start: CGPoint(x: 10, y: 10), end: CGPoint(x: 90, y: 50))
        XCTAssertEqual(line.handles, [CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 50)])
    }

    func testDraggingACornerKeepsTheOppositeCorner() {
        let rect = ShapeEditGeometry(kind: .ellipse, start: CGPoint(x: 100, y: 100), end: CGPoint(x: 300, y: 200))
        let moved = rect.dragged(.handle(2), by: CGPoint(x: 50, y: 40), pageSize: pageSize)
        XCTAssertEqual(moved.rect, CGRect(x: 100, y: 100, width: 250, height: 140))
        // 角を反対側へ越えても、反対の角は止まったまま。
        let flipped = rect.dragged(.handle(0), by: CGPoint(x: 300, y: 0), pageSize: pageSize)
        XCTAssertEqual(flipped.rect, CGRect(x: 300, y: 100, width: 100, height: 100))
    }

    func testDraggingASegmentEndMovesOnlyThatEnd() {
        let line = ShapeEditGeometry(kind: .line, start: CGPoint(x: 10, y: 10), end: CGPoint(x: 90, y: 50))
        let moved = line.dragged(.handle(1), by: CGPoint(x: 10, y: -20), pageSize: pageSize)
        XCTAssertEqual(moved.start, CGPoint(x: 10, y: 10))
        XCTAssertEqual(moved.end, CGPoint(x: 100, y: 30))
        // ページの外へは出ない。
        let clamped = line.dragged(.handle(0), by: CGPoint(x: -100, y: -100), pageSize: pageSize)
        XCTAssertEqual(clamped.start, .zero)
    }

    func testMovingAShapeStaysOnThePage() {
        let rect = ShapeEditGeometry(kind: .rectangle, start: CGPoint(x: 100, y: 100), end: CGPoint(x: 300, y: 200))
        let moved = rect.dragged(.move, by: CGPoint(x: 50, y: 25), pageSize: pageSize)
        XCTAssertEqual(moved.rect, CGRect(x: 150, y: 125, width: 200, height: 100))
        let pushed = rect.dragged(.move, by: CGPoint(x: 5000, y: -5000), pageSize: pageSize)
        XCTAssertEqual(pushed.rect, CGRect(x: 800, y: 0, width: 200, height: 100))
    }

    func testEditedShapeKeepsInkAndUsesNewPoints() {
        let base = Stroke(id: "a", color: 0xFFFF_0000, width: 5, isMarker: true, points: [.zero, CGPoint(x: 1, y: 1)],
                          pressures: [0.5, 0.5], shape: "line", kind: "pencil")
        let geometry = ShapeEditGeometry(kind: .axes, start: CGPoint(x: 10, y: 20), end: CGPoint(x: 30, y: 40))
        let s = geometry.stroke(like: base)
        XCTAssertEqual(s.points, [CGPoint(x: 10, y: 20), CGPoint(x: 30, y: 40)])
        XCTAssertEqual(s.shape, "axes")
        XCTAssertEqual(s.color, 0xFFFF_0000)
        XCTAssertEqual(s.kind, "pencil")
        XCTAssertTrue(s.isMarker)
        XCTAssertNil(s.pressures)
    }

    // MARK: コピー＆貼り付け

    func testLassoPicksStrokesWithAnyPointInsideAndBoxesByCenter() {
        let inside = stroke([CGPoint(x: 150, y: 150), CGPoint(x: 400, y: 400)], id: "in")
        let outside = stroke([CGPoint(x: 500, y: 500), CGPoint(x: 600, y: 600)], id: "out")
        let image = ImageNote(id: "img", rect: CGRect(x: 120, y: 120, width: 100, height: 100), imageKey: "a.png")
        let farImage = ImageNote(id: "far", rect: CGRect(x: 180, y: 180, width: 400, height: 400), imageKey: "b.png")
        let text = TextNote(id: "t", rect: CGRect(x: 110, y: 250, width: 60, height: 20), text: "x", color: 0, fontSize: 20)
        let p = page(strokes: [inside, outside], images: [image, farImage], texts: [text])
        let square = [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 300), CGPoint(x: 100, y: 300)]
        let picked = NoteClipboard.select(in: p, polygon: square)
        XCTAssertEqual(picked.strokeIndices, [0])
        XCTAssertEqual(picked.imageIDs, ["img"])
        XCTAssertEqual(picked.textIDs, ["t"])
        XCTAssertTrue(NoteClipboard.select(in: p, polygon: Array(square.prefix(2))).isEmpty)
    }

    func testCopiedContentBoundsIncludeStrokeWidth() {
        let p = page(strokes: [stroke([CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 150)])])
        let content = NoteClipboard.content(of: NoteSelection(strokeIndices: [0]), in: p)
        XCTAssertEqual(content.bounds, CGRect(x: 98, y: 98, width: 104, height: 54))
        XCTAssertEqual(content.count, 1)
    }

    func testPasteRenewsIDsAndShiftsEachTime() {
        var ids = 0
        let makeID = { () -> String in
            ids += 1
            return "new\(ids)"
        }
        let p = page(strokes: [stroke([CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 200)], id: "old")])
        let content = NoteClipboard.content(of: NoteSelection(strokeIndices: [0]), in: p)
        let first = NoteClipboard.placed(content, pageSize: pageSize, center: nil, step: 0, makeID: makeID)
        let second = NoteClipboard.placed(content, pageSize: pageSize, center: nil, step: 1, makeID: makeID)
        XCTAssertEqual(first.strokes.map(\.id), ["new1"])
        XCTAssertEqual(second.strokes.map(\.id), ["new2"])
        // 元の位置から、ページの幅の 2.5% ずつずれる。
        assertPoint(first.strokes[0].points[0], CGPoint(x: 125, y: 125))
        assertPoint(second.strokes[0].points[0], CGPoint(x: 150, y: 150))
        XCTAssertEqual(first.strokes[0].width, 4, accuracy: 1e-9)
    }

    func testPasteAtACenterStaysOnThePageAndShrinksBigContent() {
        let big = stroke([CGPoint(x: 0, y: 0), CGPoint(x: 2000, y: 100)])
        let content = NoteClipboard.content(of: NoteSelection(strokeIndices: [0]), in: page(strokes: [big]))
        let placed = NoteClipboard.placed(content, pageSize: pageSize, center: CGPoint(x: 990, y: 1390), step: 0)
        XCTAssertLessThanOrEqual(placed.bounds.width, pageSize.width * 0.9 + 0.001)
        XCTAssertGreaterThanOrEqual(placed.bounds.minX, -0.001)
        XCTAssertLessThanOrEqual(placed.bounds.maxX, pageSize.width + 0.001)
        XCTAssertLessThanOrEqual(placed.bounds.maxY, pageSize.height + 0.001)
        XCTAssertLessThan(placed.strokes[0].width, big.width)
    }

    func testPastedStickerLosesReviewRecord() {
        var sticker = MarkerSticker.band(points: [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100)], width: 20, color: 0xFFD4_A84B, id: "st")
        sticker.extra["ok"] = .number(5)
        let p = page(stickers: [sticker])
        let content = NoteClipboard.content(of: NoteSelection(stickerIDs: ["st"]), in: p)
        let placed = NoteClipboard.placed(content, pageSize: pageSize, center: nil, step: 0)
        XCTAssertEqual(placed.stickers.count, 1)
        XCTAssertNotEqual(placed.stickers[0].id, "st")
        XCTAssertEqual(placed.stickers[0].extra["ok"], .number(0))
        XCTAssertEqual(placed.stickers[0].mask, sticker.mask)
    }

    func testRemovingTakesOutOnlyTheSelection() {
        let a = stroke([CGPoint(x: 1, y: 1)], id: "a")
        let b = stroke([CGPoint(x: 2, y: 2)], id: "b")
        let image = ImageNote(id: "img", rect: .zero, imageKey: "k.png")
        let p = page(strokes: [a, b], images: [image])
        let left = NoteClipboard.removing(NoteSelection(strokeIndices: [0], imageIDs: ["img"]), from: p)
        XCTAssertEqual(left.strokes.map(\.id), ["b"])
        XCTAssertTrue(left.imageNotes.isEmpty)
    }

    func testClipboardContentRoundTripsAsJSON() throws {
        let text = TextNote(id: "t", rect: CGRect(x: 1, y: 2, width: 3, height: 4), text: "こんにちは", color: 0xFF00_0000, fontSize: 18)
        var content = NoteClipboardContent()
        content.strokes = [stroke([CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)], shape: "arrow")]
        content.texts = [text]
        content.bounds = CGRect(x: 1, y: 2, width: 3, height: 4)
        let data = try XCTUnwrap(NoteClipboard.encode(content))
        XCTAssertEqual(NoteClipboard.decode(data), content)
    }

    func testImageRectForCopyHasPaddingInsideThePage() {
        let rect = EditorToolsController.imageRect(for: CGRect(x: 0, y: 100, width: 50, height: 50), pageSize: pageSize)
        XCTAssertEqual(rect, CGRect(x: 0, y: 90, width: 60, height: 70))
    }

    // MARK: あとで質問

    func testQuestionMarkerKeepsTheOldAppJSON() throws {
        let created = Date(timeIntervalSince1970: 1_765_000_000)
        let marker = QuestionMarker(id: "q1", rect: CGRect(x: 10.123, y: 20, width: 30, height: 40), question: "なぜ？",
                                    resolved: true, createdAt: created)
        guard case .object(let o) = marker.json else { return XCTFail("object になっていない") }
        XCTAssertEqual(o["rect"], .array([.number(10.12), .number(20), .number(30), .number(40)]))
        XCTAssertEqual(o["q"], .string("なぜ？"))
        XCTAssertEqual(o["resolved"], .bool(true))
        let back = try XCTUnwrap(QuestionMarker(json: marker.json))
        XCTAssertEqual(back.id, "q1")
        XCTAssertEqual(back.question, "なぜ？")
        XCTAssertTrue(back.resolved)
        XCTAssertEqual(back.createdAt.timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertNil(QuestionMarker(json: .object(["id": .string("x")])))
    }

    func testPageQuestionMarkersLiveInExtra() {
        var p = page()
        XCTAssertTrue(p.questionMarkers.isEmpty)
        p.questionMarkers = [QuestionMarker(id: "a", rect: CGRect(x: 0, y: 0, width: 10, height: 10))]
        XCTAssertEqual(p.questionMarkers.map(\.id), ["a"])
        guard case .array(let items)? = p.extra["questions"] else { return XCTFail("questions が無い") }
        XCTAssertEqual(items.count, 1)
    }

    func testQuestionRectFromATapOrADrag() {
        let dragged = QuestionMarkerGeometry.rect(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 100, y: 200), pageSize: pageSize)
        XCTAssertEqual(dragged, CGRect(x: 100, y: 200, width: 200, height: 100))
        // タップ（小さい）は、そこを中心にした既定の大きさ。
        let tapped = QuestionMarkerGeometry.rect(from: CGPoint(x: 500, y: 500), to: CGPoint(x: 502, y: 501), pageSize: pageSize)
        XCTAssertEqual(tapped.width, 200, accuracy: 1e-9)
        XCTAssertEqual(tapped.height, 60, accuracy: 1e-9)
        XCTAssertEqual(tapped.midX, 502, accuracy: 1e-9)
        // ページの端では、中に寄せる。
        let corner = QuestionMarkerGeometry.rect(from: CGPoint(x: 1, y: 1), to: CGPoint(x: 1, y: 1), pageSize: pageSize)
        XCTAssertEqual(corner.origin, .zero)
    }

    func testMarkerHitIncludesTheBadge() {
        let marker = QuestionMarker(id: "a", rect: CGRect(x: 100, y: 100, width: 100, height: 50))
        XCTAssertEqual(QuestionMarkerGeometry.marker(at: CGPoint(x: 150, y: 120), in: [marker], badgeRadius: 10)?.id, "a")
        XCTAssertEqual(QuestionMarkerGeometry.marker(at: CGPoint(x: 205, y: 95), in: [marker], badgeRadius: 10)?.id, "a")
        XCTAssertNil(QuestionMarkerGeometry.marker(at: CGPoint(x: 300, y: 300), in: [marker], badgeRadius: 10))
    }

    func testQuestionMarkerRecordsAClassQuestionWithTheSameID() throws {
        let suite = "EditorToolsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ClassQuestionStore(defaults: defaults)
        let marker = QuestionMarker(id: "m1", rect: .zero)
        let first = store.record(id: marker.id, text: marker.classQuestionText(pageIndex: 2), subject: "数学", noteID: "n", page: 2)
        XCTAssertEqual(first.text, "（ページ 3 の質問）")
        XCTAssertEqual(store.open.map(\.id), ["m1"])
        let date = first.date
        store.record(id: "m1", text: "加法定理", noteID: "n", page: 2, resolved: true)
        XCTAssertEqual(store.byID("m1")?.text, "加法定理")
        XCTAssertEqual(store.byID("m1")?.date, date)
        XCTAssertTrue(store.open.isEmpty)
    }

    // MARK: ページの回転

    func testRotatingTurnsEverythingClockwise() {
        var p = page(strokes: [stroke([CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 50)])],
                     texts: [TextNote(id: "t", rect: CGRect(x: 100, y: 100, width: 200, height: 50), text: "a", color: 0, fontSize: 20)])
        p.imageKey = "old.jpg"
        p.extra["originalImageKey"] = .string("orig.jpg")
        p.questionMarkers = [QuestionMarker(id: "q", rect: CGRect(x: 0, y: 0, width: 100, height: 40))]
        let turned = PageRotation.rotatedClockwise(p, newImageKey: "new.jpg")
        XCTAssertEqual(turned.imageWidth, 1400)
        XCTAssertEqual(turned.imageHeight, 1000)
        XCTAssertEqual(turned.imageKey, "new.jpg")
        XCTAssertNil(turned.extra["originalImageKey"])
        // 左上は右上へ。
        assertPoint(turned.strokes[0].points[0], CGPoint(x: 1400, y: 0))
        assertPoint(turned.strokes[0].points[1], CGPoint(x: 1350, y: 100))
        // テキストは箱ごと回る（中心が回り、向きが 90° 増える）。
        XCTAssertEqual(turned.textNotes[0].rotation, 90)
        assertPoint(CGPoint(x: turned.textNotes[0].rect.midX, y: turned.textNotes[0].rect.midY), CGPoint(x: 1275, y: 200))
        XCTAssertEqual(turned.questionMarkers[0].rect, CGRect(x: 1360, y: 0, width: 40, height: 100))
        // 4回回すと元に戻る。
        var back = turned
        for _ in 0..<3 { back = PageRotation.rotatedClockwise(back, newImageKey: nil) }
        XCTAssertEqual(back.imageWidth, p.imageWidth)
        assertPoint(back.strokes[0].points[1], CGPoint(x: 100, y: 50))
        XCTAssertEqual(back.textNotes[0].rotation, 0)
    }

    func testRotatingABlankPageKeepsItsBackground() {
        let turned = PageRotation.rotatedClockwise(page(), newImageKey: nil)
        XCTAssertEqual(turned.imageKey, "")
        XCTAssertEqual(turned.imageWidth, 1400)
    }
}
