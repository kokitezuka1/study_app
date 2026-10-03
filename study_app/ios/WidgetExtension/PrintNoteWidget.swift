import AppIntents
import SwiftUI
import WidgetKit

struct PrintNoteWidgetEntry: TimelineEntry {
  let date: Date
  let snapshot: PrintNoteWidgetSnapshot
}

struct PrintNoteWidgetProvider: TimelineProvider {
  func placeholder(in context: Context) -> PrintNoteWidgetEntry {
    PrintNoteWidgetEntry(date: Date(), snapshot: .generic)
  }

  func getSnapshot(
    in context: Context,
    completion: @escaping (PrintNoteWidgetEntry) -> Void
  ) {
    completion(PrintNoteWidgetEntry(date: Date(), snapshot: snapshot()))
  }

  func getTimeline(
    in context: Context,
    completion: @escaping (Timeline<PrintNoteWidgetEntry>) -> Void
  ) {
    let entry = PrintNoteWidgetEntry(date: Date(), snapshot: snapshot())
    completion(Timeline(
      entries: [entry],
      policy: .after(Date().addingTimeInterval(30 * 60))
    ))
  }

  private func snapshot() -> PrintNoteWidgetSnapshot {
    (try? PrintNoteSharedStore())?.widgetSnapshot() ?? .generic
  }
}

struct PrintNoteWidget: Widget {
  let kind = PrintNoteIntegration.widgetKind

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: PrintNoteWidgetProvider()) { entry in
      PrintNoteWidgetView(entry: entry)
    }
    .configurationDisplayName("プリントノート")
    .description("復習の確認や、スキャンと白紙ノートの作成ができます。")
    .supportedFamilies([
      .systemSmall,
      .systemMedium,
      .systemLarge,
      .accessoryInline,
      .accessoryCircular,
      .accessoryRectangular,
    ])
  }
}

private struct PrintNoteWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: PrintNoteWidgetEntry

  var body: some View {
    Group {
      if let agenda = entry.snapshot.agenda, family != .systemLarge,
        family != .accessoryCircular
      {
        // 学習マネージャーの予定がある日は、「次にやること」を出す。
        AgendaWidget(agenda: agenda, snapshot: entry.snapshot, family: family)
      } else {
        switch family {
        case .systemSmall:
          SmallPrintNoteWidget(snapshot: entry.snapshot)
      case .systemMedium:
        MediumPrintNoteWidget(snapshot: entry.snapshot)
      case .systemLarge:
        LargePrintNoteWidget(snapshot: entry.snapshot)
      case .accessoryCircular:
        CircularPrintNoteWidget(snapshot: entry.snapshot)
      case .accessoryRectangular:
        RectangularPrintNoteWidget(snapshot: entry.snapshot)
      case .accessoryInline:
        InlinePrintNoteWidget(snapshot: entry.snapshot)
        default:
          SmallPrintNoteWidget(snapshot: entry.snapshot)
        }
      }
    }
    .containerBackground(for: .widget) {
      LinearGradient(
        colors: [Color(.systemBackground), Color.orange.opacity(0.08)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
    }
  }
}

/// 学習マネージャーの「次にやること」。押すと今日の予定を開く。
private struct AgendaWidget: View {
  let agenda: PrintNoteAgendaSnapshot
  let snapshot: PrintNoteWidgetSnapshot
  let family: WidgetFamily

  private var allDone: Bool { agenda.done >= agenda.total }
  private var headline: String {
    allDone ? "今日の予定はすべて完了" : [agenda.subject, agenda.task].filter { !$0.isEmpty }.joined(separator: " ")
  }

  var body: some View {
    Group {
      switch family {
      case .accessoryInline:
        Label(allDone ? "予定 完了" : "次: \(headline)", systemImage: "calendar")
      case .accessoryRectangular:
        VStack(alignment: .leading, spacing: 1) {
          Text(allDone ? "予定 完了" : "\(agenda.time) \(agenda.slot)")
            .font(.caption2.weight(.semibold))
          Text(headline).font(.caption).lineLimit(2)
          Text("\(agenda.done)/\(agenda.total) 完了").font(.caption2).foregroundStyle(.secondary)
        }
      case .systemMedium:
        HStack(alignment: .top, spacing: 14) {
          card
          VStack(alignment: .leading, spacing: 6) {
            Text("\(snapshot.dueReviews)")
              .font(.system(size: 30, weight: .bold, design: .rounded))
            Text("件の復習").font(.caption).foregroundStyle(.secondary)
            Text("\(snapshot.streakDays)日 継続中").font(.caption2).foregroundStyle(.secondary)
          }
          .frame(width: 80, alignment: .leading)
        }
      default:
        card
      }
    }
    .widgetURL(URL(string: "printnote://quick-action/agenda"))
    .accessibilityLabel(allDone ? "今日の予定はすべて完了" : "次は\(agenda.slot)、\(headline)")
  }

  private var card: some View {
    VStack(alignment: .leading, spacing: 5) {
      Label("今日の予定", systemImage: "calendar")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.orange)
      if !allDone {
        Text([agenda.time, agenda.slot].filter { !$0.isEmpty }.joined(separator: " "))
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Text(headline)
        .font(.subheadline.weight(.semibold))
        .lineLimit(3)
      Spacer(minLength: 0)
      ProgressView(value: Double(agenda.done), total: Double(max(agenda.total, 1)))
        .tint(.orange)
      Text("\(agenda.done)/\(agenda.total) 完了")
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Inline Lock Screen も集計値だけを表示する。
private struct InlinePrintNoteWidget: View {
  let snapshot: PrintNoteWidgetSnapshot

  var body: some View {
    Label(
      "復習 \(snapshot.dueReviews)件・\(snapshot.streakDays)日継続",
      systemImage: "checkmark.circle"
    )
    .widgetURL(URL(string: "printnote://quick-action/lastNote"))
    .accessibilityLabel(
      "復習 \(snapshot.dueReviews)件、\(snapshot.streakDays)日継続"
    )
  }
}

private struct SmallPrintNoteWidget: View {
  let snapshot: PrintNoteWidgetSnapshot

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label("プリントノート", systemImage: "note.text")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.orange)
      Spacer(minLength: 2)
      Text("\(snapshot.dueReviews)")
        .font(.system(size: 38, weight: .bold, design: .rounded))
        .contentTransition(.numericText())
      Text("件の復習")
        .font(.caption)
        .foregroundStyle(.secondary)
      Spacer(minLength: 2)
      Button(intent: ScanPrintIntent()) {
        Label("スキャン", systemImage: "doc.viewfinder")
          .font(.caption.weight(.semibold))
          .frame(maxWidth: .infinity)
          .padding(.vertical, 7)
          .background(.orange.opacity(0.16), in: Capsule())
      }
      .buttonStyle(.plain)
      .tint(.orange)
    }
    .widgetURL(URL(string: "printnote://quick-action/scan"))
  }
}

private struct MediumPrintNoteWidget: View {
  let snapshot: PrintNoteWidgetSnapshot

  var body: some View {
    HStack(spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Label("今日の学習", systemImage: "checkmark.circle")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.orange)
        Spacer()
        Text("\(snapshot.dueReviews)")
          .font(.system(size: 34, weight: .bold, design: .rounded))
          .contentTransition(.numericText())
        Text("件の復習")
          .font(.caption)
          .foregroundStyle(.secondary)
        Text("\(snapshot.streakDays)日 継続中")
          .font(.caption2.weight(.medium))
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      Divider()

      VStack(spacing: 7) {
        ScanWidgetButton()
        BlankNoteWidgetButton()
        LastNoteWidgetButton()
      }
      .frame(maxWidth: .infinity)
    }
  }
}

private struct LargePrintNoteWidget: View {
  let snapshot: PrintNoteWidgetSnapshot

  var body: some View {
    VStack(alignment: .leading, spacing: 11) {
      HStack {
        Label("プリントノート", systemImage: "note.text")
          .font(.headline)
          .foregroundStyle(.orange)
        Spacer()
        Text("学習を続けよう")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      HStack(spacing: 8) {
        MetricTile(value: snapshot.totalNotes, label: "ノート", icon: "books.vertical")
        MetricTile(value: snapshot.totalPages, label: "ページ", icon: "doc.on.doc")
        MetricTile(value: snapshot.dueReviews, label: "復習", icon: "checkmark.circle")
        MetricTile(value: snapshot.streakDays, label: "継続日", icon: "flame")
      }

      Divider()

      Text("最近のノート")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)

      if snapshot.recentNotes.isEmpty {
        HStack(spacing: 8) {
          Image(systemName: "square.and.pencil")
            .foregroundStyle(.orange)
          Text("白紙ノートを作って学習を始めましょう")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        VStack(spacing: 6) {
          ForEach(snapshot.recentNotes.prefix(3)) { note in
            HStack(spacing: 9) {
              Image(systemName: "note.text")
                .foregroundStyle(.orange)
                .frame(width: 20)
              VStack(alignment: .leading, spacing: 1) {
                Text(note.title)
                  .font(.subheadline.weight(.medium))
                  .lineLimit(1)
                if !note.subject.isEmpty {
                  Text(note.subject)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
              }
              Spacer()
            }
            .privacySensitive()
          }
        }
      }

      Spacer(minLength: 0)

      HStack(spacing: 8) {
        ScanWidgetButton()
        BlankNoteWidgetButton()
        LastNoteWidgetButton()
      }
    }
  }
}

/// Lock Screen ではノート名・科目・ファイル名を表示しない。
private struct CircularPrintNoteWidget: View {
  let snapshot: PrintNoteWidgetSnapshot

  var body: some View {
    ZStack {
      AccessoryWidgetBackground()
      VStack(spacing: 0) {
        Image(systemName: "checkmark.circle")
          .font(.caption)
        Text("\(snapshot.dueReviews)")
          .font(.headline.monospacedDigit())
      }
    }
    .widgetURL(URL(string: "printnote://quick-action/lastNote"))
    .accessibilityLabel("復習 \(snapshot.dueReviews)件")
  }
}

/// Lock Screen では集計値だけを表示し、private data は露出させない。
private struct RectangularPrintNoteWidget: View {
  let snapshot: PrintNoteWidgetSnapshot

  var body: some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 1) {
        Label("復習", systemImage: "checkmark.circle")
          .font(.caption.weight(.semibold))
        Text("\(snapshot.dueReviews)件")
          .font(.headline.monospacedDigit())
      }
      Divider()
      VStack(alignment: .leading, spacing: 1) {
        Label("継続", systemImage: "flame")
          .font(.caption.weight(.semibold))
        Text("\(snapshot.streakDays)日")
          .font(.headline.monospacedDigit())
      }
    }
    .widgetURL(URL(string: "printnote://quick-action/lastNote"))
    .accessibilityElement(children: .combine)
  }
}

private struct MetricTile: View {
  let value: Int
  let label: String
  let icon: String

  var body: some View {
    VStack(spacing: 3) {
      Image(systemName: icon)
        .font(.caption)
        .foregroundStyle(.orange)
      Text("\(value)")
        .font(.headline.monospacedDigit())
      Text(label)
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 7)
    .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
  }
}

private struct ScanWidgetButton: View {
  var body: some View {
    Button(intent: ScanPrintIntent()) {
      WidgetActionLabel(title: "スキャン", icon: "doc.viewfinder")
    }
    .buttonStyle(.plain)
    .tint(.orange)
  }
}

private struct BlankNoteWidgetButton: View {
  var body: some View {
    Button(intent: CreateBlankNoteIntent()) {
      WidgetActionLabel(title: "白紙", icon: "square.and.pencil")
    }
    .buttonStyle(.plain)
    .tint(.orange)
  }
}

private struct LastNoteWidgetButton: View {
  var body: some View {
    Button(intent: OpenLastNoteIntent()) {
      WidgetActionLabel(title: "前回", icon: "clock.arrow.circlepath")
    }
    .buttonStyle(.plain)
    .tint(.orange)
  }
}

private struct WidgetActionLabel: View {
  let title: String
  let icon: String

  var body: some View {
    Label(title, systemImage: icon)
      .font(.caption.weight(.semibold))
      .lineLimit(1)
      .frame(maxWidth: .infinity)
      .padding(.vertical, 7)
      .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
  }
}

@available(iOS 18.0, *)
struct PrintNoteScanControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: PrintNoteIntegration.scanControlKind) {
      ControlWidgetButton(action: ScanPrintIntent()) {
        Label("スキャン", systemImage: "doc.viewfinder")
      }
    }
    .displayName("プリントをスキャン")
    .description("プリントノートを開いてスキャンします。")
  }
}

@main
struct PrintNoteWidgetBundle: WidgetBundle {
  var body: some Widget {
    PrintNoteWidget()
    if #available(iOS 18.0, *) {
      PrintNoteScanControl()
    }
  }
}
