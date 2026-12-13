import Foundation

/// 文字の読み取りの言語（今のアプリの設定「文書の言語」documentLanguage と同じ選択肢）。
/// ページの写真・手書き・スキャンした PDF を Vision で読むときの言語の優先順を決める。
/// 「端末に合わせる」のときは、端末の言語から決める（日本語を先に。前からの動き）。
/// 変えても、もう読んだページは読み直さない（ページが変わったときや次に読むときから効く）。
enum RecognitionLanguage: String, CaseIterable, Sendable {
    case auto
    case ja
    case en
    case zh
    case ko

    static let defaultsKey = "documentLanguage"

    var title: String {
        switch self {
        case .auto: "端末に合わせる"
        case .ja: "日本語（英語も）"
        case .en: "英語"
        case .zh: "中国語（簡体）・英語"
        case .ko: "韓国語・英語"
        }
    }

    /// Vision に渡す言語（優先順）。今のアプリの対応と同じ。
    func languages(preferred: String? = Locale.preferredLanguages.first) -> [String] {
        switch self {
        case .ja: ["ja-JP", "en-US"]
        case .en: ["en-US"]
        case .zh: ["zh-Hans", "en-US"]
        case .ko: ["ko-KR", "en-US"]
        case .auto:
            switch preferred?.prefix(2) {
            case "en": ["en-US", "ja-JP"]
            case "zh": ["zh-Hans", "en-US"]
            case "ko": ["ko-KR", "en-US"]
            default: ["ja-JP", "en-US"]
            }
        }
    }

    /// 設定に保存した値（無ければ「端末に合わせる」）。UserDefaults はどのスレッドから読んでもよい。
    static func load(_ defaults: UserDefaults = .standard) -> RecognitionLanguage {
        defaults.string(forKey: defaultsKey).flatMap(RecognitionLanguage.init(rawValue:)) ?? .auto
    }

    static func save(_ value: RecognitionLanguage, _ defaults: UserDefaults = .standard) {
        if value == .auto {
            defaults.removeObject(forKey: defaultsKey)
        } else {
            defaults.set(value.rawValue, forKey: defaultsKey)
        }
    }
}
