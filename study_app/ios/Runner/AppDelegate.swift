import Flutter
import UIKit
import Vision
import VisionKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var liveTextChannel: FlutterMethodChannel?
  private var pencilInputChannel: FlutterMethodChannel?
  private var handwritingRecognitionChannel: FlutterMethodChannel?
  private var pencilInteraction: UIPencilInteraction?
  private var pencilInteractionBridge: PencilInteractionBridge?
  private var inkChannelBridge: InkChannelBridge?
  private var speechBridge: SpeechTranscriptionBridge?
  private let iosIntegrationBridge = IOSIntegrationBridge.shared

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let didLaunch = super.application(
      application,
      didFinishLaunchingWithOptions: launchOptions
    )
    if let shortcutItem = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem {
      iosIntegrationBridge.handle(shortcutItem: shortcutItem)
    }
    return didLaunch
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    iosIntegrationBridge.attach(
      to: engineBridge.applicationRegistrar.messenger()
    )

    let channel = FlutterMethodChannel(
      name: "study_app/live_text",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "open":
        self?.openLiveText(call: call, result: result)
      case "locateText":
        self?.locateText(call: call, result: result)
      case "recognizeLayout":
        TextLayoutRecognizer.recognize(call: call, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    liveTextChannel = channel

    let handwritingChannel = FlutterMethodChannel(
      name: "study_app/handwriting_recognition",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    handwritingChannel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "recognize" else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.recognizeHandwriting(call: call, result: result)
    }
    handwritingRecognitionChannel = handwritingChannel

    let pencilChannel = FlutterMethodChannel(
      name: "study_app/pencil_input",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    pencilChannel.setMethodCallHandler { call, result in
      guard call.method == "prefersPencilOnlyDrawing" else {
        result(FlutterMethodNotImplemented)
        return
      }
      if #available(iOS 14.0, *) {
        result(UIPencilInteraction.prefersPencilOnlyDrawing)
      } else {
        result(false)
      }
    }
    pencilInputChannel = pencilChannel

    // Apple Pencilの低遅延インク描画(InkOverlay.swift)。
    inkChannelBridge = InkChannelBridge(
      messenger: engineBridge.applicationRegistrar.messenger()
    )

    // 録音の文字起こし(SpeechTranscriptionBridge.swift)。
    speechBridge = SpeechTranscriptionBridge(
      messenger: engineBridge.applicationRegistrar.messenger()
    )

    let bridge = PencilInteractionBridge(channel: pencilChannel)
    pencilInteractionBridge = bridge
    installPencilInteraction(bridge, attemptsRemaining: 20)
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if iosIntegrationBridge.handle(url: url) { return true }
    return super.application(app, open: url, options: options)
  }

  override func application(
    _ application: UIApplication,
    performActionFor shortcutItem: UIApplicationShortcutItem,
    completionHandler: @escaping (Bool) -> Void
  ) {
    if iosIntegrationBridge.handle(shortcutItem: shortcutItem) {
      completionHandler(true)
      return
    }
    super.application(
      application,
      performActionFor: shortcutItem,
      completionHandler: completionHandler
    )
  }

  /// FlutterのルートViewが生成された後にUIPencilInteractionを取り付ける。
  private func installPencilInteraction(
    _ bridge: PencilInteractionBridge,
    attemptsRemaining: Int
  ) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      guard let view = Self.topViewController()?.view else {
        guard attemptsRemaining > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
          self?.installPencilInteraction(
            bridge,
            attemptsRemaining: attemptsRemaining - 1
          )
        }
        return
      }
      let interaction = UIPencilInteraction()
      interaction.delegate = bridge
      view.addInteraction(interaction)
      self.pencilInteraction = interaction
    }
  }

  private func openLiveText(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard #available(iOS 16.0, *), ImageAnalyzer.isSupported else {
      result(FlutterError(
        code: "unsupported",
        message: "この端末はテキスト認識表示に対応していません。",
        details: nil
      ))
      return
    }
    guard
      let arguments = call.arguments as? [String: Any],
      let typedData = arguments["image"] as? FlutterStandardTypedData,
      let image = UIImage(data: typedData.data)
    else {
      result(FlutterError(
        code: "invalid_image",
        message: "プリント画像を読み込めませんでした。",
        details: nil
      ))
      return
    }
    guard let presenter = Self.topViewController() else {
      result(FlutterError(
        code: "presentation_failed",
        message: "テキスト認識画面を開けませんでした。",
        details: nil
      ))
      return
    }

    let title = arguments["title"] as? String ?? "テキスト認識"
    let controller = LiveTextViewController(
      image: image,
      documentTitle: title,
      completion: result
    )
    let navigation = UINavigationController(rootViewController: controller)
    navigation.modalPresentationStyle = .fullScreen
    presenter.present(navigation, animated: true)
  }

  /// 単語帳へ保存した語句がページ画像のどこにあるかをVisionで特定する。
  /// 戻り値は画像左上原点の0〜1正規化矩形。
  private func locateText(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let arguments = call.arguments as? [String: Any],
      let typedData = arguments["image"] as? FlutterStandardTypedData,
      let target = arguments["text"] as? String,
      !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let image = UIImage(data: typedData.data),
      let cgImage = image.cgImage
    else {
      result(FlutterError(
        code: "invalid_arguments",
        message: "単語の位置を検索できませんでした。",
        details: nil
      ))
      return
    }

    DispatchQueue.global(qos: .userInitiated).async {
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.usesLanguageCorrection = true
      request.recognitionLanguages = ["ja-JP", "en-US"]
      do {
        try VNImageRequestHandler(cgImage: cgImage, options: [:])
          .perform([request])
        var bestRect: CGRect?
        var bestScore = -Double.infinity
        for observation in request.results ?? [] {
          for candidate in observation.topCandidates(3) {
            guard let range = candidate.string.range(
              of: target,
              options: [.caseInsensitive, .diacriticInsensitive]
            ) else { continue }
            guard let boxObservation = try candidate.boundingBox(for: range)
            else { continue }
            let box = boxObservation.boundingBox
            let extraLength = max(0, candidate.string.count - target.count)
            let score = Double(candidate.confidence) - Double(extraLength) * 0.002
            if score > bestScore {
              bestScore = score
              bestRect = box
            }
          }
        }
        DispatchQueue.main.async {
          guard let box = bestRect else {
            result(nil)
            return
          }
          result([
            "left": box.minX,
            "top": 1.0 - box.maxY,
            "width": box.width,
            "height": box.height,
          ])
        }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(
            code: "recognition_failed",
            message: "単語の位置を認識できませんでした。",
            details: error.localizedDescription
          ))
        }
      }
    }
  }

  private func recognizeHandwriting(
    call: FlutterMethodCall,
    result: @escaping FlutterResult
  ) {
    guard
      let typedData = call.arguments as? FlutterStandardTypedData,
      let image = UIImage(data: typedData.data),
      let cgImage = image.cgImage
    else {
      result(FlutterError(
        code: "invalid_image",
        message: "手書き画像を読み込めませんでした。",
        details: nil
      ))
      return
    }

    DispatchQueue.global(qos: .userInitiated).async {
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.usesLanguageCorrection = true
      let preferredLanguages = ["ja-JP", "en-US"]
      if let supportedLanguages = try? VNRecognizeTextRequest
        .supportedRecognitionLanguages(for: .accurate, revision: request.revision)
      {
        let availableLanguages = preferredLanguages.filter(supportedLanguages.contains)
        request.recognitionLanguages = availableLanguages.isEmpty
          ? Array(supportedLanguages.prefix(1))
          : availableLanguages
      }
      do {
        try VNImageRequestHandler(cgImage: cgImage).perform([request])
        let text = (request.results ?? [])
          .compactMap { $0.topCandidates(1).first?.string }
          .joined(separator: "\n")
        DispatchQueue.main.async { result(text) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(
            code: "recognition_failed",
            message: "手書きを認識できませんでした。",
            details: error.localizedDescription
          ))
        }
      }
    }
  }

  private static func topViewController() -> UIViewController? {
    let root = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
      .first(where: { $0.isKeyWindow })?
      .rootViewController
    return topViewController(from: root)
  }

  private static func topViewController(from controller: UIViewController?) -> UIViewController? {
    if let presented = controller?.presentedViewController {
      return topViewController(from: presented)
    }
    if let navigation = controller as? UINavigationController {
      return topViewController(from: navigation.visibleViewController)
    }
    if let tabs = controller as? UITabBarController {
      return topViewController(from: tabs.selectedViewController)
    }
    return controller
  }
}

/// Apple Pencil ProのスクイーズとApple PencilのダブルタップをFlutterへ渡す。
private final class PencilInteractionBridge: NSObject, UIPencilInteractionDelegate {
  private let channel: FlutterMethodChannel

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
  }

  // iOS 17.4以前のApple Pencilダブルタップ。
  func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
    send(
      gesture: "doubleTap",
      preferredAction: actionName(UIPencilInteraction.preferredTapAction),
      hoverLocation: nil
    )
  }

  @available(iOS 17.5, *)
  func pencilInteraction(
    _ interaction: UIPencilInteraction,
    didReceiveTap tap: UIPencilInteraction.Tap
  ) {
    send(
      gesture: "doubleTap",
      preferredAction: actionName(UIPencilInteraction.preferredTapAction),
      hoverLocation: tap.hoverPose?.location
    )
  }

  @available(iOS 17.5, *)
  func pencilInteraction(
    _ interaction: UIPencilInteraction,
    didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze
  ) {
    // スクイーズは連続イベントも届くため、1回の操作につき終了時だけ反応する。
    guard squeeze.phase == .ended else { return }
    send(
      gesture: "squeeze",
      preferredAction: actionName(UIPencilInteraction.preferredSqueezeAction),
      hoverLocation: squeeze.hoverPose?.location
    )
  }

  private func send(
    gesture: String,
    preferredAction: String,
    hoverLocation: CGPoint?
  ) {
    var arguments: [String: Any] = [
      "gesture": gesture,
      "preferredAction": preferredAction,
    ]
    if let hoverLocation {
      arguments["x"] = hoverLocation.x
      arguments["y"] = hoverLocation.y
    }
    channel.invokeMethod("interaction", arguments: arguments)
  }

  private func actionName(_ action: UIPencilPreferredAction) -> String {
    if #available(iOS 17.5, *) {
      switch action {
      case .ignore: return "ignore"
      case .switchEraser: return "switchEraser"
      case .switchPrevious: return "switchPrevious"
      case .showColorPalette: return "showColorPalette"
      case .showInkAttributes: return "showInkAttributes"
      case .showContextualPalette: return "showContextualPalette"
      case .runSystemShortcut: return "runSystemShortcut"
      @unknown default: return "default"
      }
    }
    if #available(iOS 16.0, *) {
      switch action {
      case .ignore: return "ignore"
      case .switchEraser: return "switchEraser"
      case .switchPrevious: return "switchPrevious"
      case .showColorPalette: return "showColorPalette"
      case .showInkAttributes: return "showInkAttributes"
      default: return "default"
      }
    }
    switch action {
    case .ignore: return "ignore"
    case .switchEraser: return "switchEraser"
    case .switchPrevious: return "switchPrevious"
    case .showColorPalette: return "showColorPalette"
    default: return "default"
    }
  }
}

@available(iOS 16.0, *)
private final class LiveTextViewController: UIViewController, UIScrollViewDelegate {
  private let image: UIImage
  private let documentTitle: String
  private var completion: FlutterResult?
  private let analyzer = ImageAnalyzer()
  private let interaction = ImageAnalysisInteraction()
  private let scrollView = UIScrollView()
  private let imageView = UIImageView()
  private let activityIndicator = UIActivityIndicatorView(style: .large)
  private let statusLabel = UILabel()

  init(image: UIImage, documentTitle: String, completion: @escaping FlutterResult) {
    self.image = image
    self.documentTitle = documentTitle
    self.completion = completion
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = "テキスト認識"
    view.backgroundColor = .systemBackground
    navigationItem.prompt = documentTitle
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .close,
      target: self,
      action: #selector(close)
    )
    if #available(iOS 17.0, *) {
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        title: "単語帳に追加",
        style: .done,
        target: self,
        action: #selector(addToVocabulary)
      )
    }

    configureImageView()
    configureStatusView()
    analyzeImage()
  }

  private func configureImageView() {
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.delegate = self
    scrollView.minimumZoomScale = 1
    scrollView.maximumZoomScale = 5
    scrollView.showsHorizontalScrollIndicator = true
    scrollView.showsVerticalScrollIndicator = true
    view.addSubview(scrollView)

    imageView.translatesAutoresizingMaskIntoConstraints = false
    imageView.image = image
    imageView.contentMode = .scaleAspectFit
    imageView.isUserInteractionEnabled = true
    imageView.addInteraction(interaction)
    scrollView.addSubview(imageView)

    let aspectRatio = max(image.size.height / max(image.size.width, 1), 0.1)
    NSLayoutConstraint.activate([
      scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
      imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
      imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
      imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
      imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
      imageView.heightAnchor.constraint(equalTo: imageView.widthAnchor, multiplier: aspectRatio),
    ])

    interaction.preferredInteractionTypes = [.textSelection, .dataDetectors]
    interaction.allowLongPressForDataDetectorsInTextMode = true
  }

  private func configureStatusView() {
    activityIndicator.translatesAutoresizingMaskIntoConstraints = false
    activityIndicator.startAnimating()
    view.addSubview(activityIndicator)

    statusLabel.translatesAutoresizingMaskIntoConstraints = false
    statusLabel.text = "文字を認識しています…"
    statusLabel.textAlignment = .center
    statusLabel.textColor = .secondaryLabel
    statusLabel.font = .preferredFont(forTextStyle: .callout)
    view.addSubview(statusLabel)

    NSLayoutConstraint.activate([
      activityIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      activityIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      statusLabel.topAnchor.constraint(equalTo: activityIndicator.bottomAnchor, constant: 12),
      statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
    ])
  }

  private func analyzeImage() {
    var configuration = ImageAnalyzer.Configuration([.text])
    configuration.locales = ["ja-JP", "en-US"]

    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let analysis = try await analyzer.analyze(image, configuration: configuration)
        interaction.analysis = analysis
        activityIndicator.stopAnimating()
        statusLabel.isHidden = analysis.hasResults(for: .text)
        if !statusLabel.isHidden {
          statusLabel.text = "このページから文字を認識できませんでした"
        }
      } catch {
        activityIndicator.stopAnimating()
        statusLabel.text = "文字認識に失敗しました"
      }
    }
  }

  func viewForZooming(in scrollView: UIScrollView) -> UIView? {
    imageView
  }

  @objc private func close() {
    finish(with: nil)
  }

  @objc private func addToVocabulary() {
    guard #available(iOS 17.0, *) else { return }
    let selected = interaction.selectedText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !selected.isEmpty else {
      let alert = UIAlertController(
        title: "文字を選択してください",
        message: "画像内の単語を長押しして選択してから、もう一度追加してください。",
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: "OK", style: .default))
      present(alert, animated: true)
      return
    }
    finish(with: selected)
  }

  private func finish(with selectedText: String?) {
    guard let completion else { return }
    self.completion = nil
    dismiss(animated: true) {
      completion(selectedText)
    }
  }
}
