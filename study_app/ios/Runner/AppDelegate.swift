import Flutter
import UIKit
import Vision
import VisionKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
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

  /// iPadではウィンドウごとにFlutterの中身(エンジン)が作られ、そのたびに呼ばれる。
  /// エンジンごとの部品は WindowHub が、そのウィンドウと一緒に持つ。
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()
    // このエンジンのウィンドウの画面(WindowHub が入れる)。複数ウィンドウのとき、
    // 「調べる」などは押したウィンドウに出す(キーウィンドウとは限らない)。
    let ink = InkChannelBridge(messenger: messenger)
    let presenter = { Self.topViewController(from: ink.hostController) ?? Self.topViewController() }
    let channel = FlutterMethodChannel(
      name: "study_app/live_text",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "open":
        self?.openLiveText(call: call, presenter: presenter(), result: result)
      case "locateText":
        self?.locateText(call: call, result: result)
      case "recognizeLayout":
        TextLayoutRecognizer.recognize(call: call, result: result)
      case "lookUp":
        LookUpPresenter.shared.lookUp(call: call, presenter: presenter(), result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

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

    // ほかのアプリでコピーした画像を、ノートに貼り付ける(画像メモ)。
    let clipboardChannel = FlutterMethodChannel(
      name: "study_app/clipboard_image",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    clipboardChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "hasImage":
        // 中身は読まない(「ペーストを許可」の確認を出さない)。
        result(UIPasteboard.general.hasImages)
      case "image":
        guard let image = UIPasteboard.general.image else {
          result(nil)
          return
        }
        let hasAlpha: Bool = {
          guard let alpha = image.cgImage?.alphaInfo else { return false }
          return ![.none, .noneSkipFirst, .noneSkipLast].contains(alpha)
        }()
        let data = hasAlpha ? image.pngData() : image.jpegData(compressionQuality: 0.9)
        result(data.map { FlutterStandardTypedData(bytes: $0) })
      case "setImage":
        // 選んだ範囲のPNGをシステムのクリップボードへ(ほかのアプリへ貼れる)。
        guard let data = call.arguments as? FlutterStandardTypedData,
          let image = UIImage(data: data.data)
        else {
          result(false)
          return
        }
        UIPasteboard.general.image = image
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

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

    WindowHub.shared.engineInitialized(
      EngineParts(
        channels: [channel, handwritingChannel, pencilChannel],
        // Apple Pencilの低遅延インク描画(InkOverlay.swift)。
        ink: ink,
        // 録音の文字起こし(SpeechTranscriptionBridge.swift)。
        speech: SpeechTranscriptionBridge(messenger: messenger),
        // PDFの取り込み(PdfPageRenderer.swift)。
        pdf: PdfPageRenderer(messenger: messenger),
        pencil: PencilInteractionBridge(channel: pencilChannel),
        integration: iosIntegrationBridge.makeChannel(messenger: messenger),
        drop: ImageDropBridge(messenger: messenger)
      ))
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

  private func openLiveText(call: FlutterMethodCall, presenter: UIViewController?, result: @escaping FlutterResult) {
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
    guard let presenter else {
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

  static func topViewController() -> UIViewController? {
    let root = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
      .first(where: { $0.isKeyWindow })?
      .rootViewController
    return topViewController(from: root)
  }

  static func topViewController(from controller: UIViewController?) -> UIViewController? {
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

/// ほかのアプリ(写真・ファイル・Safariなど)からページへドラッグした画像を受け取り、
/// 落とした位置と一緒にFlutterへ渡す。Flutter側(document_screen.dart)がページに画像を置く。
final class ImageDropBridge: NSObject, UIDropInteractionDelegate {
  private let channel: FlutterMethodChannel
  weak var view: UIView?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "study_app/drop", binaryMessenger: messenger)
  }

  func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
    session.canLoadObjects(ofClass: UIImage.self)
  }

  func dropInteraction(
    _ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession
  ) -> UIDropProposal {
    UIDropProposal(operation: .copy)
  }

  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
    let point = session.location(in: view ?? interaction.view ?? UIView())
    let group = DispatchGroup()
    var images: [Int: FlutterStandardTypedData] = [:]
    for (i, item) in session.items.enumerated()
    where item.itemProvider.canLoadObject(ofClass: UIImage.self) {
      group.enter()
      item.itemProvider.loadObject(ofClass: UIImage.self) { object, _ in
        // HEICなども、Flutterで読めるJPEG(透過があればPNG)にして渡す。
        if let image = object as? UIImage {
          let hasAlpha: Bool = {
            guard let alpha = image.cgImage?.alphaInfo else { return false }
            return ![.none, .noneSkipFirst, .noneSkipLast].contains(alpha)
          }()
          let data = hasAlpha ? image.pngData() : image.jpegData(compressionQuality: 0.9)
          DispatchQueue.main.async {
            if let data { images[i] = FlutterStandardTypedData(bytes: data) }
            group.leave()
          }
        } else {
          DispatchQueue.main.async { group.leave() }
        }
      }
    }
    group.notify(queue: .main) { [weak self] in
      let list = images.keys.sorted().compactMap { images[$0] }
      guard !list.isEmpty else { return }
      self?.channel.invokeMethod(
        "dropImages", arguments: ["x": Double(point.x), "y": Double(point.y), "images": list])
    }
  }
}

/// 選んだ文字を、iOSの「調べる」(辞書・Siriの知識・Webサイト)で表示する。
/// 選択範囲の位置に見えない文字欄を置き、その文字欄の「調べる」を呼ぶ。
/// それができないiOSでは、辞書だけの画面を出す。
final class LookUpPresenter {
  static let shared = LookUpPresenter()
  private var anchor: UITextView?

  func lookUp(call: FlutterMethodCall, presenter: UIViewController?, result: @escaping FlutterResult) {
    guard
      let args = call.arguments as? [String: Any],
      let text = args["text"] as? String,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let presenter,
      let host = presenter.view
    else {
      result("unavailable")
      return
    }
    let rect = CGRect(
      x: args["x"] as? Double ?? 0, y: args["y"] as? Double ?? 0,
      width: max(args["width"] as? Double ?? 1, 1), height: max(args["height"] as? Double ?? 1, 1))
    let local = host.convert(rect, from: nil)

    anchor?.resignFirstResponder()
    anchor?.removeFromSuperview()
    let field = UITextView(frame: local)
    field.text = text
    field.isEditable = false
    field.isScrollEnabled = false
    field.backgroundColor = .clear
    field.textColor = .clear
    field.tintColor = .clear
    field.font = .systemFont(ofSize: max(8, min(local.height * 0.7, 40)))
    field.textContainerInset = .zero
    host.addSubview(field)
    anchor = field
    field.selectedRange = NSRange(location: 0, length: (text as NSString).length)

    // 文字欄を選択中の状態にしてから「調べる」を呼ぶ(UITextViewでは _define: が「調べる」)。
    // 複数ウィンドウでは、このウィンドウを先にキーにしないと選択状態にならない。
    host.window?.makeKey()
    _ = field.becomeFirstResponder()
    field.selectedRange = NSRange(location: 0, length: (text as NSString).length)
    let selector = NSSelectorFromString("_define:")
    if field.responds(to: selector), field.canPerformAction(selector, withSender: nil) {
      // 選択が反映されるのを1拍待ってから呼ぶ。
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
        field.perform(selector, with: nil)
        // 出たあとは文字欄を隠す(選択のつまみを見せず、ページへのタッチも妨げない)。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
          field.isHidden = true
          self?.removeWhenClosed(field, presenter: presenter)
        }
      }
      result("system")
      return
    }
    field.removeFromSuperview()
    anchor = nil
    let dictionary = UIReferenceLibraryViewController(term: text)
    dictionary.modalPresentationStyle = .popover
    dictionary.popoverPresentationController?.sourceView = host
    dictionary.popoverPresentationController?.sourceRect = local
    presenter.present(dictionary, animated: true)
    result("dictionary")
  }

  /// 「調べる」が閉じたら、見えない文字欄を片付ける。
  private func removeWhenClosed(_ field: UITextView, presenter: UIViewController) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
      guard self?.anchor === field else { return }
      if presenter.presentedViewController != nil {
        self?.removeWhenClosed(field, presenter: presenter)
        return
      }
      field.resignFirstResponder()
      field.removeFromSuperview()
      self?.anchor = nil
    }
  }
}

/// Apple Pencil ProのスクイーズとApple PencilのダブルタップをFlutterへ渡す。
final class PencilInteractionBridge: NSObject, UIPencilInteractionDelegate {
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
