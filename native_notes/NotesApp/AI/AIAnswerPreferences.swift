import Foundation

// AI の答え方の好み（端末ごと）。設定「AI」の画面で選ぶ。
// - 囲んで質問の送り先: ノートのAI（家のサーバー）か Siri（Apple Intelligence）か。
// - 返事の速さ: 速さを優先（既定）か、丁寧さを優先か。

/// 「囲んで質問」で囲んだところを、だれに聞くか。
enum CircleAskRoute: String, CaseIterable, Sendable {
    /// このアプリの AI（家のサーバー）。答えはノートに貼れる・カードにできる。
    case noteAI
    /// Siri（Apple Intelligence）。囲んだところをコピーし、画面の内容として Siri に渡せるようにする。
    case siri

    var title: String {
        switch self {
        case .noteAI: "ノートのAI"
        case .siri: "Siri（Apple Intelligence）"
        }
    }

    var detail: String {
        switch self {
        case .noteAI: "答えをノートに貼ったり、カードにしたりできます"
        case .siri: "囲んだところをコピーして、Siri に聞けるようにします"
        }
    }
}

/// ノートの AI の返事の速さ。
enum AIAnswerSpeed: String, CaseIterable, Sendable {
    /// 見ているページのまわりだけを送り、囲んで質問は軽いモデルで答える。
    case fast
    /// ノートの全ページ（30ページまで）を送り、いつものモデルで答える。
    case thorough

    var title: String {
        switch self {
        case .fast: "速さを優先"
        case .thorough: "丁寧さを優先"
        }
    }

    var detail: String {
        switch self {
        case .fast: "見ているページのまわりだけを読ませ、囲んで質問は軽いモデルで答えます"
        case .thorough: "ノート全体（30ページまで）を読ませます。最初の返事に時間がかかります"
        }
    }
}

struct AIAnswerPreferences: Equatable, Sendable {
    var circleAskRoute: CircleAskRoute = .noteAI
    var speed: AIAnswerSpeed = .fast

    static let routeKey = "circleAskRoute"
    static let speedKey = "aiAnswerSpeed"
    static let didChange = Notification.Name("AIAnswerPreferencesDidChange")

    init(circleAskRoute: CircleAskRoute = .noteAI, speed: AIAnswerSpeed = .fast) {
        self.circleAskRoute = circleAskRoute
        self.speed = speed
    }

    static func load(defaults: UserDefaults = .standard) -> AIAnswerPreferences {
        AIAnswerPreferences(
            circleAskRoute: defaults.string(forKey: routeKey).flatMap(CircleAskRoute.init(rawValue:)) ?? .noteAI,
            speed: defaults.string(forKey: speedKey).flatMap(AIAnswerSpeed.init(rawValue:)) ?? .fast
        )
    }

    static func save(_ value: AIAnswerPreferences, defaults: UserDefaults = .standard) {
        defaults.set(value.circleAskRoute.rawValue, forKey: routeKey)
        defaults.set(value.speed.rawValue, forKey: speedKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}
