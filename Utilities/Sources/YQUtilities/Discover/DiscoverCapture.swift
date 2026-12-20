// SPDX-License-Identifier: GPL-3.0-or-later

extension DiscoverBuiltIn {
    static let capture = DiscoverBuiltIn(
        id: "capture",
        title: "Capture",
        symbol: "camera.viewfinder",
        alternative: "CleanShot X",
        summary: "Copy a selection and save it to Pictures.",
        details: "Select an area to save a PNG to Pictures and copy it to the clipboard. Orbit adds the file to Shelf if there’s room. This comparison covers still captures only.",
        enableHint: "Enable adds the shortcut. Screen capture may require macOS permission.",
        sourcePath: "Sources/Orbit/FileTools.swift",
        keywords: ["screenshots", "screenshot", "selection", "region", "PNG", "Pictures", "clipboard", "Shelf"]
    )
}
