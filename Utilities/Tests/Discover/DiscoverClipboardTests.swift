import SwiftUI

private let suite = "Orbit.Discover.Clipboard." + UUID().uuidString
let fixtureDefaults = UserDefaults(suiteName: suite)!

#if NATIVE_BOARD
typealias TestBoard = NSPasteboard
let fixtureBoard = TestBoard.withUniqueName()
#else
// Use AppKit items without requiring a connection to the system pasteboard service.
let fixtureBoard = TestBoard()
final class TestBoard {
  typealias Kind = NSPasteboard.PasteboardType
  var changeCount = 0
  private var items = [NSPasteboardItem]()
  private var files = [NSURL]()
  var pasteboardItems: [NSPasteboardItem]? { items }
  var types: [Kind]? { files.isEmpty ? items.first?.types : [.fileURL] }

  func clearContents() {
    changeCount += 1
    items = []
    files = []
  }
  func setString(_ text: String, forType kind: Kind) {
    items = [NSPasteboardItem()]
    precondition(items[0].setString(text, forType: kind))
  }
  func setData(_ data: Data, forType kind: Kind) -> Bool {
    items = [NSPasteboardItem()]
    return items[0].setData(data, forType: kind)
  }
  func string(forType kind: Kind) -> String? { items.first?.string(forType: kind) }
  func data(forType kind: Kind) -> Data? { items.first?.data(forType: kind) }
  @discardableResult func writeObjects(_ values: [NSPasteboardWriting]) -> Bool {
    files = values.compactMap { $0 as? NSURL }
    items = values.compactMap { $0 as? NSPasteboardItem }
    return files.count + items.count == values.count
  }
  func readObjects(forClasses: [AnyClass], options: [NSPasteboard.ReadingOptionKey: Any]) -> [Any] {
    files
  }
}
#endif

@main @MainActor
enum DiscoverClipboardTests {
  static func main() throws {
    defer {
      #if NATIVE_BOARD
      fixtureBoard.releaseGlobally()
      #endif
      fixtureDefaults.removePersistentDomain(forName: suite)
    }
    let card = DiscoverBuiltIn.clipboard
    precondition(card.id == "clipboard" && card.title == "Clipboard")
    precondition(card.symbol == "clipboard" && card.alternative == "Paste")
    precondition(card.summary == "Find and reuse recent copies on this Mac.")
    precondition(card.details == "Turn on Remember new copies to search up to 40 items in memory. History stays on this Mac and clears when you turn it off or quit.")
    precondition(card.enableHint == "Enable adds the shortcut. Choose Remember new copies separately to start collecting items.")
    precondition(card.keywords.contains("Clipboard history"))
    precondition(card.sourcePath == "Sources/Orbit/Clipboard.swift")

    func source(_ path: String) throws -> String {
      try String(contentsOfFile: path, encoding: .utf8)
    }
    let host = try source(card.sourcePath)
    let tools = try source("Sources/Orbit/Tools.swift")
    let app = try source("Sources/Orbit/OrbitApp.swift")
    let desktop = try source("Sources/Orbit/Desktop.swift")
    let sessions = try source("Sources/Orbit/Sessions.swift")
    precondition(app.contains("case .clipboard: state.openTools(.clipboard)"))
    precondition(desktop.contains("state.tool = tool") && desktop.contains("state.select(tab, reduceMotion: true)"))
    precondition(tools.contains("case .clipboard: ClipboardView(model: state.clipboard)"))
    precondition(sessions.contains(#"if prefs.bool(forKey: "history") { clipboard.start() }"#))
    precondition(host.contains(#""Remember new copies""#))
    precondition(host.contains(#"UserDefaults.standard.set(on, forKey: "history")"#))
    precondition(host.contains("if on { model.start() } else { model.stop() }"))
    print("PASS Discover copy, search, source and host navigation wiring")

    let store = ClipboardStore()
    defer { store.stop() }
    let board = fixtureBoard
    func copy(_ value: String) {
      ClipboardStore.copy(value)
      precondition(board.string(forType: .string) == value, "Fixture pasteboard unavailable")
      store.poll()
    }
    copy("before opt-in")
    _ = ClipboardView(model: store).body
    precondition(!store.active && store.entries.isEmpty && fixtureDefaults.object(forKey: "history") == nil)
    store.start()
    store.poll()
    precondition(store.active && store.entries.isEmpty)
    copy("first")
    copy("second")
    copy("first")
    _ = ClipboardView(model: store).body
    precondition(store.active && store.entries.map(\.text) == ["first", "second"])
    store.restore(store.entries[1])
    store.poll()
    precondition(board.string(forType: .string) == "second" && store.entries.first?.text == "first")
    store.setPaused(true)
    copy("while paused")
    precondition(store.active && store.entries.isEmpty)
    store.setPaused(false)
    store.poll()
    precondition(store.entries.isEmpty)
    copy("resumed")
    precondition(store.entries.first?.text == "resumed")
    store.clear()
    store.poll()
    precondition(store.entries.isEmpty && store.active)
    print("PASS default off, open, opt-in, deduplication, restore, pause, resume and clear")

    for marker in [
      "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
      "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword", "org.example.KeePass",
      "org.example.BitWarden", "org.example.keychain", "org.example.private", "org.example.SECRET",
    ] {
      let plain = NSPasteboardItem(), marked = NSPasteboardItem()
      precondition(plain.setString("plain", forType: .string))
      precondition(marked.setString("excluded", forType: .string))
      precondition(marked.setData(Data(), forType: .init(marker)))
      board.clearContents()
      precondition(board.writeObjects([plain, marked]))
      store.poll()
      precondition(store.entries.isEmpty, marker)
    }
    print("PASS marked items exclude the whole copy")

    for i in 0..<45 { copy("copy \(i)") }
    precondition(store.entries.map(\.text) == (5..<45).reversed().map { "copy \($0)" })
    store.clear()
    copy(String(repeating: "é", count: 32_768))
    precondition(store.entries.isEmpty)
    copy(String(repeating: "x", count: 65_535))
    precondition(store.entries.first?.text.utf8.count == 65_535)
    store.clear()
    board.clearContents()
    let remote = URL(string: "file://example.invalid/archive")!
    precondition(board.writeObjects([remote as NSURL]))
    store.poll()
    precondition(store.entries.isEmpty)
    for count in [25, 24] {
      let urls = (0..<count).map { URL(fileURLWithPath: "/tmp/clipboard-fixture-\($0)") }
      board.clearContents()
      precondition(board.writeObjects(urls.map { $0 as NSURL }))
      store.poll()
      if count == 25 { precondition(store.entries.isEmpty) }
      else { precondition(store.entries.first?.files == urls) }
    }
    store.clear()
    func image(_ size: Int, _ byte: UInt8) {
      board.clearContents()
      precondition(board.setData(Data(repeating: byte, count: size), forType: .png))
      store.poll()
    }
    image(12_000_000, 0)
    precondition(store.entries.isEmpty)
    image(11_999_999, 1)
    image(11_999_999, 2)
    image(8_000_002, 3)
    precondition(store.entries.count == 3)
    image(1, 4)
    precondition(store.entries.compactMap { $0.image?.first } == [4, 3, 2])
    store.stop()
    copy("after opt-out")
    precondition(!store.active && store.entries.isEmpty)
    store.start()
    store.poll()
    precondition(store.entries.isEmpty)
    print("PASS 40 entries, text bytes, local files, file count, individual and total image bytes, opt-out and restart")

    copy("visible")
    ClipboardStore.copy("copied before clear, still awaiting poll")
    store.clear()
    store.poll()
    precondition(store.entries.isEmpty, "Clear history imported a pre-clear copy on the next poll")
    copy("after clear")
    precondition(store.entries.map(\.text) == ["after clear"])
    print("PASS clear discards pending copies and accepts subsequent copies")
  }
}
