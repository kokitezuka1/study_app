import Charts
import SwiftUI

// 苦手の記録のグラフ（Swift Charts）。表のセルに UIHostingConfiguration で載せる。
// 色はヘルスケアのように種類ごとに決めた系統色（カード=オレンジ、付箋=ピンク、AI問題=紫）。

enum WeakChartStyle {
    static let kinds: KeyValuePairs<String, Color> = [
        WeakItemKind.card.label: .orange,
        WeakItemKind.sticker.label: .pink,
        WeakItemKind.ai.label: .purple,
    ]
}

/// 上の3つの数（カード・付箋・AI問題の苦手）。
struct WeakSummaryView: View {
    let report: WeakPointReport

    var body: some View {
        HStack(spacing: 0) {
            stat(.card, report.weakCards)
            Divider().frame(height: 48)
            stat(.sticker, report.weakStickers)
            Divider().frame(height: 48)
            stat(.ai, report.weakAi)
        }
        .padding(.vertical, 4)
    }

    private func stat(_ kind: WeakItemKind, _ value: Int) -> some View {
        VStack(spacing: 4) {
            Text("\(value)")
                .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(value > 0 ? Color.red : Color.primary)
            Label("苦手な\(kind.label)", systemImage: kind.symbol)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// 教科ごとの苦手の数（横向きの積み上げ棒）。
struct WeakSubjectChart: View {
    struct Bar: Identifiable {
        var id: String
        var subject: String
        var kind: String
        var count: Int
    }

    let buckets: [WeakBucket]

    private var shown: [WeakBucket] { Array(buckets.filter { $0.weakTotal > 0 }.prefix(8)) }

    private var bars: [Bar] {
        shown.flatMap { b -> [Bar] in
            let counts: [(WeakItemKind, Int)] = [(.card, b.weakCards), (.sticker, b.weakStickers), (.ai, b.weakAi)]
            return counts.filter { $0.1 > 0 }.map { kind, n in
                Bar(id: "\(b.key)/\(kind.rawValue)", subject: b.name, kind: kind.label, count: n)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("教科ごとの苦手")
                .font(.headline)
            Chart(bars) { bar in
                BarMark(
                    x: .value("苦手の数", bar.count),
                    y: .value("教科", bar.subject)
                )
                .foregroundStyle(by: .value("種類", bar.kind))
                .cornerRadius(4)
            }
            .chartForegroundStyleScale(WeakChartStyle.kinds)
            .chartLegend(position: .bottom, alignment: .leading)
            .frame(height: CGFloat(max(shown.count, 1)) * 34 + 56)
        }
    }
}

/// 最近のノートの暗記（日ごとの正解・まちがい）。
struct WeakHistoryChart: View {
    struct Point: Identifiable {
        var id: String
        var day: Date
        var result: String
        var count: Int
    }

    let days: [WeakDayCount]

    private var points: [Point] {
        days.flatMap { d -> [Point] in
            [
                Point(id: "\(d.day.timeIntervalSince1970)/ok", day: d.day, result: "正解", count: d.correct),
                Point(id: "\(d.day.timeIntervalSince1970)/ng", day: d.day, result: "まちがい", count: d.wrong),
            ]
        }
    }

    private var totals: (correct: Int, wrong: Int) {
        var correct = 0
        var wrong = 0
        for d in days {
            correct += d.correct
            wrong += d.wrong
        }
        return (correct, wrong)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("最近2週間の暗記")
                .font(.headline)
            Text("正解 \(totals.correct)回 · まちがい \(totals.wrong)回")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Chart(points) { p in
                BarMark(
                    x: .value("日", p.day, unit: .day),
                    y: .value("回数", p.count)
                )
                .foregroundStyle(by: .value("結果", p.result))
            }
            .chartForegroundStyleScale(["正解": Color.green, "まちがい": Color.red])
            .chartLegend(position: .bottom, alignment: .leading)
            .frame(height: 180)
        }
    }
}
