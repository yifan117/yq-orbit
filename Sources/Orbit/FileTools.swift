import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum LocalTask {
  static func run(_ path: String, _ args: [String]) async throws -> String {
    try await Task.detached(priority: .utility) {
      let p = Process()
      let pipe = Pipe()
      p.executableURL = URL(fileURLWithPath: path)
      p.arguments = args
      p.standardInput = FileHandle.nullDevice
      p.standardOutput = pipe
      p.standardError = FileHandle.nullDevice
      try p.run()
      var data = Data()
      while let block = try pipe.fileHandleForReading.read(upToCount: 16384), !block.isEmpty {
        if data.count < 1_000_000 { data.append(block) }
      }
      p.waitUntilExit()
      guard p.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
      return String(decoding: data, as: UTF8.self)
    }.value
  }
}

enum Conversion {
  static func safeTarget(_ output: URL, for url: URL) -> Bool {
    let path = url.resolvingSymlinksInPath().standardizedFileURL.path
    let dest = output.resolvingSymlinksInPath().standardizedFileURL.path
    return url.isFileURL && output.isFileURL && path != dest && !dest.hasPrefix(path + "/")
      && !FileManager.default.fileExists(atPath: dest)
  }
  static func zip(_ url: URL, to target: URL) async throws {
    let info = try url.resourceValues(forKeys: [.isDirectoryKey])
    // For a file, --keepParent would also disclose the enclosing folder name.
    var args = ["-c", "-k", "--sequesterRsrc"]
    if info.isDirectory == true { args.append("--keepParent") }
    _ = try await LocalTask.run("/usr/bin/ditto", args + [url.path, target.path])
  }

  static func render(_ url: URL, to target: URL, type: UTType) async throws {
    if type == .gif {
      let movie = AVURLAsset(url: url)
      let duration = try await movie.load(.duration).seconds
      guard duration.isFinite, duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
      let frameCount = Int(ceil(min(10, duration) * 10))
      let generator = AVAssetImageGenerator(asset: movie)
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: 640, height: 640)
      guard
        let dest = CGImageDestinationCreateWithURL(
          target as CFURL, UTType.gif.identifier as CFString, frameCount, nil)
      else { throw CocoaError(.fileWriteUnknown) }
      CGImageDestinationSetProperties(
        dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
      for i in 0..<frameCount {
        let (image, _) = try await generator.image(at: CMTime(value: Int64(i), timescale: 10))
        CGImageDestinationAddImage(
          dest, image,
          [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
      }
      guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
      return
    }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: 8192,
          kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    else { throw CocoaError(.fileReadCorruptFile) }
    if type == .pdf {
      var rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
      guard let context = CGContext(target as CFURL, mediaBox: &rect, nil) else {
        throw CocoaError(.fileWriteUnknown)
      }
      context.beginPDFPage(nil)
      context.draw(image, in: rect)
      context.endPDFPage()
      context.closePDF()
    } else {
      guard
        let dest = CGImageDestinationCreateWithURL(
          target as CFURL, type.identifier as CFString, 1, nil)
      else { throw CocoaError(.fileWriteUnknown) }
      CGImageDestinationAddImage(dest, image, nil)
      guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
  }
}

/// The notch is a transient, nonactivating panel. Keep the system picker independent
/// so closing the notch cannot strand a sheet or block every other Orbit window.
@MainActor final class OrbitFilePanels {
  static let shared = OrbitFilePanels()
  private(set) var active: NSSavePanel?

  func present<Panel: NSSavePanel>(
    _ panel: Panel, message: String, accept: @escaping @MainActor (Panel) -> Void
  ) {
    NSApp.activate(ignoringOtherApps: true)
    // A second click brings back the original request. Never replace its destination.
    if let active {
      active.makeKeyAndOrderFront(nil)
      return
    }
    active = panel
    panel.message = message
    panel.begin { [weak self, weak panel] response in
      guard let self, let panel, self.active === panel else { return }
      self.active = nil
      if response == .OK { accept(panel) }
    }
  }
}

extension OrbitState {
  func pickFiles() {
    let picker = NSOpenPanel()
    picker.canChooseDirectories = true
    picker.allowsMultipleSelection = true
    OrbitFilePanels.shared.present(picker, message: "Add files or folders to Orbit Shelf") { [self] in
      addFiles($0.urls)
    }
  }

  func sampleColor() {
    expanded = false
    colorSampler.show { color in
      guard let rgb = color?.usingColorSpace(.sRGB) else { return }
      let hex =
        "#"
        + [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map {
          String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded()))
        }.joined()
      Task { @MainActor in
        ClipboardStore.copy(hex)
        self.notify("eyedropper", hex + " copied", nil)
      }
    }
  }

  func capture() {
    expanded = false
    Task {
      try? await Task.sleep(for: .milliseconds(260))
      let url = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Orbit \(UUID().uuidString.prefix(8)).png")
      do {
        _ = try await LocalTask.run("/usr/sbin/screencapture", ["-i", "-x", url.path])
        guard let image = NSImage(contentsOf: url) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        addFiles([url])
        notify("camera.viewfinder", "Copied · Saved to Pictures", url)
      } catch { notify("camera", "Capture cancelled or unavailable", nil) }
    }
  }

  func export(_ url: URL, as type: UTType) {
    let save = NSSavePanel()
    save.allowedContentTypes = [type]
    save.nameFieldStringValue =
      url.deletingPathExtension().lastPathComponent + " copy."
      + (type.preferredFilenameExtension ?? "zip")
    OrbitFilePanels.shared.present(save, message: "Export a copy of " + url.lastPathComponent) { [self] in
      guard let output = $0.url else { return }
      export(url, as: type, to: output)
    }
  }

  private func export(_ url: URL, as type: UTType, to output: URL) {
    guard Conversion.safeTarget(output, for: url) else {
      notify("exclamationmark.triangle", "Choose a new file outside the source", nil)
      return
    }
    Task {
      let fm = FileManager.default
      do {
        let dir = try fm.url(
          for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: output, create: true)
        defer { try? fm.removeItem(at: dir) }
        let temp = dir.appendingPathComponent(output.lastPathComponent)
        if type == .zip {
          try await Conversion.zip(url, to: temp)
        } else {
          try await Conversion.render(url, to: temp, type: type)
        }
        try fm.moveItem(at: temp, to: output)
        addFiles([output])
        notify("checkmark.circle", "Saved · Show in Finder", output)
      } catch {
        notify("exclamationmark.triangle", "Export failed · Check format and destination", nil)
      }
    }
  }
}

// Keep the service alive even when the notch closes. The system picker owns
// recipient selection. Only offer the single item chosen from the shelf.
@MainActor final class ShelfSharing: NSObject, NSSharingServiceDelegate {
  private var active: NSSharingService?
  private weak var state: OrbitState?

  func chooseRecipient(for url: URL, state: OrbitState) {
    guard active == nil else {
      state.notify("airplayaudio", "AirDrop is already open", nil)
      return
    }
    guard OrbitState.isLocalFile(url),
      let service = NSSharingService(named: .sendViaAirDrop),
      service.canPerform(withItems: [url])
    else {
      state.notify("exclamationmark.circle", "AirDrop unavailable for this item", nil)
      return
    }
    self.state = state
    active = service
    service.delegate = self
    service.perform(withItems: [url])
  }

  func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
    finish(sharingService, "AirDrop finished")
  }

  func sharingService(
    _ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error
  ) {
    finish(sharingService, (error as NSError).code == NSUserCancelledError
      ? "AirDrop cancelled" : "Couldn’t AirDrop this item")
  }

  private func finish(_ service: NSSharingService, _ message: String) {
    guard active === service else { return }
    active = nil
    state?.notify("square.and.arrow.up", message, nil)
  }
}

struct FileActions: View {
  @ObservedObject var state: OrbitState
  let url: URL
  var body: some View {
    Button("AirDrop…") { state.shelfSharing.chooseRecipient(for: url, state: state) }
    Button("Copy path") {
      ClipboardStore.copy(url.path)
      state.notify("doc.on.doc", "Path copied", nil)
    }
    Divider()
    Button("Create ZIP…") { state.export(url, as: .zip) }
    if url.pathExtension.lowercased() == "zip" {
      Button("Unzip with Archive Utility") {
        NSWorkspace.shared.open(
          [url],
          withApplicationAt: URL(
            fileURLWithPath: "/System/Library/CoreServices/Applications/Archive Utility.app"),
          configuration: .init())
      }
    }
    if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
      ForEach([UTType.heic, .jpeg, .png, .tiff, .pdf], id: \.identifier) { format in
        Button("Save as " + (format.preferredFilenameExtension?.uppercased() ?? "") + "…") {
          state.export(url, as: format)
        }
      }
    }
    if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .movie) {
      Button("GIF · first 10 seconds…") { state.export(url, as: .gif) }
    }
  }
}
