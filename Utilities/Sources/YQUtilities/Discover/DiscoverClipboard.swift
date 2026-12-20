extension DiscoverBuiltIn {
  static let clipboard = DiscoverBuiltIn(
    id: "clipboard",
    title: "Clipboard",
    symbol: "clipboard",
    alternative: "Paste",
    summary: "Find and reuse recent copies on this Mac.",
    details: "Turn on Remember new copies to search up to 40 items in memory. History stays on this Mac and clears when you turn it off or quit.",
    enableHint: "Enable adds the shortcut. Choose Remember new copies separately to start collecting items.",
    sourcePath: "Sources/Orbit/Clipboard.swift",
    keywords: ["Clipboard history", "copy", "paste", "search", "text", "files", "images", "OCR"]
  )
}
