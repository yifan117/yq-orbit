import AppKit

// Optional support opens the public creator page without collecting account or device data.
enum OrbitSupport {
  static let url = URL(string: "https://buymeacoffee.com/yqsoftwaresolutions")!

  @MainActor static func open() {
    NSWorkspace.shared.open(url)
  }
}
