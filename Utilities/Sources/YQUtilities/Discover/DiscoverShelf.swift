// SPDX-License-Identifier: GPL-3.0-or-later

extension DiscoverBuiltIn {
    static let shelf = DiscoverBuiltIn(
        id: "shelf",
        title: "File shelf",
        symbol: "tray",
        alternative: "Dropover",
        summary: "Hold files in the notch between drags.",
        details: "Drop up to 24 files on the notch, then drag items out to another app. The shelf lives in Orbit’s notch.",
        enableHint: "Enable adds a shortcut to Shelf. Existing files and tabs stay in place.",
        sourcePath: "Sources/Orbit/Island.swift",
        keywords: ["Moving files", "Finder", "drag and drop", "folders"]
    )
}
