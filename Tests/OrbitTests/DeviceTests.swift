import AppKit
import CoreAudio
import Foundation
import Testing

@testable import Orbit

// Run on an interactive Mac. Never record audio, switch devices or log user device names.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ORBIT_DEVICE_TESTS"] == "1"))
struct DeviceTests {
  @MainActor @Test func attachedDisplays() throws {
    let screens = NSScreen.screens
    #expect(!screens.isEmpty)
    for screen in screens {
      let geometry = NotchGeometry(screen: screen)
      let frame = geometry.frame(expanded: false)
      #expect(screen.frame.contains(frame))
      #expect(frame.maxY == screen.frame.maxY)
      if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
        screen.safeAreaInsets.top > 0
      {
        #expect(frame.minX < left.maxX && frame.maxX > right.minX)
        #expect(frame.height == screen.safeAreaInsets.top)
      }
      print(
        "Display", screen.frame.size, "panel height", frame.height, "scale",
        screen.backingScaleFactor)
    }
  }

  @Test func physicalReadings() async throws {
    let first = SystemSample()
    try await Task.sleep(for: .seconds(1))
    let next = SystemSample()
    let cpu = try #require(next.cpu(since: first))
    #expect((0...100).contains(cpu))
    #expect((next.memory ?? 0) > 0)
    if !first.interfaces.isEmpty && first.interfaces.keys == next.interfaces.keys {
      let rates = try #require(next.rates(since: first))
      #expect(rates.upload >= 0 && rates.download >= 0)
    }
    let levels = Batteries.read()
    #expect(levels.values.allSatisfy { (0...100).contains($0) })
    #expect(Batteries.drives.allSatisfy { $0.isFileURL && $0.path.hasPrefix("/Volumes/") })
    print("Batteries", levels.count, "interfaces", next.interfaces.count)
  }

  @Test func audioDiscovery() {
    for scope in [kAudioDevicePropertyScopeInput, kAudioDevicePropertyScopeOutput] {
      let devices = AudioDevices.devices(scope)
      let current =
        scope == kAudioDevicePropertyScopeInput ? AudioDevices.input : AudioDevices.output
      #expect(devices.count == Set(devices).count)
      if current != 0 { #expect(devices.contains(current)) }
      #expect(devices.allSatisfy { !AudioDevices.name($0).isEmpty })
      print(
        scope == kAudioDevicePropertyScopeInput ? "Inputs" : "Outputs", devices.count,
        "default available", current != 0)
    }
    if let level = AudioDevices.level { #expect((0...100).contains(level)) }
  }

}

extension ToolTests {
  @Test func zipRoundTrip() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("Project files")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let file = folder.appendingPathComponent("Résumé — Orbit.txt")
    let archive = root.appendingPathComponent("Archive.zip")
    let destination = root.appendingPathComponent("Recovered")
    let bytes = Data("Orbit file export check".utf8)
    try bytes.write(to: file)
    #expect(Conversion.safeTarget(archive, for: file))
    try await Conversion.zip(file, to: archive)
    _ = try await LocalTask.run("/usr/bin/ditto", ["-x", "-k", archive.path, destination.path])
    #expect(
      try Data(contentsOf: destination.appendingPathComponent(file.lastPathComponent)) == bytes)
    #expect(try Data(contentsOf: file) == bytes)
    #expect(!Conversion.safeTarget(archive, for: file))
    #expect(
      !fm.fileExists(atPath: destination.appendingPathComponent(folder.lastPathComponent).path))
    let folderZip = root.appendingPathComponent("Folder.zip")
    try await Conversion.zip(folder, to: folderZip)
    _ = try await LocalTask.run("/usr/bin/ditto", ["-x", "-k", folderZip.path, destination.path])
    let restored = destination.appendingPathComponent(folder.lastPathComponent)
      .appendingPathComponent(file.lastPathComponent)
    #expect(try Data(contentsOf: restored) == bytes)
  }
}
