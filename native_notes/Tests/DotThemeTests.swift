import UIKit
import XCTest
@testable import PrintNoteNotes

/// ドットのテーマ（黒）: 点の文字の表、幅の計算、棒の点の数、番号、設定の保存。
@MainActor
final class DotThemeTests: XCTestCase {
    // MARK: 点の文字の表

    func testEveryGlyphIsFiveColumnsBySevenRows() {
        for (character, rows) in DotFont.table {
            XCTAssertEqual(rows.count, DotFont.rows, "\(character) の行の数")
            for row in rows {
                XCTAssertEqual(row.count, DotFont.columns, "\(character) の列の数: \(row)")
                XCTAssertTrue(row.allSatisfy { $0 == "#" || $0 == "." }, "\(character) の文字: \(row)")
            }
        }
    }

    func testDigitsLettersAndSymbolsArePresent() {
        for character in "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ%.:-/" {
            XCTAssertNotNil(DotFont.table[character], "\(character) が無い")
        }
        // 空白以外は、どの文字にも点がある。
        for (character, rows) in DotFont.table where character != " " {
            XCTAssertTrue(rows.joined().contains("#"), "\(character) に点が無い")
        }
    }

    func testLowercaseUsesTheUppercaseShape() {
        XCTAssertEqual(DotFont.rows(for: "k"), DotFont.table["K"])
        XCTAssertNil(DotFont.rows(for: "あ"))
        XCTAssertNil(DotFont.rows(for: "ß"))   // 大文字にすると2文字になる文字
        XCTAssertEqual(DotFont.bits(for: "1")?.count, 7)
        XCTAssertEqual(DotFont.bits(for: "1")?[0], [false, false, true, false, false])
    }

    // MARK: 幅の計算

    func testWidthOfDigits() {
        // 5列 + 空き1列 + 5列 = 11列。
        XCTAssertEqual(DotTextLayout.width(of: "12", pitch: 2) { _ in 100 }, 22)
        XCTAssertEqual(DotTextLayout.width(of: "", pitch: 2) { _ in 100 }, 0)
        XCTAssertEqual(DotTextLayout.width(of: "7", pitch: 3) { _ in 100 }, 15)
    }

    func testNarrowPunctuationUsesOnlyItsLitColumns() {
        // "." は点のある2列だけ: 5 + 1 + 2 + 1 + 5 = 14列。
        XCTAssertEqual(DotTextLayout.width(of: "1.5", pitch: 1) { _ in 0 }, 14)
        if case .glyph(_, let first, let columns)? = DotTextLayout.pieces(of: ".").first {
            XCTAssertEqual(first, 1)
            XCTAssertEqual(columns, 2)
        } else {
            XCTFail("点が1つの文字になっていない")
        }
        // 空白は3列。
        XCTAssertEqual(DotTextLayout.width(of: "1 1", pitch: 1) { _ in 0 }, 5 + 1 + 3 + 1 + 5)
    }

    func testUnknownCharactersFallBackAsOneRun() {
        let pieces = DotTextLayout.pieces(of: "a日本1")
        XCTAssertEqual(pieces, [
            .glyph("a", firstColumn: 0, columns: 5),
            .fallback("日本"),
            .glyph("1", firstColumn: 0, columns: 5),
        ])
        // 5列 + 空き + 10点 + 空き + 5列。
        XCTAssertEqual(DotTextLayout.width(of: "a日本1", pitch: 1) { $0 == "日本" ? 10 : -1000 }, 5 + 1 + 10 + 1 + 5)
    }

    func testLabelSizeFollowsTheLayout() {
        let label = DotMatrixLabel(pitch: 2)
        label.text = "128"
        let size = label.intrinsicContentSize
        XCTAssertEqual(size.height, 7 * label.pitch, accuracy: 0.5)
        XCTAssertEqual(size.width, (5 + 1 + 5 + 1 + 5) * label.pitch, accuracy: 1)
        XCTAssertEqual(label.accessibilityLabel, "128")
        label.spokenText = "128ページ"
        XCTAssertEqual(label.accessibilityLabel, "128ページ")
    }

    // MARK: 棒の点の数

    func testBarLitCounts() {
        XCTAssertEqual(DotBarsLayout.litCounts(values: [0, 5, 10], rows: 6), [0, 3, 6])
        // 小さくても 0 より大きければ1つは光る。
        XCTAssertEqual(DotBarsLayout.litCounts(values: [1, 100], rows: 6), [1, 6])
        XCTAssertEqual(DotBarsLayout.litCounts(values: [0, 0], rows: 6), [0, 0])
        XCTAssertEqual(DotBarsLayout.litCounts(values: [2], rows: 4, maxValue: 8), [1])
        XCTAssertEqual(DotBarsLayout.litCounts(values: [20], rows: 4, maxValue: 8), [4])
    }

    // MARK: 番号

    func testHeadingNumbers() {
        XCTAssertEqual(DotHeading.number(1), "01")
        XCTAssertEqual(DotHeading.number(12), "12")
        XCTAssertEqual(DotHeading.number(123), "123")
        XCTAssertTrue(DotHeading.attributed(number: 2, title: "ノート").string.hasPrefix("02"))
    }

    // MARK: エージェントの数

    func testAgentCountsStepsToolsAndChanges() {
        func step(_ name: String, history: String?) -> AgentItem {
            AgentItem(id: UUID().uuidString, kind: .step(AgentStepInfo(
                name: name, title: name, detail: "", result: "", ok: true, readOnly: history == nil,
                destructive: false, historyID: history
            )))
        }
        let items = [
            AgentItem(id: "u", kind: .user("整理して")),
            step("notes_list", history: nil),
            step("note_move", history: "h1"),
            step("note_move", history: "h2"),
        ]
        let counts = AgentDotStatusView.Counts.from(items)
        XCTAssertEqual(counts, AgentDotStatusView.Counts(steps: 3, tools: 2, changes: 2))
    }

    // MARK: 設定の保存

    func testStyleDefaultsToDotAndPersists() {
        let suite = "DotThemeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ThemePreferences.load(defaults).style, .dot)

        let service = ThemeService(defaults: defaults)
        service.setStyle(.standard)
        XCTAssertEqual(defaults.string(forKey: "theme_style"), "standard")
        XCTAssertEqual(ThemeService(defaults: defaults).preferences.style, .standard)
        // 明るさ・強調の色の値は残る。
        XCTAssertEqual(ThemeService(defaults: defaults).preferences.mode, .system)

        defaults.set("neon", forKey: "theme_style")
        XCTAssertEqual(ThemePreferences.load(defaults).style, .dot)
    }

    func testDotStyleMakesTheWindowDarkWithTheAccent() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        ThemeService.apply(ThemePreferences(mode: .light, accent: .green, style: .dot), to: window)
        XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
        XCTAssertEqual(window.tintColor, DotTheme.accent)
        ThemeService.apply(ThemePreferences(mode: .light, accent: .green, style: .standard), to: window)
        XCTAssertEqual(window.overrideUserInterfaceStyle, .light)
        XCTAssertEqual(window.tintColor, UIColor.systemGreen)
    }

    func testSummaryShowsTheDotStyle() {
        XCTAssertEqual(ThemePreferences(mode: .dark, style: .standard).summary, "ダーク")
        XCTAssertEqual(ThemePreferences(mode: .dark, style: .dot).summary, "ドット（黒）")
    }
}
