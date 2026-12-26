import AVFoundation
import Cocoa
import FlutterMacOS

final class PaperBaseFileOpener {
  static let shared = PaperBaseFileOpener()

  private var channel: FlutterMethodChannel?
  private var ready = false
  private var pending: [String] = []
  private var recorder: AVAudioRecorder?
  private var recordingUrl: URL?
  private var readOffset: UInt64 = 44

  private init() {}

  func attach(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "paperbase/platform", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "ready":
        self.ready = true
        result(nil)
        self.flush()
      case "startVoiceCapture":
        self.startVoiceCapture(result: result)
      case "pollVoiceCapture":
        result(self.pollVoiceCapture())
      case "stopVoiceCapture":
        result(self.stopVoiceCapture())
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = ch
  }

  private func startVoiceCapture(result: @escaping FlutterResult) {
    AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
      DispatchQueue.main.async {
        guard let self = self, granted else {
          result(false)
          return
        }
        _ = self.stopVoiceCapture()
        let url = FileManager.default.temporaryDirectory
          .appendingPathComponent("paperbase_voice_\(UUID().uuidString).wav")
        let settings: [String: Any] = [
          AVFormatIDKey: Int(kAudioFormatLinearPCM),
          AVSampleRateKey: 16000.0,
          AVNumberOfChannelsKey: 1,
          AVLinearPCMBitDepthKey: 16,
          AVLinearPCMIsBigEndianKey: false,
          AVLinearPCMIsFloatKey: false,
        ]
        do {
          let rec = try AVAudioRecorder(url: url, settings: settings)
          rec.isMeteringEnabled = true
          guard rec.prepareToRecord(), rec.record() else {
            result(false)
            return
          }
          self.recorder = rec
          self.recordingUrl = url
          self.readOffset = 44
          result(true)
        } catch {
          result(false)
        }
      }
    }
  }

  private func pollVoiceCapture() -> [String: Any] {
    guard let rec = recorder, rec.isRecording else {
      return ["pcm": FlutterStandardTypedData(bytes: Data()), "level": 0.0]
    }
    rec.updateMeters()
    let db = Double(rec.averagePower(forChannel: 0))
    let normalized = max(0.0, min(1.0, (db + 50.0) / 45.0))
    let chunk = readNewPcmBytes()
    return [
      "pcm": FlutterStandardTypedData(bytes: chunk),
      "level": normalized,
    ]
  }

  private func stopVoiceCapture() -> FlutterStandardTypedData {
    recorder?.stop()
    recorder = nil
    let tail = readNewPcmBytes()
    if let url = recordingUrl {
      try? FileManager.default.removeItem(at: url)
    }
    recordingUrl = nil
    readOffset = 44
    return FlutterStandardTypedData(bytes: tail)
  }

  private func readNewPcmBytes() -> Data {
    guard let url = recordingUrl,
          let handle = try? FileHandle(forReadingFrom: url) else {
      return Data()
    }
    defer { try? handle.close() }
    let end = (try? handle.seekToEnd()) ?? 0
    guard end > readOffset else { return Data() }
    // Align to 2-byte PCM16 sample frame
    let available = (end - readOffset) & ~UInt64(1)
    guard available > 0 else { return Data() }
    try? handle.seek(toOffset: readOffset)
    let data = (try? handle.read(upToCount: Int(available))) ?? Data()
    readOffset += UInt64(data.count)
    return data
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
