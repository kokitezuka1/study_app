import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var speechBridge: SpeechTranscriptionBridge?
  private var pdfRenderer: PdfPageRenderer?
  private var clipboardChannel: FlutterMethodChannel?
  private var liveTextChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    // 録音の文字起こし(SpeechTranscriptionBridge.swift)。
    speechBridge = SpeechTranscriptionBridge(
      messenger: flutterViewController.engine.binaryMessenger)
    // PDFの取り込み(PdfPageRenderer.swift)。
    pdfRenderer = PdfPageRenderer(
      messenger: flutterViewController.engine.binaryMessenger)

    // ページ画像の文字認識(行ごとの文字・位置・大きさ。目次づくりで使う。TextLayoutRecognizer.swift)。
    let liveText = FlutterMethodChannel(
      name: "study_app/live_text",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    liveText.setMethodCallHandler { call, result in
      switch call.method {
      case "recognizeLayout":
        TextLayoutRecognizer.recognize(call: call, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    liveTextChannel = liveText

    // ほかのアプリでコピーした画像を、ノートに貼り付ける(画像メモ)。
    let clipboard = FlutterMethodChannel(
      name: "study_app/clipboard_image",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    clipboard.setMethodCallHandler { call, result in
      let board = NSPasteboard.general
      switch call.method {
      case "hasImage":
        result(board.canReadObject(forClasses: [NSImage.self], options: nil))
      case "image":
        guard
          let image = board.readObjects(forClasses: [NSImage.self], options: nil)?.first
            as? NSImage,
          let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:])
        else {
          result(nil)
          return
        }
        result(FlutterStandardTypedData(bytes: png))
      case "setImage":
        guard let data = call.arguments as? FlutterStandardTypedData,
          let image = NSImage(data: data.data)
        else {
          result(false)
          return
        }
        board.clearContents()
        result(board.writeObjects([image]))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    clipboardChannel = clipboard

    super.awakeFromNib()
  }
}
