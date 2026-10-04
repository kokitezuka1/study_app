import AppIntents
import SwiftUI
import WidgetKit

// MARK: - デザイン(アプリのダッシュボードと同じ: 霧の山と湖の景色の上に、リキッドガラスのパネル)

/// アプリと同じ配色: 文字はスレート、強調はセージグリーン1色。
extension Color {
  static let pnSage = Color(red: 0x5E / 255, green: 0x8B / 255, blue: 0x7E / 255)
  static let pnSlate = Color(red: 0x2F / 255, green: 0x3E / 255, blue: 0x46 / 255)
  static let pnOffWhite = Color(red: 0xF1 / 255, green: 0xF5 / 255, blue: 0xF4 / 255)

  fileprivate init(hex: UInt32) {
    self.init(
      red: Double((hex >> 16) & 0xFF) / 255,
      green: Double((hex >> 8) & 0xFF) / 255,
      blue: Double(hex & 0xFF) / 255
    )
  }
}

private let pnSpace = "pnWidget"

private struct PNCanvasKey: EnvironmentKey {
  static let defaultValue: CGSize = .zero
}

private struct PNFullColorKey: EnvironmentKey {
  static let defaultValue = true
}

extension EnvironmentValues {
  /// ウィジェット全体の大きさ(ガラスの後ろに、同じ景色を合わせて映すため)。
  fileprivate var pnCanvas: CGSize {
    get { self[PNCanvasKey.self] }
    set { self[PNCanvasKey.self] = newValue }
  }

  /// 景色とガラスを描くか(色付きのアイコン表示・StandBy などでは描かない)。
  fileprivate var pnFullColor: Bool {
    get { self[PNFullColorKey.self] }
    set { self[PNFullColorKey.self] = newValue }
  }
}

/// 尾根の線(いくつかの正弦波を重ねた、なだらかな稜線)。アプリの LandscapePainter と同じ式。
private struct PNRidge: Shape {
  let canvas: CGSize
  let base: CGFloat
  let amp: CGFloat
  let seed: CGFloat
  let end: CGFloat
  let bleed: CGFloat

  func path(in _: CGRect) -> Path {
    let w = canvas.width, h = canvas.height
    var path = Path()
    path.move(to: CGPoint(x: -bleed, y: h + bleed))
    let steps = 160
    for i in 0...steps {
      let x = -bleed + (w + bleed * 2) * CGFloat(i) / CGFloat(steps)
      let t = x / max(w, 1)
      let y = h * base + h * amp * (
        0.5 * sin(t * 3.1 + seed)
          + 0.26 * sin(t * 7.3 + seed * 1.7)
          + 0.13 * sin(t * 15.7 + seed * 2.3)
          + 0.07 * sin(t * 37.0 + seed * 3.1)
          + 0.04 * sin(t * 83.0 + seed * 5.3))
      path.addLine(to: CGPoint(x: x, y: y))
    }
    path.addLine(to: CGPoint(x: w + bleed, y: h * end))
    path.addLine(to: CGPoint(x: -bleed, y: h * end))
    path.closeSubpath()
    return path
  }
}

/// 霧の山と湖。ぼかしたときに端が透けないよう、外側へ少しはみ出して描く。
private struct PNLandscape: View {
  let size: CGSize
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    let w = size.width, h = size.height
    let bleed: CGFloat = 24
    let layers: [Color] = dark
      ? [Color(hex: 0x2B3A40), Color(hex: 0x314449), Color(hex: 0x384E52)]
      : [Color(hex: 0xB7C8C9), Color(hex: 0x9AB1B0), Color(hex: 0x7D9A97)]

    func fog(_ from: CGFloat, _ to: CGFloat, _ alpha: Double) -> some View {
      let c = dark ? Color(hex: 0x8FA6A8) : Color.white
      return LinearGradient(
        colors: [c.opacity(0), c.opacity(alpha), c.opacity(0)],
        startPoint: .top, endPoint: .bottom
      )
      .frame(width: w + bleed * 2, height: h * (to - from))
      .offset(x: -bleed, y: h * from)
    }

    func ridge(_ base: CGFloat, _ amp: CGFloat, _ seed: CGFloat, _ color: Color) -> some View {
      PNRidge(canvas: size, base: base, amp: amp, seed: seed, end: 0.72, bleed: bleed)
        .fill(color)
        .frame(width: w, height: h)
    }

    return ZStack(alignment: .topLeading) {
      LinearGradient(
        stops: dark
          ? [.init(color: Color(hex: 0x1A2428), location: 0),
             .init(color: Color(hex: 0x243238), location: 0.55),
             .init(color: Color(hex: 0x1C272C), location: 1)]
          : [.init(color: Color(hex: 0xCAD8DC), location: 0),
             .init(color: Color(hex: 0xE6EDEC), location: 0.55),
             .init(color: Color(hex: 0xDCE5E3), location: 1)],
        startPoint: .top, endPoint: .bottom
      )
      .frame(width: w + bleed * 2, height: h + bleed * 2)
      .offset(x: -bleed, y: -bleed)
      ridge(0.40, 0.07, 1.3, layers[0])
      fog(0.36, 0.56, dark ? 0.10 : 0.55)
      ridge(0.50, 0.08, 4.1, layers[1])
      fog(0.48, 0.66, dark ? 0.10 : 0.5)
      ridge(0.60, 0.05, 7.9, layers[2])
      // 湖(尾根の下)。
      LinearGradient(
        colors: dark
          ? [Color(hex: 0x2A383E), Color(hex: 0x1B252A)]
          : [Color(hex: 0xC3D2D2), Color(hex: 0xDDE6E5)],
        startPoint: .top, endPoint: .bottom
      )
      .frame(width: w + bleed * 2, height: h * 0.28 + bleed)
      .offset(x: -bleed, y: h * 0.72)
      fog(0.66, 0.82, dark ? 0.08 : 0.45)
    }
    .frame(width: w, height: h, alignment: .topLeading)
  }
}

/// リキッドガラスのパネル。後ろの景色を、少し拡大してぼかして映し(レンズ)、ふちの近くは
/// もっと強く曲げて映す(屈折)。白いふちの光と上のハイライト、下の影で厚みを出す。
/// ウィジェットは本物の背景を読めないので、自分で描いた景色を同じ位置に合わせて使う。
private struct PNGlass: View {
  var radius: CGFloat = 16
  /// セージの主ボタンなど、色付きのガラスにするとき。
  var tint: Color? = nil

  @Environment(\.pnCanvas) private var canvas
  @Environment(\.pnFullColor) private var fullColor
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let dark = scheme == .dark
    if fullColor, canvas.width > 0 {
      ZStack {
        GeometryReader { geo in
          let f = geo.frame(in: .named(pnSpace))
          ZStack {
            scene(f, geo.size, scale: 1.06, blur: 6, saturation: 1.3)
            // ふち: 景色を強く拡大して映し、内側へ溶かす(レンズのふちで曲がって見える)。
            scene(f, geo.size, scale: 1.2, blur: 2.5, saturation: 1.4)
              .mask(
                shape.strokeBorder(lineWidth: min(12, geo.size.height * 0.22))
                  .blur(radius: 4)
              )
          }
        }
        if let tint {
          shape.fill(tint.opacity(dark ? 0.78 : 0.82))
        }
        shape.fill(Color.white.opacity(tint != nil ? 0.04 : (dark ? 0.07 : 0.2)))
        // つや(上ほど明るい)。
        shape.fill(
          LinearGradient(
            stops: [
              .init(color: .white.opacity(dark ? 0.12 : 0.34), location: 0),
              .init(color: .white.opacity(0), location: 0.48),
              .init(color: .white.opacity(dark ? 0.03 : 0.08), location: 1),
            ],
            startPoint: .top, endPoint: .bottom
          )
        )
        // 下側のふちの影(厚み)。
        shape.strokeBorder(Color.pnSlate.opacity(dark ? 0.3 : 0.1), lineWidth: 3)
          .blur(radius: 3)
          .offset(y: -1)
          .mask(
            LinearGradient(colors: [.clear, .black], startPoint: .center, endPoint: .bottom)
          )
      }
      .clipShape(shape)
      // ふちの光: 左上がいちばん明るく、右下でもう一度光る。
      .overlay(
        shape.strokeBorder(
          LinearGradient(
            colors: dark
              ? [.white.opacity(0.5), .white.opacity(0.12), .white.opacity(0.04), .white.opacity(0.22)]
              : [.white.opacity(0.98), .white.opacity(0.45), .white.opacity(0.12), .white.opacity(0.6)],
            startPoint: .topLeading, endPoint: .bottomTrailing
          ),
          lineWidth: 1
        )
      )
      // 上の内側のハイライト。
      .overlay(
        shape.inset(by: 1.5)
          .strokeBorder(Color.white.opacity(dark ? 0.12 : 0.5), lineWidth: 1)
          .blur(radius: 1)
          .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center))
          .clipShape(shape)
      )
      .shadow(color: Color.pnSlate.opacity(dark ? 0.4 : 0.14), radius: 10, x: 0, y: 5)
    } else {
      // 色付きアイコン・StandBy: システムのガラスの上に、うすい面とふちだけ。
      shape.fill(Color.white.opacity(tint != nil ? 0.22 : 0.1))
        .overlay(shape.strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
    }
  }

  private func scene(
    _ f: CGRect, _ size: CGSize, scale: CGFloat, blur: CGFloat, saturation: Double
  ) -> some View {
    let lens = UnitPoint(
      x: f.midX / max(canvas.width, 1),
      y: f.midY / max(canvas.height, 1)
    )
    return PNLandscape(size: canvas)
      .scaleEffect(scale, anchor: lens)
      .blur(radius: blur)
      .saturation(saturation)
      .offset(x: -f.minX, y: -f.minY)
      .frame(width: size.width, height: size.height, alignment: .topLeading)
  }
}

/// 景色の上に直接置く見出し(ガラスは使わない)。
private struct PNHeader: View {
  let title: String
  let icon: String
  var trailing: String = ""

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: icon)
        .font(.caption2.weight(.semibold))
        .foregroundStyle(Color.pnSage)
        .widgetAccentable()
      Text(title)
        .font(.caption.weight(.semibold))
        .tracking(-0.2)
        .lineLimit(1)
      Spacer(minLength: 4)
      if !trailing.isEmpty {
        Text(trailing)
          .font(.caption2.weight(.medium))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .padding(.horizontal, 4)
  }
}

/// 大きな数字と単位。
private struct PNNumber: View {
  let value: Int
  let unit: String
  var size: CGFloat = 32

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 3) {
      Text("\(value)")
        .font(.system(size: size, weight: .semibold).monospacedDigit())
        .tracking(-size * 0.03)
        .contentTransition(.numericText())
      Text(unit)
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
    }
    .lineLimit(1)
    .minimumScaleFactor(0.7)
  }
}

/// 細い進み具合の線。
private struct PNBar: View {
  let value: Int
  let total: Int

  var body: some View {
    GeometryReader { geo in
      let ratio = CGFloat(min(value, max(total, 1))) / CGFloat(max(total, 1))
      ZStack(alignment: .leading) {
        Capsule().fill(.primary.opacity(0.1))
        Capsule().fill(Color.pnSage)
          .frame(width: max(ratio > 0 ? 4 : 0, geo.size.width * ratio))
          .widgetAccentable()
      }
    }
    .frame(height: 4)
  }
}

private struct PNHairline: View {
  var vertical = false

  var body: some View {
    Rectangle()
      .fill(.primary.opacity(0.1))
      .frame(width: vertical ? 0.5 : nil, height: vertical ? nil : 0.5)
  }
}

/// 景色とガラスの土台。景色の上に中身を置き、ガラスが景色の位置を知れるようにする。
private struct PNStage<Content: View>: View {
  let fullColor: Bool
  var padding: CGFloat = 12
  @ViewBuilder let content: Content
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    GeometryReader { geo in
      ZStack {
        if fullColor {
          PNLandscape(size: geo.size)
        }
        content
          .padding(padding)
          .frame(width: geo.size.width, height: geo.size.height)
      }
      .environment(\.pnCanvas, geo.size)
      .environment(\.pnFullColor, fullColor)
    }
    .coordinateSpace(name: pnSpace)
    .foregroundStyle(fullColor ? (scheme == .dark ? Color.pnOffWhite : Color.pnSlate) : Color.primary)
  }
}

// MARK: - ウィジェット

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

#if !PRINTNOTE_WIDGET_PREVIEW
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
    // 景色をふちまで敷くため、余白は自分で付ける(PNStage)。
    .contentMarginsDisabled()
  }
}
#endif

private struct PrintNoteWidgetView: View {
  @Environment(\.widgetFamily) private var family
  @Environment(\.widgetRenderingMode) private var renderingMode
  @Environment(\.showsWidgetContainerBackground) private var showsBackground
  let entry: PrintNoteWidgetEntry

  var body: some View {
    PrintNoteWidgetContent(
      snapshot: entry.snapshot,
      family: family,
      fullColor: renderingMode == .fullColor && showsBackground
    )
    .containerBackground(for: .widget) {
      LinearGradient(
        colors: [Color(hex: 0xCAD8DC), Color(hex: 0xDCE5E3)],
        startPoint: .top, endPoint: .bottom
      )
    }
  }
}

/// ウィジェットの中身(大きさと表示のしかたを受け取る。見た目の確認でも使う)。
struct PrintNoteWidgetContent: View {
  let snapshot: PrintNoteWidgetSnapshot
  let family: WidgetFamily
  let fullColor: Bool

  var body: some View {
    #if os(iOS)
    switch family {
    case .accessoryInline:
      if let agenda = snapshot.agenda {
        AgendaWidget(agenda: agenda, snapshot: snapshot, family: family)
      } else {
        InlinePrintNoteWidget(snapshot: snapshot)
      }
    case .accessoryRectangular:
      if let agenda = snapshot.agenda {
        AgendaWidget(agenda: agenda, snapshot: snapshot, family: family)
      } else {
        RectangularPrintNoteWidget(snapshot: snapshot)
      }
    case .accessoryCircular:
      CircularPrintNoteWidget(snapshot: snapshot)
    default:
      stage
    }
    #else
    stage
    #endif
  }

  private var stage: some View {
    PNStage(fullColor: fullColor) {
      if let agenda = snapshot.agenda, family != .systemLarge {
        // 学習マネージャーの予定がある日は、「次にやること」を出す。
        AgendaWidget(agenda: agenda, snapshot: snapshot, family: family)
      } else {
        switch family {
        case .systemMedium:
          MediumPrintNoteWidget(snapshot: snapshot)
        case .systemLarge:
          LargePrintNoteWidget(snapshot: snapshot)
        default:
          SmallPrintNoteWidget(snapshot: snapshot)
        }
      }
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
  private var when: String {
    allDone ? "" : [agenda.time, agenda.slot].filter { !$0.isEmpty }.joined(separator: " ")
  }

  var body: some View {
    Group {
      switch family {
      #if os(iOS)
      case .accessoryInline:
        Label(allDone ? "予定 完了" : "次: \(headline)", systemImage: "calendar")
      case .accessoryRectangular:
        VStack(alignment: .leading, spacing: 1) {
          Text(allDone ? "予定 完了" : "\(agenda.time) \(agenda.slot)")
            .font(.caption2.weight(.semibold))
          Text(headline).font(.caption).lineLimit(2)
          Text("\(agenda.done)/\(agenda.total) 完了").font(.caption2).foregroundStyle(.secondary)
        }
      #endif
      case .systemMedium:
        VStack(spacing: 8) {
          PNHeader(title: "今日の予定", icon: "calendar", trailing: when)
          HStack(spacing: 8) {
            card(lines: 2)
            VStack(alignment: .leading, spacing: 4) {
              Spacer(minLength: 0)
              PNNumber(value: snapshot.dueReviews, unit: "件", size: 28)
              Text("復習")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
              PNHairline().padding(.vertical, 2)
              Text("\(snapshot.streakDays)日 継続")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            }
            .padding(11)
            .frame(width: 96, alignment: .leading)
            .frame(maxHeight: .infinity)
            .background(PNGlass())
          }
        }
      default:
        VStack(spacing: 8) {
          PNHeader(title: "今日の予定", icon: "calendar")
          card(lines: 3)
        }
      }
    }
    .widgetURL(URL(string: "printnote://quick-action/agenda"))
    .accessibilityLabel(allDone ? "今日の予定はすべて完了" : "次は\(agenda.slot)、\(headline)")
  }

  private func card(lines: Int) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      if family == .systemSmall, !when.isEmpty {
        Text(when)
          .font(.caption2.weight(.medium))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Text(headline)
        .font(.subheadline.weight(.semibold))
        .tracking(-0.2)
        .lineLimit(lines)
      Spacer(minLength: 0)
      PNBar(value: agenda.done, total: agenda.total)
      Text("\(agenda.done)/\(agenda.total) 完了")
        .font(.caption2.weight(.medium))
        .foregroundStyle(.secondary)
    }
    .padding(11)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background(PNGlass())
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
    VStack(spacing: 8) {
      PNHeader(title: "プリントノート", icon: "note.text")
      VStack(alignment: .leading, spacing: 2) {
        Spacer(minLength: 0)
        PNNumber(value: snapshot.dueReviews, unit: "件", size: 34)
        Text("復習 · \(snapshot.streakDays)日継続")
          .font(.caption2.weight(.medium))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .padding(11)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .background(PNGlass())
      Button(intent: ScanPrintIntent()) {
        WidgetActionLabel(title: "スキャン", icon: "doc.viewfinder", primary: true)
      }
      .buttonStyle(.plain)
    }
    .widgetURL(URL(string: "printnote://quick-action/scan"))
  }
}

private struct MediumPrintNoteWidget: View {
  let snapshot: PrintNoteWidgetSnapshot

  var body: some View {
    VStack(spacing: 8) {
      PNHeader(title: "今日の学習", icon: "checkmark.circle", trailing: "\(snapshot.streakDays)日 継続中")
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 3) {
          Spacer(minLength: 0)
          PNNumber(value: snapshot.dueReviews, unit: "件", size: 34)
          Text("の復習があります")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
          PNHairline().padding(.vertical, 3)
          Text("ノート \(snapshot.totalNotes) · ページ \(snapshot.totalPages)")
            .font(.caption2.weight(.medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(PNGlass())

        VStack(spacing: 6) {
          ScanWidgetButton(primary: true, fill: true)
          BlankNoteWidgetButton(fill: true)
          LastNoteWidgetButton(fill: true)
        }
        .frame(width: 112)
      }
    }
  }
}

private struct LargePrintNoteWidget: View {
  let snapshot: PrintNoteWidgetSnapshot

  var body: some View {
    VStack(spacing: 8) {
      PNHeader(title: "プリントノート", icon: "note.text", trailing: "\(snapshot.streakDays)日 継続中")

      HStack(spacing: 0) {
        MetricTile(value: snapshot.dueReviews, label: "復習")
        PNHairline(vertical: true).padding(.vertical, 10)
        MetricTile(value: snapshot.totalNotes, label: "ノート")
        PNHairline(vertical: true).padding(.vertical, 10)
        MetricTile(value: snapshot.totalPages, label: "ページ")
        PNHairline(vertical: true).padding(.vertical, 10)
        MetricTile(value: snapshot.streakDays, label: "継続日")
      }
      .fixedSize(horizontal: false, vertical: true)
      .background(PNGlass())

      VStack(alignment: .leading, spacing: 0) {
        Text("最近のノート")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(.secondary)
          .padding(.bottom, 6)
        if snapshot.recentNotes.isEmpty {
          Spacer(minLength: 0)
          HStack(spacing: 8) {
            Image(systemName: "square.and.pencil")
              .foregroundStyle(Color.pnSage)
              .widgetAccentable()
            Text("白紙ノートを作って学習を始めましょう")
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          Spacer(minLength: 0)
        } else {
          let notes = Array(snapshot.recentNotes.prefix(3))
          ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
            if index > 0 { PNHairline().padding(.leading, 29) }
            HStack(spacing: 9) {
              Image(systemName: "note.text")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(width: 20)
              VStack(alignment: .leading, spacing: 1) {
                Text(note.title)
                  .font(.subheadline.weight(.medium))
                  .tracking(-0.2)
                  .lineLimit(1)
                if !note.subject.isEmpty {
                  Text(note.subject)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
              }
              Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .privacySensitive()
          }
          Spacer(minLength: 0)
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(PNGlass())

      HStack(spacing: 8) {
        ScanWidgetButton(primary: true)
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

  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      Text("\(value)")
        .font(.system(size: 20, weight: .semibold).monospacedDigit())
        .tracking(-0.5)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
      Text(label)
        .font(.caption2.weight(.medium))
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 11)
    .padding(.vertical, 9)
  }
}

private struct ScanWidgetButton: View {
  var primary = false
  var fill = false

  var body: some View {
    Button(intent: ScanPrintIntent()) {
      WidgetActionLabel(title: "スキャン", icon: "doc.viewfinder", primary: primary, fill: fill)
    }
    .buttonStyle(.plain)
  }
}

private struct BlankNoteWidgetButton: View {
  var fill = false

  var body: some View {
    Button(intent: CreateBlankNoteIntent()) {
      WidgetActionLabel(title: "白紙", icon: "square.and.pencil", fill: fill)
    }
    .buttonStyle(.plain)
  }
}

private struct LastNoteWidgetButton: View {
  var fill = false

  var body: some View {
    Button(intent: OpenLastNoteIntent()) {
      WidgetActionLabel(title: "前回", icon: "clock.arrow.circlepath", fill: fill)
    }
    .buttonStyle(.plain)
  }
}

/// ガラスのカプセルのボタン。主ボタンはセージのガラスに白い文字。
private struct WidgetActionLabel: View {
  let title: String
  let icon: String
  var primary = false
  /// 縦に並べたとき、高さを分け合って伸ばす。
  var fill = false

  var body: some View {
    Label(title, systemImage: icon)
      .font(.caption.weight(.semibold))
      .tracking(-0.1)
      .lineLimit(1)
      .foregroundStyle(primary ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
      .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil)
      .padding(.vertical, 8)
      .background(PNGlass(radius: 100, tint: primary ? Color.pnSage : nil))
      .widgetAccentable(primary)
  }
}


// MARK: - 目標の日・今日の勉強時間(1マスのウィジェット)

/// 日付が変わると中身が変わるウィジェットの時刻表(今と、次の2回の0時)。
struct PrintNoteDailyProvider: TimelineProvider {
  func placeholder(in context: Context) -> PrintNoteWidgetEntry {
    PrintNoteWidgetEntry(date: Date(), snapshot: .generic)
  }

  func getSnapshot(in context: Context, completion: @escaping (PrintNoteWidgetEntry) -> Void) {
    completion(PrintNoteWidgetEntry(date: Date(), snapshot: snapshot()))
  }

  func getTimeline(
    in context: Context, completion: @escaping (Timeline<PrintNoteWidgetEntry>) -> Void
  ) {
    let now = Date()
    let snap = snapshot()
    let calendar = Calendar.current
    var entries = [PrintNoteWidgetEntry(date: now, snapshot: snap)]
    var day = calendar.startOfDay(for: now)
    for _ in 0..<2 {
      day = calendar.date(byAdding: .day, value: 1, to: day) ?? day
      entries.append(PrintNoteWidgetEntry(date: day, snapshot: snap))
    }
    completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(60 * 60))))
  }

  private func snapshot() -> PrintNoteWidgetSnapshot {
    (try? PrintNoteSharedStore())?.widgetSnapshot() ?? .generic
  }
}

private let pnWeekdays = ["日", "月", "火", "水", "木", "金", "土"]

private func pnDateLabel(_ iso: String) -> String {
  let p = iso.split(separator: "-").compactMap { Int($0) }
  guard p.count == 3,
    let d = Calendar(identifier: .gregorian).date(
      from: DateComponents(year: p[0], month: p[1], day: p[2]))
  else { return iso }
  let w = Calendar(identifier: .gregorian).component(.weekday, from: d)
  return "\(p[1])月\(p[2])日(\(pnWeekdays[w - 1]))"
}

private func pnHM(_ minutes: Int) -> String {
  minutes >= 60
    ? "\(minutes / 60)時間" + (minutes % 60 == 0 ? "" : "\(minutes % 60)分")
    : "\(minutes)分"
}

/// 目標の日まで、あと何日。
struct PrintNoteCountdownContent: View {
  let snapshot: PrintNoteWidgetSnapshot
  let family: WidgetFamily
  let fullColor: Bool
  let date: Date

  private var days: Int? { snapshot.goal?.daysLeft(from: date) }

  var body: some View {
    Group {
      #if os(iOS)
      switch family {
      case .accessoryInline:
        if let goal = snapshot.goal, let days, days >= 0 {
          Label(days == 0 ? "\(goal.title) 当日" : "\(goal.title)まで あと\(days)日", systemImage: "flag")
        } else {
          Label("目標の日を設定", systemImage: "flag")
        }
      case .accessoryCircular:
        ZStack {
          AccessoryWidgetBackground()
          VStack(spacing: -1) {
            Text(days == 0 ? "当日" : "あと").font(.system(size: 10, weight: .semibold))
            if let days, days > 0 {
              Text("\(days)")
                .font(.system(size: 20, weight: .semibold).monospacedDigit())
                .minimumScaleFactor(0.5)
            }
            Text("日").font(.system(size: 9, weight: .medium)).opacity(days == 0 ? 0 : 1)
          }
          .padding(.horizontal, 4)
        }
      case .accessoryRectangular:
        VStack(alignment: .leading, spacing: 1) {
          Label(snapshot.goal?.title ?? "目標の日", systemImage: "flag")
            .font(.caption.weight(.semibold))
            .lineLimit(1)
          if let goal = snapshot.goal, let days, days >= 0 {
            Text(days == 0 ? "今日" : "あと \(days) 日")
              .font(.headline.monospacedDigit())
            Text(pnDateLabel(goal.date)).font(.caption2).foregroundStyle(.secondary)
          } else {
            Text("アプリで設定").font(.caption).foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      default:
        stage
      }
      #else
      stage
      #endif
    }
    .widgetURL(URL(string: "printnote://quick-action/goals"))
  }

  private var stage: some View {
    PNStage(fullColor: fullColor) {
      VStack(spacing: 8) {
        PNHeader(title: "目標まで", icon: "flag")
        VStack(alignment: .leading, spacing: 2) {
          if let goal = snapshot.goal, let days, days >= 0 {
            Text(goal.title)
              .font(.subheadline.weight(.semibold))
              .tracking(-0.2)
              .lineLimit(2)
            Spacer(minLength: 0)
            if days == 0 {
              Text("今日")
                .font(.system(size: 40, weight: .semibold))
                .tracking(-1.2)
                .foregroundStyle(Color.pnSage)
                .widgetAccentable()
            } else {
              HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text("あと")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.secondary)
                Text("\(days)")
                  .font(.system(size: 44, weight: .semibold).monospacedDigit())
                  .tracking(-1.4)
                  .lineLimit(1)
                  .minimumScaleFactor(0.6)
                Text("日")
                  .font(.callout.weight(.semibold))
                  .foregroundStyle(.secondary)
              }
            }
            Text(pnDateLabel(goal.date))
              .font(.caption2.weight(.medium))
              .foregroundStyle(.secondary)
          } else {
            Spacer(minLength: 0)
            Image(systemName: "flag")
              .font(.title3.weight(.semibold))
              .foregroundStyle(Color.pnSage)
              .widgetAccentable()
            Text("目標の日を決める")
              .font(.subheadline.weight(.semibold))
            Text("試験日などを入れると、ここに日数が出ます")
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(2)
            Spacer(minLength: 0)
          }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(PNGlass())
      }
    }
  }
}

/// 今日の勉強時間(すべての端末の合計)。タイマーが進んでいれば、その秒数も出す。
struct PrintNoteStudyTimeContent: View {
  let snapshot: PrintNoteWidgetSnapshot
  let family: WidgetFamily
  let fullColor: Bool
  let date: Date

  private var minutes: Int { snapshot.study?.minutes(on: date) ?? 0 }
  private var today: Bool { snapshot.study.map { $0.date == PrintNoteStudySnapshot.dayKey(date) } ?? false }
  private var timerBase: Date? { snapshot.study?.timerBase }

  var body: some View {
    Group {
      #if os(iOS)
      switch family {
      case .accessoryInline:
        Label("今日 \(pnHM(minutes))", systemImage: "timer")
      case .accessoryCircular:
        ZStack {
          AccessoryWidgetBackground()
          VStack(spacing: -1) {
            Image(systemName: "timer").font(.system(size: 10, weight: .semibold))
            Text(String(format: "%d:%02d", minutes / 60, minutes % 60))
              .font(.system(size: 17, weight: .semibold).monospacedDigit())
              .minimumScaleFactor(0.5)
          }
          .padding(.horizontal, 4)
        }
      case .accessoryRectangular:
        VStack(alignment: .leading, spacing: 1) {
          Label("今日の勉強", systemImage: "timer").font(.caption.weight(.semibold))
          Text(pnHM(minutes)).font(.headline.monospacedDigit())
          if let base = timerBase {
            Text(base, style: .timer).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
          } else if today, let top = snapshot.study?.subjects.first {
            Text("\(top.name) \(pnHM(top.minutes))").font(.caption2).foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      default:
        stage
      }
      #else
      stage
      #endif
    }
    .widgetURL(URL(string: "printnote://quick-action/studyTime"))
  }

  private var stage: some View {
    PNStage(fullColor: fullColor) {
      VStack(spacing: 8) {
        HStack(spacing: 5) {
          PNHeader(title: "今日の勉強", icon: "timer")
          Button(intent: AddStudyTimeIntent()) {
            Image(systemName: "plus")
              .font(.caption.weight(.bold))
              .foregroundStyle(.white)
              .frame(width: 26, height: 26)
              .background(PNGlass(radius: 13, tint: Color.pnSage))
          }
          .buttonStyle(.plain)
          .accessibilityLabel("勉強時間を記録")
        }
        VStack(alignment: .leading, spacing: 3) {
          HStack(alignment: .firstTextBaseline, spacing: 1) {
            if minutes >= 60 {
              Text("\(minutes / 60)")
                .font(.system(size: 34, weight: .semibold).monospacedDigit())
                .tracking(-1)
              Text("時間")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.trailing, 3)
            }
            Text("\(minutes % 60)")
              .font(.system(size: 34, weight: .semibold).monospacedDigit())
              .tracking(-1)
            Text("分")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
          }
          .lineLimit(1)
          .minimumScaleFactor(0.7)
          if let base = timerBase {
            HStack(spacing: 4) {
              Circle().fill(Color.pnSage).frame(width: 6, height: 6).widgetAccentable()
              Text(base, style: .timer)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color.pnSage)
              Text(snapshot.study?.timerSubject ?? "")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          } else {
            Text(subjectLine)
              .font(.caption2.weight(.medium))
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          Spacer(minLength: 0)
          weekBars
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(PNGlass())
      }
    }
  }

  private var subjectLine: String {
    guard today, let subjects = snapshot.study?.subjects, !subjects.isEmpty else {
      return "まだ記録がありません"
    }
    return subjects.prefix(2).map { "\($0.name) \(pnHM($0.minutes))" }.joined(separator: " · ")
  }

  /// 直近7日の棒(今日だけセージ)。日付が変わっていたら、ずらして今日を 0 にする。
  private var weekBars: some View {
    var week = snapshot.study?.week ?? []
    if !today { week = Array((week + [0]).suffix(7)) }
    while week.count < 7 { week.insert(0, at: 0) }
    week[6] = minutes
    let top = max(week.max() ?? 0, 30)
    return HStack(alignment: .bottom, spacing: 4) {
      ForEach(0..<7, id: \.self) { i in
        RoundedRectangle(cornerRadius: 2, style: .continuous)
          .fill(i == 6 ? Color.pnSage : Color.pnSage.opacity(0.3))
          .frame(height: max(3, 20 * CGFloat(week[i]) / CGFloat(top)))
          .frame(maxWidth: .infinity)
      }
    }
    .frame(height: 20, alignment: .bottom)
    .widgetAccentable()
  }
}

#if !PRINTNOTE_WIDGET_PREVIEW
private struct DailyWidgetView<Content: View>: View {
  @Environment(\.widgetFamily) private var family
  @Environment(\.widgetRenderingMode) private var renderingMode
  @Environment(\.showsWidgetContainerBackground) private var showsBackground
  let content: (WidgetFamily, Bool) -> Content

  var body: some View {
    content(family, renderingMode == .fullColor && showsBackground)
      .containerBackground(for: .widget) {
        LinearGradient(
          colors: [Color(hex: 0xCAD8DC), Color(hex: 0xDCE5E3)],
          startPoint: .top, endPoint: .bottom
        )
      }
  }
}

struct PrintNoteCountdownWidget: Widget {
  let kind = "PrintNoteCountdown"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: PrintNoteDailyProvider()) { entry in
      DailyWidgetView { family, fullColor in
        PrintNoteCountdownContent(
          snapshot: entry.snapshot, family: family, fullColor: fullColor, date: entry.date)
      }
    }
    .configurationDisplayName("目標まであと何日")
    .description("試験日など、目標の日までの日数を出します。")
    .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    .contentMarginsDisabled()
  }
}

struct PrintNoteStudyTimeWidget: Widget {
  let kind = "PrintNoteStudyTime"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: PrintNoteDailyProvider()) { entry in
      DailyWidgetView { family, fullColor in
        PrintNoteStudyTimeContent(
          snapshot: entry.snapshot, family: family, fullColor: fullColor, date: entry.date)
      }
    }
    .configurationDisplayName("今日の勉強時間")
    .description("今日の勉強時間(すべての端末の合計)と、記録ボタン。")
    .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    .contentMarginsDisabled()
  }
}
#endif

#if !PRINTNOTE_WIDGET_PREVIEW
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
    PrintNoteCountdownWidget()
    PrintNoteStudyTimeWidget()
    if #available(iOS 18.0, *) {
      PrintNoteScanControl()
    }
  }
}
#endif
