import UIKit

/// 画面の明るさ（今のアプリの ThemeMode と同じ。保存の値も 'system'・'light'・'dark'）。
enum AppThemeMode: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    var label: String {
        switch self {
        case .system: "システムに合わせる"
        case .light: "ライト"
        case .dark: "ダーク"
        }
    }

    var symbolName: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

/// 強調の色（ボタン・選んだもの）。既定はシステムの青。
enum AppAccent: String, CaseIterable, Sendable {
    case blue
    case indigo
    case purple
    case pink
    case red
    case orange
    case yellow
    case green
    case teal
    case graphite

    var label: String {
        switch self {
        case .blue: "ブルー"
        case .indigo: "インディゴ"
        case .purple: "パープル"
        case .pink: "ピンク"
        case .red: "レッド"
        case .orange: "オレンジ"
        case .yellow: "イエロー"
        case .green: "グリーン"
        case .teal: "ティール"
        case .graphite: "グラファイト"
        }
    }

    var color: UIColor {
        switch self {
        case .blue: .systemBlue
        case .indigo: .systemIndigo
        case .purple: .systemPurple
        case .pink: .systemPink
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .teal: .systemTeal
        case .graphite: .systemGray
        }
    }
}

/// 見た目の作り（標準は Apple らしい見た目。ドットは黒い背景・角丸のタイル・点の数字・赤橙の強調）。
enum AppVisualStyle: String, CaseIterable, Sendable {
    case standard
    case dot

    var label: String {
        switch self {
        case .standard: "標準"
        case .dot: "ドット（黒）"
        }
    }

    var explanation: String {
        switch self {
        case .standard: "システムの見た目（外観と強調の色を選べます）"
        case .dot: "黒い背景に角丸のタイル、点の数字、赤橙の強調"
        }
    }

    var symbolName: String {
        switch self {
        case .standard: "square.on.square"
        case .dot: "circle.grid.3x3.fill"
        }
    }
}

/// テーマの設定。明るさは今のアプリと同じキー `theme_mode`、強調の色は `theme_accent`、
/// 見た目の作りは `theme_style`（Swift 版だけ）。
struct ThemePreferences: Equatable, Sendable {
    static let modeKey = "theme_mode"
    static let accentKey = "theme_accent"
    static let styleKey = "theme_style"

    var mode: AppThemeMode = .system
    var accent: AppAccent = .blue
    /// 既定はドット（黒）。Apple らしい標準の見た目は設定で選べる。
    var style: AppVisualStyle = .dot

    /// 設定の一覧に出す短い説明（ドットの時はそれだけ）。
    var summary: String {
        style == .dot ? style.label : mode.label
    }

    /// 読めない値は既定（システムに合わせる・ブルー・ドット）にする（今のアプリと同じ）。
    static func load(_ defaults: UserDefaults = .standard) -> ThemePreferences {
        ThemePreferences(
            mode: defaults.string(forKey: modeKey).flatMap(AppThemeMode.init(rawValue:)) ?? .system,
            accent: defaults.string(forKey: accentKey).flatMap(AppAccent.init(rawValue:)) ?? .blue,
            style: defaults.string(forKey: styleKey).flatMap(AppVisualStyle.init(rawValue:)) ?? .dot
        )
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: Self.modeKey)
        defaults.set(accent.rawValue, forKey: Self.accentKey)
        defaults.set(style.rawValue, forKey: Self.styleKey)
    }
}

/// テーマをすべてのウインドウに当てる（overrideUserInterfaceStyle と tintColor）。選ぶとすぐ反映する。
/// 画面ごとの見た目（ドットのタイルなど）は didChange を受けて各画面が描き直す。
@MainActor
final class ThemeService {
    static let shared = ThemeService()
    static let didChange = Notification.Name("PrintNoteThemeServiceDidChange")

    private let defaults: UserDefaults
    private(set) var preferences: ThemePreferences
    private var started = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.preferences = ThemePreferences.load(defaults)
    }

    /// 起動時に1回。これから出るウインドウ（iPad の別ウインドウも）にも当てる。
    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(
            forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main
        ) { note in
            let window = note.object as? UIWindow
            MainActor.assumeIsolated {
                if let window { ThemeService.shared.apply(to: window) }
            }
        }
        applyToAllWindows()
    }

    func setMode(_ mode: AppThemeMode) {
        guard preferences.mode != mode else { return }
        preferences.mode = mode
        commit()
    }

    func setAccent(_ accent: AppAccent) {
        guard preferences.accent != accent else { return }
        preferences.accent = accent
        commit()
    }

    /// 見た目の作り（ドットにすると、ウインドウごとダーク・強調は赤橙）。
    func setStyle(_ style: AppVisualStyle) {
        guard preferences.style != style else { return }
        preferences.style = style
        commit()
    }

    private func commit() {
        preferences.save(defaults)
        applyToAllWindows()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func apply(to window: UIWindow) {
        Self.apply(preferences, to: window)
    }

    /// 設定をウインドウに当てる（テストからも呼べるように static）。
    static func apply(_ preferences: ThemePreferences, to window: UIWindow) {
        if preferences.style == .dot {
            // ドット: システムの部品（バー・メニュー・入力欄）も黒に合わせる。強調は赤橙の1色。
            window.overrideUserInterfaceStyle = .dark
            window.tintColor = DotTheme.accent
        } else {
            window.overrideUserInterfaceStyle = preferences.mode.interfaceStyle
            window.tintColor = preferences.accent.color
        }
    }

    func applyToAllWindows() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                apply(to: window)
            }
        }
    }
}
