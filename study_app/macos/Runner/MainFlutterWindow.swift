import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var speechBridge: SpeechTranscriptionBridge?
  private var pdfRenderer: PdfPageRenderer?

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

    super.awakeFromNib()
  }
}
