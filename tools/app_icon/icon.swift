import SwiftUI
import AppKit

extension Color {
  init(hex: UInt32, a: Double = 1) {
    self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255, opacity: a)
  }
}
let sage = Color(hex: 0x5E8B7E)
let slate = Color(hex: 0x2F3E46)

struct Ridge: Shape {
  let base: CGFloat, amp: CGFloat, seed: CGFloat, end: CGFloat
  func path(in r: CGRect) -> Path {
    let w = r.width, h = r.height
    var p = Path(); p.move(to: CGPoint(x: 0, y: h))
    for i in 0...200 {
      let x = w * CGFloat(i) / 200, t = x / w
      let y = h * base + h * amp * (0.5 * sin(t * 3.1 + seed) + 0.26 * sin(t * 7.3 + seed * 1.7)
        + 0.13 * sin(t * 15.7 + seed * 2.3) + 0.07 * sin(t * 37 + seed * 3.1))
      p.addLine(to: CGPoint(x: x, y: y))
    }
    p.addLine(to: CGPoint(x: w, y: h * end)); p.addLine(to: CGPoint(x: 0, y: h * end)); p.closeSubpath()
    return p
  }
}

struct Palette {
  var sky: [Color]; var ridges: [Color]; var lake: [Color]; var fog: Color; var fogA: Double; var sun: Color?
}
let mist = Palette(sky: [Color(hex: 0xC4D5DA), Color(hex: 0xE6EDEC), Color(hex: 0xDCE5E3)],
  ridges: [Color(hex: 0xB0C3C4), Color(hex: 0x93ABAA), Color(hex: 0x739290)],
  lake: [Color(hex: 0xBFCFCF), Color(hex: 0xDDE6E5)], fog: .white, fogA: 0.5, sun: nil)
let dawn = Palette(sky: [Color(hex: 0xA9C4D6), Color(hex: 0xF3DCCB), Color(hex: 0xF6E7DA)],
  ridges: [Color(hex: 0xA9B9C4), Color(hex: 0x8AA2A8), Color(hex: 0x6C8C8A)],
  lake: [Color(hex: 0xC9D3D6), Color(hex: 0xEADFD6)], fog: .white, fogA: 0.45, sun: Color(hex: 0xFFE2B8))
let night2 = Palette(sky: [Color(hex: 0x0F1A22), Color(hex: 0x1B2A33), Color(hex: 0x22343B)],
  ridges: [Color(hex: 0x2C3E46), Color(hex: 0x34494F), Color(hex: 0x3F5A5C)],
  lake: [Color(hex: 0x2C3C42), Color(hex: 0x162026)], fog: Color(hex: 0x9FB6B8), fogA: 0.14, sun: Color(hex: 0xF2F0E6))
let nightNoMoon = Palette(sky: [Color(hex: 0x0F1A22), Color(hex: 0x1B2A33), Color(hex: 0x22343B)],
  ridges: [Color(hex: 0x2C3E46), Color(hex: 0x34494F), Color(hex: 0x3F5A5C)],
  lake: [Color(hex: 0x2C3C42), Color(hex: 0x162026)], fog: Color(hex: 0x9FB6B8), fogA: 0.14, sun: nil)
let night = Palette(sky: [Color(hex: 0x16222A), Color(hex: 0x243238), Color(hex: 0x1C272C)],
  ridges: [Color(hex: 0x2B3A40), Color(hex: 0x314449), Color(hex: 0x3A5154)],
  lake: [Color(hex: 0x2A383E), Color(hex: 0x1B252A)], fog: Color(hex: 0x8FA6A8), fogA: 0.12, sun: Color(hex: 0xE9EEF0))

struct Scene: View {
  let p: Palette
  var aurora = false
  var body: some View {
    GeometryReader { g in
      let h = g.size.height
      ZStack(alignment: .topLeading) {
        LinearGradient(colors: p.sky, startPoint: .top, endPoint: .bottom)
        if let sun = p.sun {
          Circle().fill(RadialGradient(colors: [sun, sun.opacity(0)], center: .center, startRadius: 0, endRadius: h * 0.2))
            .frame(width: h * 0.4, height: h * 0.4).offset(x: g.size.width * 0.58, y: h * 0.12)
          Circle().fill(sun).frame(width: h * 0.09, height: h * 0.09).offset(x: g.size.width * 0.735, y: h * 0.275)
        }
        if p.sky[0] == Color(hex: 0x0F1A22) {
          ForEach(0..<14, id: \.self) { i in
            let x = [0.08,0.18,0.3,0.42,0.12,0.55,0.66,0.9,0.24,0.47,0.84,0.62,0.36,0.95][i]
            let y = [0.08,0.2,0.06,0.15,0.3,0.05,0.18,0.12,0.38,0.32,0.34,0.36,0.24,0.26][i]
            Circle().fill(Color.white.opacity(i % 3 == 0 ? 0.8 : 0.45))
              .frame(width: h * (i % 3 == 0 ? 0.008 : 0.005), height: h * (i % 3 == 0 ? 0.008 : 0.005))
              .offset(x: g.size.width * x, y: h * y)
          }
        }
        if aurora {
          ForEach(0..<3, id: \.self) { i in
            Ellipse().fill(LinearGradient(colors: [Color(hex: 0x6FE3B4, a: 0), Color(hex: 0x6FE3B4, a: 0.55), Color(hex: 0x9C8CF0, a: 0.45), Color(hex: 0x9C8CF0, a: 0)], startPoint: .leading, endPoint: .trailing))
              .frame(width: g.size.width * 1.1, height: h * 0.09)
              .rotationEffect(.degrees(-14 + Double(i) * 6))
              .offset(x: -g.size.width * 0.05, y: h * (0.16 + Double(i) * 0.07))
              .blur(radius: h * 0.025)
          }
        }
        Ridge(base: 0.42, amp: 0.08, seed: 1.3, end: 0.74).fill(p.ridges[0])
        fog(h, 0.38, 0.58)
        Ridge(base: 0.52, amp: 0.09, seed: 4.1, end: 0.74).fill(p.ridges[1])
        fog(h, 0.5, 0.68)
        Ridge(base: 0.62, amp: 0.06, seed: 7.9, end: 0.74).fill(p.ridges[2])
        LinearGradient(colors: p.lake, startPoint: .top, endPoint: .bottom)
          .frame(height: h * 0.27).offset(y: h * 0.73)
        fog(h, 0.68, 0.86)
      }
    }
  }
  func fog(_ h: CGFloat, _ a: CGFloat, _ b: CGFloat) -> some View {
    LinearGradient(colors: [p.fog.opacity(0), p.fog.opacity(p.fogA), p.fog.opacity(0)], startPoint: .top, endPoint: .bottom)
      .frame(height: h * (b - a)).offset(y: h * a)
  }
}

enum Mark { case lines, pen, marker }
enum AI { case none, tip, sky, both, aurora, nodes, scan, convert }

struct Sparkle: Shape {
  func path(in r: CGRect) -> Path {
    let c = CGPoint(x: r.midX, y: r.midY), R = r.width / 2, k = R * 0.18
    var p = Path()
    p.move(to: CGPoint(x: c.x, y: c.y - R))
    p.addQuadCurve(to: CGPoint(x: c.x + R, y: c.y), control: CGPoint(x: c.x + k, y: c.y - k))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + R), control: CGPoint(x: c.x + k, y: c.y + k))
    p.addQuadCurve(to: CGPoint(x: c.x - R, y: c.y), control: CGPoint(x: c.x - k, y: c.y + k))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - R), control: CGPoint(x: c.x - k, y: c.y - k))
    return p
  }
}

/// しっぽ付きの吹き出し(しっぽは右下、角ばった形)。体としっぽを1つの形にする。
struct Bubble: Shape {
  func path(in r: CGRect) -> Path {
    let tail = r.height * 0.28
    let body = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height - tail)
    let bodyPath = Path(roundedRect: body, cornerRadius: body.height * 0.2, style: .continuous)
    let x0 = body.maxX - body.width * 0.22
    var t = Path()
    t.move(to: CGPoint(x: x0 - body.width * 0.1, y: body.maxY - body.height * 0.2))
    t.addLine(to: CGPoint(x: x0 + body.width * 0.04, y: body.maxY - body.height * 0.2))
    t.addLine(to: CGPoint(x: x0 + body.width * 0.12, y: r.maxY))
    t.closeSubpath()
    return bodyPath.union(t)
  }
}

struct Glint: View {
  let size: CGFloat; var color: Color = Color(hex: 0xFFF4D6)
  var body: some View {
    ZStack {
      Circle().fill(RadialGradient(colors: [color.opacity(0.55), color.opacity(0)], center: .center, startRadius: 0, endRadius: size * 0.9))
        .frame(width: size * 1.8, height: size * 1.8)
      Sparkle().fill(color).frame(width: size, height: size)
    }
  }
}

struct Icon: View {
  let p: Palette; let mark: Mark; var dark = false; var tilt: Double = 0; var ai: AI = .none; var gradientInk = false; var extra = 0
  let S: CGFloat = 1024
  var body: some View {
    let sheetW = S * 0.5, sheetH = S * 0.6
    let shape = RoundedRectangle(cornerRadius: S * 0.07, style: .continuous)
    ZStack {
      Scene(p: p, aurora: ai == .aurora)
      ZStack {
        // ガラス: 景色を拡大・ぼかして映す。
        Scene(p: p, aurora: ai == .aurora).frame(width: S, height: S).scaleEffect(1.12).blur(radius: 18).saturation(1.3)
          .frame(width: sheetW, height: sheetH).clipped()
        shape.fill(Color.white.opacity(dark ? 0.1 : 0.32))
        shape.fill(LinearGradient(stops: [.init(color: .white.opacity(dark ? 0.16 : 0.45), location: 0),
          .init(color: .white.opacity(0), location: 0.5), .init(color: .white.opacity(dark ? 0.04 : 0.12), location: 1)],
          startPoint: .top, endPoint: .bottom))
        content(w: sheetW, h: sheetH)
        bottom(w: sheetW, h: sheetH)
        if ai == .scan {
          LinearGradient(colors: [Color(hex: 0x8FD3B8, a: 0), Color(hex: 0x8FD3B8, a: 0.45), Color(hex: 0xC9B8F2, a: 0)], startPoint: .top, endPoint: .bottom)
            .frame(height: sheetH * 0.22).offset(y: sheetH * 0.04)
          Rectangle().fill(Color(hex: 0xDFF7EC)).frame(height: S * 0.006).offset(y: sheetH * 0.12)
            .shadow(color: Color(hex: 0x8FD3B8), radius: S * 0.02)
        }
      }
      .frame(width: sheetW, height: sheetH)
      .clipShape(shape)
      .overlay(shape.strokeBorder(LinearGradient(colors: dark
          ? [.white.opacity(0.6), .white.opacity(0.12), .white.opacity(0.05), .white.opacity(0.3)]
          : [.white, .white.opacity(0.5), .white.opacity(0.15), .white.opacity(0.75)],
          startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: S * 0.008))
      .shadow(color: slate.opacity(dark ? 0.5 : 0.22), radius: S * 0.04, x: 0, y: S * 0.025)
      .rotationEffect(.degrees(tilt))
      .offset(y: -S * 0.02)
      if ai == .sky || ai == .both {
        Glint(size: S * 0.15).offset(x: S * 0.3, y: -S * 0.3)
        Glint(size: S * 0.06).offset(x: S * 0.4, y: -S * 0.17)
      }
      if ai == .tip || ai == .both {
        Glint(size: S * 0.11, color: Color(hex: 0xE8F6EF)).offset(x: S * 0.24, y: S * 0.02)
        Glint(size: S * 0.05, color: Color(hex: 0xE8F6EF)).offset(x: S * 0.31, y: -S * 0.07)
      }
    }
    .frame(width: S, height: S)
  }

  @ViewBuilder func bottom(w: CGFloat, h: CGFloat) -> some View {
    let mint = Color(hex: 0x9FE7C8), lav = Color(hex: 0xC4B5F7)
    switch extra {
    case 1:
      let pts: [CGPoint] = [(0.5,0.73),(0.3,0.8),(0.42,0.9),(0.62,0.88),(0.72,0.77),(0.2,0.9)].map { CGPoint(x: w * $0.0, y: h * $0.1) }
      ZStack {
        Path { p in for i in 1..<pts.count { p.move(to: pts[0]); p.addLine(to: pts[i]) }
          p.move(to: pts[1]); p.addLine(to: pts[5]); p.move(to: pts[2]); p.addLine(to: pts[3]); p.move(to: pts[3]); p.addLine(to: pts[4]) }
          .stroke(LinearGradient(colors: [mint.opacity(0.7), lav.opacity(0.7)], startPoint: .leading, endPoint: .trailing), lineWidth: S * 0.007)
        ForEach(0..<pts.count, id: \.self) { i in
          Circle().fill(i == 0 ? Color.white : (i % 2 == 0 ? mint : lav))
            .frame(width: S * (i == 0 ? 0.04 : 0.024), height: S * (i == 0 ? 0.04 : 0.024))
            .shadow(color: i % 2 == 0 ? mint : lav, radius: S * 0.015)
            .position(pts[i])
        }
      }.frame(width: w, height: h)
    case 2, 4:
      let bw = w * (extra == 4 ? 0.58 : 0.5), bh = h * (extra == 4 ? 0.27 : 0.23)
      ZStack {
        Bubble()
          .fill(LinearGradient(colors: [mint.opacity(0.45), lav.opacity(0.5)], startPoint: .topLeading, endPoint: .bottomTrailing))
        Bubble()
          .stroke(Color.white.opacity(0.5), lineWidth: S * 0.005)
        HStack(spacing: S * 0.026) {
          ForEach(0..<3, id: \.self) { i in Circle().fill(Color.white.opacity([0.95, 0.75, 0.55][i])).frame(width: S * 0.032, height: S * 0.032) }
        }.offset(y: -bh * 0.14)
      }
      .frame(width: bw, height: bh)
      .shadow(color: lav.opacity(0.5), radius: S * 0.02)
      .position(x: w * 0.55, y: h * 0.8)
    case 3:
      ZStack {
        Circle().stroke(mint.opacity(0.85), lineWidth: S * 0.008)
        Ellipse().stroke(mint.opacity(0.6), lineWidth: S * 0.006).frame(width: S * 0.065)
        Path { p in p.move(to: CGPoint(x: 0, y: S * 0.085)); p.addLine(to: CGPoint(x: S * 0.17, y: S * 0.085)) }.stroke(lav.opacity(0.7), lineWidth: S * 0.006)
        Path { p in p.move(to: CGPoint(x: S * 0.02, y: S * 0.045)); p.addLine(to: CGPoint(x: S * 0.15, y: S * 0.045)); p.move(to: CGPoint(x: S * 0.02, y: S * 0.125)); p.addLine(to: CGPoint(x: S * 0.15, y: S * 0.125)) }.stroke(lav.opacity(0.5), lineWidth: S * 0.005)
      }
      .frame(width: S * 0.17, height: S * 0.17).clipShape(Circle())
      .shadow(color: mint.opacity(0.6), radius: S * 0.02)
      .position(x: w * 0.5, y: h * 0.8)
    default: EmptyView()
    }
  }

  @ViewBuilder func content(w: CGFloat, h: CGFloat) -> some View {
    let ink = dark ? Color.white.opacity(0.85) : slate.opacity(0.78)
    let faint = dark ? Color.white.opacity(0.35) : slate.opacity(0.22)
    let bar = S * 0.034
    switch mark {
    case .lines:
      VStack(alignment: .leading, spacing: S * 0.045) {
        Capsule().fill(ink).frame(width: w * 0.5, height: bar)
        Capsule().fill(faint).frame(width: w * 0.68, height: bar)
        Capsule().fill(sage).frame(width: w * 0.56, height: bar)
        Capsule().fill(faint).frame(width: w * 0.62, height: bar)
        Capsule().fill(faint).frame(width: w * 0.4, height: bar)
      }.frame(width: w * 0.7, alignment: .leading)
    case .pen where ai == .nodes:
      ZStack {
        VStack(alignment: .leading, spacing: S * 0.05) {
          Capsule().fill(faint).frame(width: w * 0.6, height: bar)
          Capsule().fill(faint).frame(width: w * 0.68, height: bar)
          Spacer().frame(height: S * 0.13)
        }.frame(width: w * 0.7, alignment: .leading).offset(y: -h * 0.12)
        let pts: [CGPoint] = [(0.16,0.62),(0.27,0.5),(0.36,0.66),(0.47,0.54),(0.58,0.64),(0.7,0.52),(0.84,0.5)].map { CGPoint(x: w * $0.0, y: h * $0.1) }
        Path { p in p.move(to: pts[0]); for q in pts.dropFirst() { p.addLine(to: q) }
          p.move(to: pts[1]); p.addLine(to: pts[3]); p.move(to: pts[3]); p.addLine(to: pts[5]); p.move(to: pts[2]); p.addLine(to: pts[4]) }
          .stroke(Color(hex: 0x8FD3B8, a: 0.7), lineWidth: S * 0.008)
        ForEach(0..<pts.count, id: \.self) { i in
          Circle().fill(i % 2 == 0 ? Color(hex: 0xBFF0DA) : Color(hex: 0xD6CCFA))
            .frame(width: S * 0.03, height: S * 0.03)
            .shadow(color: Color(hex: 0x8FD3B8), radius: S * 0.015)
            .position(pts[i])
        }
      }.frame(width: w, height: h)
    case .pen where ai == .convert:
      ZStack(alignment: .topLeading) {
        Path { p in
          let y = h * 0.3
          p.move(to: CGPoint(x: w * 0.14, y: y))
          p.addCurve(to: CGPoint(x: w * 0.5, y: y - h * 0.01), control1: CGPoint(x: w * 0.24, y: y - h * 0.14), control2: CGPoint(x: w * 0.34, y: y + h * 0.12))
          p.addQuadCurve(to: CGPoint(x: w * 0.72, y: y - h * 0.05), control: CGPoint(x: w * 0.62, y: y - h * 0.12))
        }.stroke(sage, style: StrokeStyle(lineWidth: S * 0.024, lineCap: .round))
        Path { p in p.move(to: CGPoint(x: w * 0.44, y: h * 0.44)); p.addLine(to: CGPoint(x: w * 0.44, y: h * 0.54))
          p.move(to: CGPoint(x: w * 0.39, y: h * 0.5)); p.addLine(to: CGPoint(x: w * 0.44, y: h * 0.555)); p.addLine(to: CGPoint(x: w * 0.49, y: h * 0.5)) }
          .stroke(Color(hex: 0xC9B8F2), style: StrokeStyle(lineWidth: S * 0.012, lineCap: .round, lineJoin: .round))
        VStack(alignment: .leading, spacing: S * 0.04) {
          Capsule().fill(LinearGradient(colors: [Color(hex: 0x8FD3B8), Color(hex: 0xC9B8F2)], startPoint: .leading, endPoint: .trailing)).frame(width: w * 0.62, height: bar)
          Capsule().fill(ink).frame(width: w * 0.5, height: bar)
          Capsule().fill(faint).frame(width: w * 0.56, height: bar)
        }.offset(x: w * 0.14, y: h * 0.64)
      }.frame(width: w, height: h)
    case .pen:
      ZStack {
        VStack(alignment: .leading, spacing: S * 0.05) {
          Capsule().fill(faint).frame(width: w * 0.6, height: bar)
          Capsule().fill(faint).frame(width: w * 0.68, height: bar)
          Spacer().frame(height: S * 0.13)
        }.frame(width: w * 0.7, alignment: .leading).offset(y: -h * 0.12)
        Path { p in
          let y = h * 0.62
          p.move(to: CGPoint(x: w * 0.16, y: y))
          p.addCurve(to: CGPoint(x: w * 0.42, y: y - h * 0.02), control1: CGPoint(x: w * 0.24, y: y - h * 0.16), control2: CGPoint(x: w * 0.3, y: y + h * 0.12))
          p.addCurve(to: CGPoint(x: w * 0.7, y: y - h * 0.06), control1: CGPoint(x: w * 0.52, y: y - h * 0.15), control2: CGPoint(x: w * 0.58, y: y + h * 0.08))
          p.addQuadCurve(to: CGPoint(x: w * 0.84, y: y - h * 0.1), control: CGPoint(x: w * 0.78, y: y - h * 0.14))
        }.stroke(gradientInk
            ? AnyShapeStyle(LinearGradient(colors: [sage, Color(hex: 0x8FD3B8), Color(hex: 0xC9B8F2)], startPoint: .leading, endPoint: .trailing))
            : AnyShapeStyle(sage),
          style: StrokeStyle(lineWidth: S * 0.026, lineCap: .round, lineJoin: .round))
      }.frame(width: w, height: h)
    case .marker:
      VStack(alignment: .leading, spacing: S * 0.045) {
        Capsule().fill(ink).frame(width: w * 0.5, height: bar)
        Capsule().fill(faint).frame(width: w * 0.68, height: bar)
        ZStack(alignment: .leading) {
          RoundedRectangle(cornerRadius: S * 0.012).fill(Color(hex: 0xF2C14E, a: 0.75)).frame(width: w * 0.66, height: bar * 2.1)
          Capsule().fill(ink).frame(width: w * 0.52, height: bar).padding(.leading, w * 0.06)
        }
        Capsule().fill(faint).frame(width: w * 0.6, height: bar)
        Capsule().fill(faint).frame(width: w * 0.42, height: bar)
      }.frame(width: w * 0.72, alignment: .leading)
    }
  }
}

@MainActor func save(_ v: some View, _ name: String) {
  let r = ImageRenderer(content: v.frame(width: 1024, height: 1024))
  r.scale = 1
  guard let img = r.cgImage else { print("fail", name); return }
  let rep = NSBitmapImageRep(cgImage: img)
  try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: name))
  print("saved", name)
}

@MainActor func run() {
  save(Icon(p: nightNoMoon, mark: .pen, dark: true, tilt: -4, ai: .aurora, extra: 2), "e1_bubble.png")
  save(Icon(p: nightNoMoon, mark: .pen, dark: true, tilt: -4, ai: .aurora, extra: 4), "e2_bubble_big.png")
}

@main struct Main { @MainActor static func main() { run() } }
