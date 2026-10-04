// HTMLファイルを、MacのWebKitで印刷してA4のPDFにする(ページ分けあり)。
// 使い方: swift html_to_pdf.swift <入力.html> <出力.pdf>
import AppKit
import WebKit

final class Printer: NSObject, WKNavigationDelegate {
  let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 794, height: 1123))
  let output: URL

  init(input: URL, output: URL) {
    self.output = output
    super.init()
    web.navigationDelegate = self
    web.loadFileURL(input, allowingReadAccessTo: input.deletingLastPathComponent())
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.print() }
  }

  func print() {
    let info = NSPrintInfo()
    info.paperSize = NSSize(width: 595.2, height: 841.8)
    info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0
    info.horizontalPagination = .fit
    info.verticalPagination = .automatic
    info.jobDisposition = .save
    info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = output
    let op = web.printOperation(with: info)
    op.showsPrintPanel = false
    op.showsProgressPanel = false
    op.view?.frame = NSRect(x: 0, y: 0, width: 595, height: 842)
    op.runModal(for: NSWindow(), delegate: self, didRun: #selector(done), contextInfo: nil)
  }

  @objc func done() { exit(0) }
}

let args = CommandLine.arguments
let app = NSApplication.shared
let printer = Printer(input: URL(fileURLWithPath: args[1]), output: URL(fileURLWithPath: args[2]))
DispatchQueue.main.asyncAfter(deadline: .now() + 120) { exit(2) }
app.run()
_ = printer
