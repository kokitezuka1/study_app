import SwiftUI
import WidgetKit

// ウィジェット「今日の進み具合」: 今日の予定（学習マネージャー）の済んだ数と残り時間、今週の受講の達成度。
// アプリが App Group に書いたまとめ（NotesApp/Notify/SharedStudyProgress.swift）を読むだけ。
// 押すと printnote://agenda（学習マネージャー）・printnote://sapuri（受講予定表）でアプリを開く。

struct StudyProgressEntry: TimelineEntry {
    let date: Date
    let progress: SharedStudyProgress
    /// まとめが今日のものか（日付が変わったら、まだ今日の予定が無いと見せる）。
    let isToday: Bool
}

struct StudyProgressProvider: TimelineProvider {
    func placeholder(in context: Context) -> StudyProgressEntry {
        StudyProgressEntry(date: .now, progress: .sample, isToday: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (StudyProgressEntry) -> Void) {
        if context.isPreview, SharedStudyProgressFile.read() == nil {
            completion(placeholder(in: context))
        } else {
            completion(Self.entry(at: .now))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StudyProgressEntry>) -> Void) {
        // チェックした時はアプリが WidgetCenter で描き直してもらう。日付が変わった時のために、次の0時にも読み直す。
        let now = Date.now
        let calendar = Calendar.current
        let midnight = calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0, second: 5),
                                         matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600)
        completion(Timeline(entries: [Self.entry(at: now)], policy: .after(min(midnight, now.addingTimeInterval(3 * 3600)))))
    }

    static func entry(at date: Date) -> StudyProgressEntry {
        let progress = SharedStudyProgressFile.read() ?? .empty
        return StudyProgressEntry(date: date, progress: progress, isToday: progress.date == dayKey(date))
    }

    static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

struct StudyProgressWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SharedStudyProgressFile.widgetKind, provider: StudyProgressProvider()) { entry in
            StudyProgressView(entry: entry)
                .containerBackground(for: .widget) { StudyWidgetBackground() }
        }
        // 余白はこちらで決める（外の枠と中の板の隙間を、上下左右と板どうしで同じにする。12/22「上の隙間が狭くてださい」）。
        .contentMarginsDisabled()
        .configurationDisplayName("今日の進み具合")
        .description("今日の予定の進み具合と、今週の受講の達成度を見られます。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - 見た目

enum StudyWidgetLink {
    static let agenda = URL(string: "printnote://agenda")!
    static let sapuri = URL(string: "printnote://sapuri")!
}

/// アプリのホームと同じ、暗い地に青と紫がにじむ背景（Theme/LiquidGlass.swift の LiquidBackdropView に合わせた色）。
struct StudyWidgetBackground: View {
    var body: some View {
        ZStack {
            Color(red: 0.09, green: 0.09, blue: 0.11)
            RadialGradient(colors: [Color(red: 0.30, green: 0.45, blue: 1.0).opacity(0.62), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 220)
            RadialGradient(colors: [Color(red: 0.62, green: 0.36, blue: 0.95).opacity(0.50), .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 240)
        }
    }
}

/// 外の枠と中の板、板どうしの隙間（どこも同じ）。
enum StudyWidgetMetrics {
    static let gap: CGFloat = 12
    /// 小（板が無い）の余白。
    static let smallPadding: CGFloat = 16
}

/// ガラスの板（中・大の区切り）。角は外の枠と同じ中心の丸み（ContainerRelativeShape）。
struct StudyGlassPanel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(StudyWidgetMetrics.gap)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.white.opacity(0.10), in: ContainerRelativeShape())
            .overlay(ContainerRelativeShape().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .clipShape(ContainerRelativeShape())
    }
}

/// 輪のグラフ。真ん中に「8/12」。
struct StudyRing: View {
    var done: Int
    var total: Int
    var lineWidth: CGFloat = 9
    var tint: Color = Color(red: 0.45, green: 0.75, blue: 1.0)

    private var fraction: Double { total == 0 ? 0 : min(1, Double(done) / Double(total)) }

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.16), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .widgetAccentable()
            VStack(spacing: 0) {
                Text(total == 0 ? "–" : "\(done)")
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .minimumScaleFactor(0.6)
                Text(total == 0 ? "予定なし" : "/ \(total)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
    }
}

/// 横の棒（名前・数・棒）。
struct StudyBar: View {
    var name: String
    var done: Int
    var total: Int
    var tint: Color

    private var fraction: Double { total == 0 ? 0 : min(1, Double(done) / Double(total)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name).font(.caption.weight(.medium)).lineLimit(1)
                Spacer(minLength: 4)
                Text("\(done)/\(total)").font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.16))
                    Capsule().fill(tint).frame(width: max(fraction > 0 ? 6 : 0, geo.size.width * fraction))
                        .widgetAccentable()
                }
            }
            .frame(height: 5)
        }
    }
}

struct StudyProgressView: View {
    let entry: StudyProgressEntry
    @Environment(\.widgetFamily) private var family

    private var p: SharedStudyProgress { entry.progress }
    private var done: Int { entry.isToday ? p.done : 0 }
    private var total: Int { entry.isToday ? p.total : 0 }
    private var blocks: [SharedStudyProgress.Block] { entry.isToday ? p.blocks : [] }
    private let todayTint = Color(red: 0.45, green: 0.75, blue: 1.0)
    private let lectureTint = Color(red: 0.75, green: 0.55, blue: 1.0)

    private var remainingText: String {
        guard entry.isToday, total > 0 else { return "予定はまだです" }
        if done >= total { return "全部できた" }
        let m = p.remainingMinutes
        if m <= 0 { return "残り\(total - done)つ" }
        return m >= 60 ? "残り\(m / 60)時間\(m % 60 == 0 ? "" : "\(m % 60)分")" : "残り\(m)分"
    }

    private var nextText: String {
        guard entry.isToday, !p.next.isEmpty, done < total else { return "" }
        return p.next
    }

    var body: some View {
        Group {
            switch family {
            case .systemMedium: medium
            case .systemLarge: large
            default: small
            }
        }
        .foregroundStyle(.white)
    }

    // 小: 今日の輪と残り時間、下に今週の受講の細い棒。押すと学習マネージャー。
    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("今日", systemImage: "checklist").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
            HStack(spacing: 10) {
                StudyRing(done: done, total: total, lineWidth: 8, tint: todayTint).frame(width: 62, height: 62)
                Text(remainingText).font(.caption.weight(.semibold)).lineLimit(3).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            if p.lecturesTotal > 0 {
                StudyBar(name: "受講", done: p.lecturesDone, total: p.lecturesTotal, tint: lectureTint)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(StudyWidgetMetrics.smallPadding)
        .widgetURL(StudyWidgetLink.agenda)
    }

    // 中: 左に今日の輪と次にやること、右に講座ごとの受講の棒。
    private var medium: some View {
        HStack(spacing: StudyWidgetMetrics.gap) {
            Link(destination: StudyWidgetLink.agenda) {
                StudyGlassPanel {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("今日の予定", systemImage: "checklist").font(.caption.weight(.semibold))
                        HStack(spacing: 8) {
                            StudyRing(done: done, total: total, lineWidth: 7, tint: todayTint).frame(width: 54, height: 54)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(remainingText).font(.caption.weight(.semibold)).lineLimit(2)
                                if !nextText.isEmpty {
                                    Text("次: \(nextText)").font(.caption2).foregroundStyle(.white.opacity(0.75)).lineLimit(2)
                                }
                            }
                        }
                    }
                }
            }
            Link(destination: StudyWidgetLink.sapuri) {
                StudyGlassPanel { lectureList(limit: 3) }
            }
        }
        .padding(StudyWidgetMetrics.gap)
    }

    // 大: 上にまとまりごとの棒、下に講座ごとの受講の棒。
    private var large: some View {
        VStack(spacing: StudyWidgetMetrics.gap) {
            Link(destination: StudyWidgetLink.agenda) {
                StudyGlassPanel {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            StudyRing(done: done, total: total, lineWidth: 8, tint: todayTint).frame(width: 64, height: 64)
                            VStack(alignment: .leading, spacing: 3) {
                                Label("今日の予定", systemImage: "checklist").font(.subheadline.weight(.semibold))
                                Text(remainingText).font(.caption.weight(.semibold))
                                if !nextText.isEmpty {
                                    Text("次: \(nextText)").font(.caption2).foregroundStyle(.white.opacity(0.75)).lineLimit(2)
                                }
                            }
                        }
                        ForEach(Array(blocks.prefix(3).enumerated()), id: \.offset) { _, b in
                            StudyBar(name: b.name, done: b.done, total: b.total, tint: todayTint)
                        }
                    }
                }
                // 上の板は中身の高さだけ。残りを受講の板に（はみ出して上の隙間が詰まらないように）。
                .fixedSize(horizontal: false, vertical: true)
            }
            Link(destination: StudyWidgetLink.sapuri) {
                StudyGlassPanel { lectureList(limit: max(2, 5 - max(0, blocks.count - 2))) }
            }
        }
        .padding(StudyWidgetMetrics.gap)
    }

    @ViewBuilder
    private func lectureList(limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(p.weekLabel.isEmpty ? "今週の受講" : "受講（\(p.weekLabel)）", systemImage: "play.rectangle")
                    .font(.caption.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if p.lecturesTotal > 0 {
                    Text("残り\(max(0, p.lecturesTotal - p.lecturesDone))講").font(.caption2).foregroundStyle(.white.opacity(0.75))
                }
            }
            if p.courses.isEmpty {
                Text("今週の受講予定はありません").font(.caption2).foregroundStyle(.white.opacity(0.7))
            } else {
                ForEach(Array(p.courses.prefix(limit).enumerated()), id: \.offset) { _, c in
                    StudyBar(name: c.name, done: c.done, total: c.total, tint: lectureTint)
                }
            }
            Spacer(minLength: 0)
        }
    }
}
