import Cocoa
import FlutterMacOS

final class PaperBaseFileOpener {
  static let shared = PaperBaseFileOpener()

  private var channel: FlutterMethodChannel?
  private var ready = false
  private var pending: [String] = []

  private init() {}

  func attach(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "paperbase/platform", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if call.method == "ready" {
        self.ready = true
        result(nil)
        self.flush()
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = ch
  }

  func enqueue(_ paths: [String]) {
    let accepted = paths.filter {
      let lower = $0.lowercased()
      return lower.hasSuffix(".pdf") || lower.hasSuffix(".bib")
    }
    guard !accepted.isEmpty else { return }
    pending.append(contentsOf: accepted)
    flush()
  }

  private func flush() {
    guard ready, let channel = channel, !pending.isEmpty else { return }
    let batch = pending
    pending.removeAll()
    channel.invokeMethod("openFiles", arguments: batch)
  }
}

@main
class AppDelegate: FlutterAppDelegate {
  override func application(_ sender: NSApplication, open urls: [URL]) {
    let paths = urls.filter(\.isFileURL).map(\.path)
    PaperBaseFileOpener.shared.enqueue(paths)
  }

  override func application(_ sender: NSApplication, openFile filename: String) -> Bool {
    let lower = filename.lowercased()
    guard lower.hasSuffix(".pdf") || lower.hasSuffix(".bib") else { return false }
    PaperBaseFileOpener.shared.enqueue([filename])
    return true
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
