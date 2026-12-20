extension DiscoverBuiltIn {
    static let tiling = DiscoverBuiltIn(
        id: "tiling",
        title: "Tile windows",
        symbol: "rectangle.split.2x1",
        alternative: "Magnet",
        summary: "Move a window left, right or full width.",
        details: "Choose Left, Fill or Right, or drop a window at the notch. Requires Accessibility. Some apps limit resizing.",
        enableHint: "Enable adds the shortcut. Allow Accessibility for Orbit in System Settings before moving a window.",
        sourcePath: "Sources/Orbit/Desktop.swift",
        keywords: ["window tiling", "snap", "split screen", "left", "fill", "right", "drag", "notch"]
    )
}
