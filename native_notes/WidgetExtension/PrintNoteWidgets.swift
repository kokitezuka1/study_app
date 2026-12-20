import AppIntents
import SwiftUI
import WidgetKit

// ホーム画面・ロック画面のウィジェットと、コントロールセンターの「スキャン」（前のアプリにあったもの）。
// App Group（Apple ID の署名）が要るので、普段の組み立て（project.yml）には入れていない。
// 使う時は project-widgets.yml で作り直す（README の「署名が要るもの」）。
// アプリが App Group に書いた最近のノート（Notify/SharedRecentNotes.swift）を読み、押すと printnote:// でアプリを開く。

@main
struct PrintNoteWidgets: WidgetBundle {
    var body: some Widget {
        StudyProgressWidget()
        RecentNotesWidget()
        QuickStartWidget()
        ScanControl()
    }
}

// MARK: - 最近のノート

struct RecentNotesEntry: TimelineEntry {
    let date: Date
    let notes: [SharedRecentNote]
}

struct RecentNotesProvider: TimelineProvider {
    func placeholder(in context: Context) -> RecentNotesEntry {
        RecentNotesEntry(date: .now, notes: [SharedRecentNote(id: "", title: "化学基礎 酸化還元"),
                                             SharedRecentNote(id: "", title: "英語 Vintage")])
    }

    func getSnapshot(in context: Context, completion: @escaping (RecentNotesEntry) -> Void) {
        completion(RecentNotesEntry(date: .now, notes: SharedRecentNotes.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RecentNotesEntry>) -> Void) {
        // 一覧はアプリがノートを変えた時に書き直し、WidgetCenter で描き直してもらう。念のため1時間ごとにも読む。
        let entry = RecentNotesEntry(date: .now, notes: SharedRecentNotes.read())
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(3600))))
    }
}

struct RecentNotesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "printnote.recentNotes", provider: RecentNotesProvider()) { entry in
            RecentNotesView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("最近のノート")
        .description("最近開いたノートをすぐ開けます。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline])
    }
}

struct RecentNotesView: View {
    let entry: RecentNotesEntry
    @Environment(\.widgetFamily) private var family

    private var count: Int {
        switch family {
        case .systemSmall, .accessoryRectangular: 3
        case .systemMedium: 4
        case .accessoryInline: 1
        default: 8
        }
    }

    var body: some View {
        let notes = Array(entry.notes.prefix(count))
        switch family {
        case .accessoryInline:
            Text(notes.first.map { "📝 \($0.title)" } ?? "プリントノート")
        default:
            VStack(alignment: .leading, spacing: family == .accessoryRectangular ? 2 : 6) {
                if family != .accessoryRectangular {
                    Label("最近のノート", systemImage: "doc.text")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                if notes.isEmpty {
                    Text("アプリを開くと、ここに出ます")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(notes, id: \.id) { note in
                    Link(destination: Self.openURL(note.id)) {
                        Text(note.title)
                            .font(family == .accessoryRectangular ? .caption : .subheadline)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func openURL(_ id: String) -> URL {
        var components = URLComponents()
        components.scheme = "printnote"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "note", value: id)]
        return components.url ?? URL(string: "printnote://")!
    }
}

// MARK: - すぐ始める（新しいノート・スキャン・今日の復習）

struct QuickStartWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "printnote.quickStart", provider: RecentNotesProvider()) { _ in
            QuickStartView()
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("すぐ始める")
        .description("新しいノート・スキャン・今日の復習をワンタップで。")
        .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

struct QuickStartView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryCircular {
            Link(destination: URL(string: "printnote://scan")!) {
                Image(systemName: "doc.viewfinder").font(.title2)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                row("新しいノート", "square.and.pencil", "printnote://new")
                row("スキャン", "doc.viewfinder", "printnote://scan")
                row("今日の復習", "rectangle.on.rectangle.angled", "printnote://review")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private func row(_ title: String, _ symbol: String, _ url: String) -> some View {
        Link(destination: URL(string: url)!) {
            Label(title, systemImage: symbol).font(.subheadline)
        }
    }
}

// MARK: - コントロールセンターの「スキャン」

struct ScanIntent: AppIntent {
    static let title: LocalizedStringResource = "スキャンしてノートにする"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "printnote://scan")!))
    }
}

struct ScanControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "printnote.scanControl") {
            ControlWidgetButton(action: ScanIntent()) {
                Label("スキャン", systemImage: "doc.viewfinder")
            }
        }
        .displayName("ノートにスキャン")
        .description("書類カメラを開いて、プリントをノートにします。")
    }
}
