import UIKit
import XCTest
@testable import PrintNoteNotes

/// テーマの保存（今のアプリと同じ theme_mode の値）と、ウインドウへの当て方。
@MainActor
final class ThemeServiceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = "ThemeServiceTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testDefaultsAreSystemAndBlue() {
        XCTAssertEqual(ThemePreferences.load(defaults), ThemePreferences(mode: .system, accent: .blue))
    }

    func testReadsTheFlutterValues() {
        defaults.set("dark", forKey: "theme_mode")
        XCTAssertEqual(ThemePreferences.load(defaults).mode, .dark)
        defaults.set("light", forKey: "theme_mode")
        XCTAssertEqual(ThemePreferences.load(defaults).mode, .light)
        defaults.set("system", forKey: "theme_mode")
        XCTAssertEqual(ThemePreferences.load(defaults).mode, .system)
    }

    func testUnknownValuesFallBackToDefaults() {
        defaults.set("sepia", forKey: "theme_mode")
        defaults.set("gold", forKey: "theme_accent")
        XCTAssertEqual(ThemePreferences.load(defaults), ThemePreferences())
    }

    func testSaveAndLoadRoundTrip() {
        let preferences = ThemePreferences(mode: .dark, accent: .orange)
        preferences.save(defaults)
        XCTAssertEqual(defaults.string(forKey: "theme_mode"), "dark")
        XCTAssertEqual(defaults.string(forKey: "theme_accent"), "orange")
        XCTAssertEqual(ThemePreferences.load(defaults), preferences)
    }

    func testServicePersistsChangesImmediately() {
        let service = ThemeService(defaults: defaults)
        service.setMode(.light)
        service.setAccent(.green)
        XCTAssertEqual(service.preferences, ThemePreferences(mode: .light, accent: .green))
        // 作り直しても同じ（保存されている）。
        XCTAssertEqual(ThemeService(defaults: defaults).preferences, ThemePreferences(mode: .light, accent: .green))
    }

    func testChangePostsNotificationOnlyWhenDifferent() {
        let service = ThemeService(defaults: defaults)
        let changed = expectation(forNotification: ThemeService.didChange, object: service)
        service.setMode(.dark)
        wait(for: [changed], timeout: 1)

        let unchanged = expectation(forNotification: ThemeService.didChange, object: service)
        unchanged.isInverted = true
        service.setMode(.dark)
        wait(for: [unchanged], timeout: 0.2)
    }

    func testApplyToWindow() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        ThemeService.apply(ThemePreferences(mode: .dark, accent: .red, style: .standard), to: window)
        XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
        XCTAssertEqual(window.tintColor, UIColor.systemRed)
        ThemeService.apply(ThemePreferences(mode: .system, accent: .blue, style: .standard), to: window)
        XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
        XCTAssertEqual(window.tintColor, UIColor.systemBlue)
    }

    func testModeStyles() {
        XCTAssertEqual(AppThemeMode.light.interfaceStyle, .light)
        XCTAssertEqual(AppThemeMode.allCases.map(\.rawValue), ["system", "light", "dark"])
    }
}
