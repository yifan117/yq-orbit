import AVFoundation
import Accelerate
import ScreenCaptureKit
import SwiftTerm
import SwiftUI

struct ShellView: View {
  @State var started = false
  var body: some View {
    VStack {
      if started {
        LocalShell()
        Button("End session") { started = false }.foregroundStyle(peach)
      } else {
        EmptyTool(
          symbol: "terminal", title: "Local zsh session",
          detail: "Leaving this tool ends the session. Detach it first to keep the shell open.")
        Button("Start shell") { started = true }.buttonStyle(Chip(selected: true)).frame(width: 150)
      }
    }
  }
}

private struct LocalShell: NSViewRepresentable {
  @MainActor final class Delegate: TerminalViewDelegate {
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
      (source as? LocalProcessTerminalView)?.send(source: source, data: data)
    }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
      (source as? LocalProcessTerminalView)?.sizeChanged(
        source: source, newCols: newCols, newRows: newRows)
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func notification(source: TerminalView, title: String, body: String) {}
  }
  func makeCoordinator() -> Delegate { Delegate() }
  func makeNSView(context: Context) -> LocalProcessTerminalView {
    let view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 500, height: 180))
    view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    // Terminal output cannot manipulate the clipboard or request file transfers.
    view.terminalDelegate = context.coordinator
    view.startProcess(executable: "/bin/zsh", args: ["-l"], currentDirectory: NSHomeDirectory())
    DispatchQueue.main.async {
      view.window?.makeKey()
      view.window?.makeFirstResponder(view)
    }
    return view
  }
  func updateNSView(_ view: LocalProcessTerminalView, context: Context) {}
  static func dismantleNSView(_ view: LocalProcessTerminalView, coordinator: Delegate) {
    view.terminate()
    // An interactive zsh ignores SIGTERM. SwiftTerm still owns the unreaped child
    // while it reports running, so its process ID cannot have been reused.
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(500))
      if view.process.running, view.process.shellPid > 0 { kill(view.process.shellPid, SIGKILL) }
    }
  }
}

struct Lyric: Equatable {
  let time: Double
  let line: String
  static func parse(_ input: String) -> [Self] {
    var rows = [Self]()
    for line in input.split(whereSeparator: \.isNewline) {
      let pieces = line.split(separator: "]", omittingEmptySubsequences: false)
      guard let text = pieces.last, !text.isEmpty else { continue }
      for stamp in pieces.dropLast() where stamp.first == "[" {
        let pair = stamp.dropFirst().split(separator: ":")
        guard pair.count == 2, let minute = Int(pair[0]), (0...999).contains(minute),
          let second = Double(pair[1]), (0..<60).contains(second)
        else { continue }
        rows.append(Self(time: Double(minute) * 60 + second, line: String(text)))
      }
    }
    return rows.sorted { $0.time < $1.time }
  }
}

struct LyricsView: View {
  @ObservedObject var player: Player
  @State var lines = [Lyric]()
  @State private var viewer = UUID()
  @State var message = ""
  var body: some View {
    VStack(spacing: 10) {
      if !player.connected {
        EmptyTool(
          symbol: "quote.bubble", title: "Timed lyrics",
          detail: "Connect a player in Music, then load a timed LRC file here.")
      } else {
        Text(player.playback.title).lineLimit(1).foregroundStyle(secondaryInk)
      }
      if let i = lines.lastIndex(where: { $0.time <= player.playback.position }) {
        Text(i == 0 ? " " : lines[i - 1].line).lineLimit(2).foregroundStyle(secondaryInk)
        Text(lines[i].line).font(.title3.bold()).foregroundStyle(peach).lineLimit(2)
        Text(i + 1 < lines.count ? lines[i + 1].line : " ").lineLimit(2).foregroundStyle(
          secondaryInk)
      } else if !lines.isEmpty {
        Text(lines[0].line).lineLimit(2)
      }
      Button("Load timed lyrics (.lrc)…") {
        let picker = NSOpenPanel()
        guard picker.runModal() == .OK, let url = picker.url else { return }
        guard url.pathExtension.lowercased() == "lrc",
          let data = try? LimitedFile.read(url, max: 512000)
        else {
          lines = []
          message = "Choose a local .lrc file up to 512 KB."
          return
        }
        lines = Lyric.parse(String(decoding: data, as: UTF8.self))
        message = lines.isEmpty ? "No timed lines found" : ""
      }.disabled(!player.connected).foregroundStyle(peach)
      Text(message)
    }.onAppear { player.visible(viewer, true) }.onDisappear { player.visible(viewer, false) }
      .onChange(of: [player.playback.title, player.playback.artist]) { _, _ in
        lines = []
        message = ""
      }
      .onChange(of: player.source) { _, _ in
        lines = []
        message = ""
      }
  }
}

private final class CameraFeed: ObservableObject, @unchecked Sendable {
  let session = AVCaptureSession()
  let queue = DispatchQueue(label: "Orbit.Mirror")
  @Published var message = ""
  func start() {
    queue.async {
      if self.session.inputs.isEmpty {
        guard let device = AVCaptureDevice.default(for: .video),
          let input = try? AVCaptureDeviceInput(device: device), self.session.canAddInput(input)
        else {
          DispatchQueue.main.async { self.message = "No available camera" }
          return
        }
        self.session.addInput(input)
      }
      self.session.startRunning()
    }
  }
  func stop() { queue.async { self.session.stopRunning() } }
}

private struct Preview: NSViewRepresentable {
  let feed: CameraFeed
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    let layer = AVCaptureVideoPreviewLayer(session: feed.session)
    layer.videoGravity = .resizeAspect
    if let connection = layer.connection, connection.isVideoMirroringSupported {
      connection.automaticallyAdjustsVideoMirroring = false
      connection.isVideoMirrored = true
    }
    view.layer = layer
    view.wantsLayer = true
    return view
  }
  func updateNSView(_ view: NSView, context: Context) {}
}

struct MirrorView: View {
  @StateObject private var feed = CameraFeed()
  @State var active = false
  var body: some View {
    VStack {
      if active {
        Preview(feed: feed)
      } else {
        EmptyTool(
          symbol: "video", title: "Camera preview",
          detail: "Check your framing. The preview stops when you leave this tool.")
      }
      if !feed.message.isEmpty { Text(feed.message) }
      Button(active ? "Stop preview" : "Start camera preview") { active.toggle() }
        .buttonStyle(Chip(selected: true)).frame(width: 192)
    }.onChange(of: feed.message) { _, message in
      if !message.isEmpty { active = false }
    }.task(id: active) {
      guard active else {
        feed.stop()
        return
      }
      let granted = await AVCaptureDevice.requestAccess(for: .video)
      guard !Task.isCancelled, active else { return }
      if granted {
        feed.message = ""
        feed.start()
      } else {
        feed.message = "Enable Camera in Privacy & Security."
        active = false
      }
    }.onDisappear {
      active = false
      feed.stop()
    }
  }
}

final class Analyzer: NSObject, SCStreamOutput, SCStreamDelegate, ObservableObject,
  @unchecked Sendable
{
  @Published var bands = Array(repeating: Float.zero, count: 24)
  @Published var message = ""
  @Published private(set) var running = false
  private var stream: SCStream?
  private let queue = DispatchQueue(label: "Orbit.FFT", qos: .utility)
  private var last = 0.0
  private let fft = vDSP.FFT(log2n: 9, radix: .radix2, ofType: DSPSplitComplex.self)
  @MainActor func begin() async {
    guard !running, !Task.isCancelled else { return }
    running = true
    message = ""
    do {
      let available = try await SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: true)
      guard !Task.isCancelled, running else { return }
      guard let display = available.displays.first else {
        message = "No display available for system audio."
        stop()
        return
      }
      let config = SCStreamConfiguration()
      config.capturesAudio = true
      config.channelCount = 1
      config.sampleRate = 48000
      config.excludesCurrentProcessAudio = true
      config.width = 2
      config.height = 2
      config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
      let source = SCStream(
        filter: SCContentFilter(display: display, excludingWindows: []), configuration: config,
        delegate: self)
      try source.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
      stream = source
      try await source.startCapture()
      if Task.isCancelled { try? await source.stopCapture() }
    } catch {
      guard !Task.isCancelled, running else { return }
      message = "Allow screen and system audio capture in Privacy & Security."
      stop()
    }
  }
  @MainActor func stop() {
    let current = stream
    stream = nil
    running = false
    bands = Array(repeating: 0, count: 24)
    current?.stopCapture(completionHandler: nil)
  }
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    DispatchQueue.main.async {
      guard self.stream === stream else { return }
      self.stream = nil
      self.message = "System audio stopped. Try starting it again."
      self.stop()
    }
  }
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    let time = CACurrentMediaTime()
    guard type == .audio, time - last > 0.055, let fft, let data = sample.dataBuffer,
      let fmt = sample.formatDescription?.audioStreamBasicDescription,
      fmt.mBitsPerChannel == 32, fmt.mFormatFlags & kAudioFormatFlagIsFloat != 0
    else { return }
    last = time
    var samples = [Float](repeating: 0, count: 512)
    let size = min(2048, data.dataLength)
    guard size > 0,
      samples.withUnsafeMutableBytes({
        CMBlockBufferCopyDataBytes(
          data, atOffset: 0, dataLength: size, destination: $0.baseAddress!)
      }) == noErr
    else { return }
    var real = stride(from: 0, to: 512, by: 2).map { samples[$0] }
    var imag = stride(from: 1, to: 512, by: 2).map { samples[$0] }
    var outR = [Float](repeating: 0, count: 256)
    var outI = outR
    real.withUnsafeMutableBufferPointer { r in
      imag.withUnsafeMutableBufferPointer { i in
        outR.withUnsafeMutableBufferPointer { a in
          outI.withUnsafeMutableBufferPointer { b in
            let input = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
            var output = DSPSplitComplex(realp: a.baseAddress!, imagp: b.baseAddress!)
            fft.forward(input: input, output: &output)
          }
        }
      }
    }
    var result = [Float]()
    for index in 0..<24 {
      let start = 1 + index * index * 240 / 576
      let end = max(start + 1, 1 + (index + 1) * (index + 1) * 240 / 576)
      var peak: Float = 0
      for bin in start..<end { peak = max(peak, hypotf(outR[bin], outI[bin])) }
      result.append(min(1, log1pf(peak) / 4))
    }
    let levels = result
    DispatchQueue.main.async {
      guard self.stream === stream else { return }
      self.bands = levels
    }
  }
}

struct SpectrumView: View {
  @StateObject var analyzer = Analyzer()
  @State private var request: Task<Void, Never>?
  var body: some View {
    VStack {
      HStack(alignment: .bottom, spacing: 5) {
        ForEach(analyzer.bands.indices, id: \.self) { i in
          Capsule().fill(peach.gradient).frame(height: 4 + 112 * CGFloat(analyzer.bands[i]))
        }
      }.frame(height: 116, alignment: .bottom)
      Text(analyzer.message.isEmpty ? "System audio only · no recording saved" : analyzer.message)
        .font(.caption)
      Button(analyzer.running ? "Stop" : "Visualize system audio") {
        request?.cancel()
        if analyzer.running {
          analyzer.stop()
        } else {
          request = Task { await analyzer.begin() }
        }
      }.foregroundStyle(peach)
    }.onDisappear {
      request?.cancel()
      analyzer.stop()
    }
  }
}
