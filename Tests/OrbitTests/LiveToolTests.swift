import AVFoundation
import AppKit
import Foundation
import ImageIO
import SwiftTerm
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import Orbit

extension ToolTests {
  /// Two solid colours make a wrong frame order or a stuck first frame visible.
  private func movie(at url: URL, seconds: Int) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
      ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
      ])
    writer.add(input)
    try #require(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let frames = seconds * 10
    for index in 0..<frames {
      while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
      var buffer: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &buffer)
      let pixels = try #require(buffer)
      CVPixelBufferLockBaseAddress(pixels, [])
      let context = try #require(
        CGContext(
          data: CVPixelBufferGetBaseAddress(pixels), width: 320, height: 180, bitsPerComponent: 8,
          bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue))
      context.setFillColor(
        index < frames / 2
          ? CGColor(red: 1, green: 0, blue: 0, alpha: 1)
          : CGColor(red: 0, green: 0, blue: 1, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
      CVPixelBufferUnlockBaseAddress(pixels, [])
      try #require(
        adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(index), timescale: 10)))
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: 10))
    await writer.finishWriting()
    try #require(writer.status == .completed)
  }

  private func dominantChannel(_ image: CGImage) throws -> String {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = try #require(
      CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return pixel[0] > pixel[2] ? "red" : "blue"
  }

  @Test(arguments: [2, 12]) func gifExportKeepsOrderTimingAndTenSecondLimit(seconds: Int)
    async throws
  {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let source = root.appendingPathComponent("clip.mov")
    let output = root.appendingPathComponent("clip.gif")
    try await movie(at: source, seconds: seconds)
    try await Conversion.render(source, to: output, type: .gif)
    let gif = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
    let count = CGImageSourceGetCount(gif)
    #expect(count == min(10, seconds) * 10)
    let first = try #require(CGImageSourceCreateImageAtIndex(gif, 0, nil))
    let last = try #require(CGImageSourceCreateImageAtIndex(gif, count - 1, nil))
    #expect(first.width == 320 && first.height == 180)
    #expect(try dominantChannel(first) == "red")
    #expect(try dominantChannel(last) == "blue")
    let info = CGImageSourceCopyPropertiesAtIndex(gif, 0, nil) as? [CFString: Any]
    let timing = info?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
    #expect(timing?[kCGImagePropertyGIFUnclampedDelayTime] as? Double == 0.1)
  }

  @Test func gifExportRejectsAFileThatIsNotAMovie() async throws {
    let source = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString + ".mov")
    let output = source.deletingPathExtension().appendingPathExtension("gif")
    try Data("not a movie".utf8).write(to: source)
    defer {
      try? FileManager.default.removeItem(at: source)
      try? FileManager.default.removeItem(at: output)
    }
    await #expect(throws: (any Error).self) {
      try await Conversion.render(source, to: output, type: .gif)
    }
    #expect(!FileManager.default.fileExists(atPath: output.path))
  }

  // A named pasteboard keeps the person's clipboard out of the test.
  @MainActor @Test func clipboardKeepsTextFilesAndSkipsMarkedSecrets() throws {
    let board = NSPasteboard(name: .init("OrbitTests." + UUID().uuidString))
    defer { board.releaseGlobally() }
    let model = ClipboardStore()
    model.active = true
    func copy(_ text: String) {
      board.clearContents()
      board.setString(text, forType: .string)
      model.poll(board)
    }
    copy("first")
    copy("second")
    copy("first")
    #expect(model.entries.map(\.text) == ["first", "second"])
    board.clearContents()
    board.setString("hidden", forType: .string)
    board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
    model.poll(board)
    #expect(model.entries.count == 2)
    let file = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString + ".txt")
    try Data("x".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    board.clearContents()
    board.writeObjects([file as NSURL])
    model.poll(board)
    #expect(model.entries.first?.files.map(\.lastPathComponent) == [file.lastPathComponent])
    for index in 0..<50 { copy("item \(index)") }
    #expect(model.entries.count == 40 && model.entries.first?.text == "item 49")
    model.clear()
    #expect(model.entries.isEmpty)
  }
}

extension DeviceTests {
  @MainActor @Test func copiedImageBecomesSearchableText() async throws {
    let image = NSImage(size: NSSize(width: 900, height: 200), flipped: false) { rect in
      NSColor.white.setFill()
      rect.fill()
      ("Orbit invoice 4821" as NSString).draw(
        at: NSPoint(x: 40, y: 70),
        withAttributes: [.font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black])
      return true
    }
    let board = NSPasteboard(name: .init("OrbitTests." + UUID().uuidString))
    defer { board.releaseGlobally() }
    board.clearContents()
    board.writeObjects([image])
    let model = ClipboardStore()
    model.active = true
    model.poll(board)
    #expect(model.entries.first?.image != nil)
    for _ in 0..<240 where model.entries.first?.text.contains("4821") != true {
      try await Task.sleep(for: .milliseconds(250))
    }
    #expect(model.entries.first?.text.contains("4821") == true)
    model.clear()
  }

  @Test func shortcutsCanBeListed() async throws {
    let output = try await LocalTask.run("/usr/bin/shortcuts", ["list"])
    print("Shortcuts", output.split(whereSeparator: \.isNewline).count)
  }

}

// Serialized because the second test counts this process's shells.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ORBIT_DEVICE_TESTS"] == "1"))
struct TerminalTests {
  @MainActor @Test func terminalRunsCommands() async throws {
    let view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 500, height: 180))
    view.startProcess(executable: "/bin/zsh", args: ["-f"], currentDirectory: NSHomeDirectory())
    let pid = view.process.shellPid
    #expect(pid > 0)
    try await Task.sleep(for: .milliseconds(500))
    view.send(txt: "echo orbit-$((40+2))\n")
    var text = ""
    for _ in 0..<40 where !text.contains("orbit-42") {
      try await Task.sleep(for: .milliseconds(100))
      text = String(decoding: view.getBufferAsData(), as: UTF8.self)
    }
    #expect(text.contains("orbit-42"))
    view.terminate()
  }

  private func shells() async throws -> Set<Int32> {
    let output = try await LocalTask.run("/bin/ps", ["-axo", "pid=,ppid=,comm="])
    return Set(
      output.split(whereSeparator: \.isNewline).compactMap { line in
        let row = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard row.count == 3, Int32(row[1]) == getpid(), row[2].hasSuffix("zsh") else { return nil }
        return Int32(row[0])
      })
  }

  // zsh ignores SIGTERM, so closing the page must release the view that owns the shell.
  @MainActor @Test func leavingTheTerminalPageEndsItsShell() async throws {
    let before = try await shells()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 520, height: 240), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: AnyView(ShellView(started: true)))
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    var opened = Set<Int32>()
    for _ in 0..<40 where opened.isEmpty {
      try await Task.sleep(for: .milliseconds(100))
      opened = try await shells().subtracting(before)
    }
    #expect(opened.count == 1)
    host.rootView = AnyView(EmptyView())
    host.layoutSubtreeIfNeeded()
    var left = opened
    for _ in 0..<60 where !left.isEmpty {
      try await Task.sleep(for: .milliseconds(100))
      left = try await shells().intersection(opened)
    }
    #expect(left.isEmpty)
    window.close()
  }
}
