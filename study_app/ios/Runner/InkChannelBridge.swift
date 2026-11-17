import Flutter
import UIKit

/// Dartの NativeInkBridge(lib/ink/native_ink_bridge.dart)とネイティブ描画をつなぐ。
final class InkChannelBridge {
  private let channel: FlutterMethodChannel
  private let controller = InkOverlayController()

  /// このエンジンを表示しているFlutterの画面(iPadではウィンドウごとに別)。
  weak var hostController: FlutterViewController?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "study_app/ink", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    controller.onStrokeEnded = { [weak self] stroke in
      self?.sendStrokeEnded(stroke)
    }
    controller.onBegan = { [weak self] id, time in
      self?.channel.invokeMethod("began", arguments: ["id": id, "t": time])
    }
    controller.onDeclined = { [weak self] time, reason in
      self?.channel.invokeMethod("declined", arguments: ["t": time, "reason": reason])
    }
    controller.onCancelled = { [weak self] id in
      self?.channel.invokeMethod("cancelled", arguments: ["id": id])
    }
    controller.onHold = { [weak self] id, points in
      self?.channel.invokeMethod(
        "hold",
        arguments: [
          "id": id,
          "points": Self.typedData(points.flatMap { [$0.x, $0.y] }),
        ])
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "configure":
      guard attachIfNeeded() else {
        result(false)
        return
      }
      configure(args)
      result(true)
    case "perf":
      InkPerf.enabled = args["enabled"] as? Bool ?? false
      result(nil)
    case "commit":
      if let id = args["id"] as? String { controller.commit(id: id) }
      result(nil)
    case "reject":
      if let id = args["id"] as? String { controller.reject(id: id) }
      result(nil)
    case "showShape":
      guard let id = args["id"] as? String,
        let data = args["points"] as? FlutterStandardTypedData
      else {
        result(nil)
        return
      }
      let flat = Self.doubles(data)
      let points = stride(from: 0, to: flat.count - 1, by: 2).map {
        InkPoint(x: flat[$0], y: flat[$0 + 1])
      }
      controller.showShape(
        id: id, points: points, closed: args["closed"] as? Bool ?? false,
        alpha: (args["alpha"] as? NSNumber)?.doubleValue)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func configure(_ args: [String: Any]) {
    if let pen = args["pen"] as? [String: Any] {
      var config = InkPenConfig()
      if let color = pen["color"] as? NSNumber {
        let argb = color.uint32Value
        config.color = UIColor(
          red: CGFloat((argb >> 16) & 0xFF) / 255,
          green: CGFloat((argb >> 8) & 0xFF) / 255,
          blue: CGFloat(argb & 0xFF) / 255,
          alpha: CGFloat((argb >> 24) & 0xFF) / 255)
      }
      config.width = (pen["width"] as? NSNumber)?.doubleValue ?? config.width
      config.sensitivity = (pen["sensitivity"] as? NSNumber)?.doubleValue ?? 0
      config.pressureGain = (pen["pressureGain"] as? NSNumber)?.doubleValue ?? 1
      config.sharpness = (pen["sharpness"] as? NSNumber)?.doubleValue ?? 0
      config.stabilization = (pen["stabilization"] as? NSNumber)?.doubleValue ?? 0
      config.pattern = InkPattern(rawValue: pen["pattern"] as? String ?? "") ?? .solid
      config.holdToShape = pen["holdToShape"] as? Bool ?? true
      config.blend = pen["blend"] as? String ?? "normal"
      controller.pen = config
    }

    if let viewport = args["viewport"] as? [String: Any],
      let clip = Self.doubles(viewport["clip"]),
      let board = Self.doubles(viewport["board"]),
      clip.count == 4, board.count == 4
    {
      let exclusions = (viewport["exclusions"] as? [[NSNumber]] ?? []).compactMap {
        r -> CGRect? in
        guard r.count == 4 else { return nil }
        return CGRect(
          x: r[0].doubleValue, y: r[1].doubleValue, width: r[2].doubleValue,
          height: r[3].doubleValue)
      }
      controller.updateViewport(
        InkViewport(
          originX: (viewport["originX"] as? NSNumber)?.doubleValue ?? 0,
          originY: (viewport["originY"] as? NSNumber)?.doubleValue ?? 0,
          scale: (viewport["scale"] as? NSNumber)?.doubleValue ?? 1,
          clip: CGRect(x: clip[0], y: clip[1], width: clip[2], height: clip[3]),
          board: CGRect(x: board[0], y: board[1], width: board[2] - board[0], height: board[3] - board[1]),
          exclusions: exclusions))
    } else {
      controller.updateViewport(nil)
    }
    controller.enabled = (args["enabled"] as? Bool ?? false) && controller.viewport != nil
  }

  private func sendStrokeEnded(_ stroke: InkStrokeResult) {
    // 画像座標を画面の位置へ戻すための対応(見開きで、線を左右のページへ分けるのに使う)。
    let viewport = stroke.viewport
    channel.invokeMethod(
      "strokeEnded",
      arguments: [
        "originX": viewport.originX,
        "originY": viewport.originY,
        "scale": viewport.scale,
        "id": stroke.id,
        "began": stroke.began,
        "points": Self.typedData(stroke.centerline.flatMap { [$0.x, $0.y] }),
        "pressures": Self.typedData(stroke.centerline.map { $0.p }),
        "width": stroke.width,
        "spacing": stroke.spacing,
        "snapped": stroke.snapped,
      ])
  }

  /// FlutterのルートViewへ、描画用の透明ビューと入力の受け口を取り付ける。
  private func attachIfNeeded() -> Bool {
    guard let view = hostController?.viewIfLoaded else {
      return controller.hostView != nil
    }
    // 閉じたウィンドウの画面が別のウィンドウで使われることもあるので、毎回確かめる。
    controller.attach(to: view)
    return true
  }

  private static func typedData(_ values: [Double]) -> FlutterStandardTypedData {
    FlutterStandardTypedData(float64: values.withUnsafeBufferPointer { Data(buffer: $0) })
  }

  private static func doubles(_ data: FlutterStandardTypedData) -> [Double] {
    data.data.withUnsafeBytes { raw in
      (0..<(raw.count / MemoryLayout<Double>.size)).map { i in
        raw.loadUnaligned(fromByteOffset: i * MemoryLayout<Double>.size, as: Double.self)
      }
    }
  }

  private static func doubles(_ value: Any?) -> [Double]? {
    if let data = value as? FlutterStandardTypedData { return doubles(data) }
    return (value as? [NSNumber])?.map { $0.doubleValue }
  }
}
