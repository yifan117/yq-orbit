// SPDX-License-Identifier: GPL-3.0-or-later
// Run with test-capture.sh. Compile the host actions against isolated fixtures.
import AppKit

@MainActor final class OrbitState {
    typealias FileManager = FixturePictures
    typealias LocalTask = FixturePicker
    typealias NSPasteboard = FixtureClipboard

    var expanded = true
    var files: [URL] = []
    var notice: (String, URL?)?

    func notify(_ symbol: String, _ message: String, _ url: URL?) {
        notice = (message, url)
    }
}

@MainActor enum FixturePictures {
    static let `default` = FixturePictures.self
    static var directory: URL!

    static func urls(for kind: Foundation.FileManager.SearchPathDirectory,
                     in domain: Foundation.FileManager.SearchPathDomainMask) -> [URL] {
        precondition(kind == .picturesDirectory && domain == .userDomainMask)
        return [directory]
    }
}

@MainActor enum FixturePicker {
    static var selection: Data?
    static var requests = 0

    static func run(_ executable: String, _ args: [String]) async throws -> String {
        precondition(executable == "/usr/sbin/screencapture")
        precondition(args.count == 3 && args[0] == "-i" && args[1] == "-x")
        let output = URL(fileURLWithPath: args[2])
        precondition(output.deletingLastPathComponent().path == FixturePictures.directory.path)
        precondition(output.pathExtension == "png")
        requests += 1
        guard let selection else { throw CocoaError(.executableLoad) }
        try selection.write(to: output, options: .withoutOverwriting)
        return ""
    }
}

@MainActor final class FixtureClipboard {
    static let general = FixtureClipboard()
    var images: [NSImage] = []
    var clears = 0

    func clearContents() {
        clears += 1
        images.removeAll()
    }

    @discardableResult func writeObjects(_ objects: [NSImage]) -> Bool {
        images = objects
        return true
    }
}

@main @MainActor enum DiscoverCaptureTests {
    static func main() async throws {
        let entry = DiscoverBuiltIn.capture
        precondition(entry.id == "capture" && entry.title == "Capture")
        precondition(entry.symbol == "camera.viewfinder" && entry.alternative == "CleanShot X")
        precondition(entry.summary == "Copy a selection and save it to Pictures.")
        precondition(entry.details == "Select an area to save a PNG to Pictures and copy it to the clipboard. Orbit adds the file to Shelf if there’s room. This comparison covers still captures only.")
        precondition(entry.enableHint == "Enable adds the shortcut. Screen capture may require macOS permission.")
        precondition(entry.sourcePath == "Sources/Orbit/FileTools.swift")
        precondition(entry.keywords.contains("screenshots") && entry.keywords.contains("region"))

        // Check the existing Open destination separately from the action it presents.
        let host = try String(contentsOfFile: "Sources/Orbit/OrbitApp.swift", encoding: .utf8)
        let desktop = try String(contentsOfFile: "Sources/Orbit/Desktop.swift", encoding: .utf8)
        let tools = try String(contentsOfFile: "Sources/Orbit/Tools.swift", encoding: .utf8)
        precondition(host.contains("case .capture: state.openTools(.capture)"))
        let palette = desktop.components(separatedBy: "func palette(tool: Tool? = nil, deliberate: Bool = false, tab: Tab = .tools) {")[1]
            .components(separatedBy: "\n  }")[0]
        precondition(palette.contains("state.tool = tool") && palette.contains("state.expanded = true"))
        precondition(palette.contains("state.select(tab, reduceMotion: true)") && !palette.contains("capture()"))
        precondition(tools.contains("case .capture, .files, .color: Button(tool.rawValue) { launch(tool) }"))
        precondition(tools.contains("case .capture: state.capture()"))
        precondition(FixturePicker.requests == 0)
        print("PASS Capture metadata and host button wiring (source check)")

        let pictures = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Test Pictures")
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: false)
        FixturePictures.directory = pictures
        let canvas = CGContext(data: nil, width: 12, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        canvas.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        canvas.fill(CGRect(x: 3, y: 2, width: 6, height: 4))
        let region = canvas.makeImage()!.cropping(to: CGRect(x: 3, y: 2, width: 6, height: 4))!
        let png = NSBitmapImageRep(cgImage: region).representation(using: .png, properties: [:])!
        let board = FixtureClipboard.general
        let state = OrbitState()
        FixturePicker.selection = png
        try await perform(state)
        precondition(state.files.count == 1 && FixturePicker.requests == 1)
        let saved = state.files[0]
        let data = try Data(contentsOf: saved)
        precondition(data == png && state.notice?.1 == saved)
        precondition(board.clears == 1 && board.images.count == 1)
        let copied = board.images[0]
        let pixels = copied.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        precondition(pixels.width == 6 && pixels.height == 4)
        let colour = NSBitmapImageRep(cgImage: pixels).colorAt(x: 2, y: 1)!.usingColorSpace(.sRGB)!
        let expected = NSBitmapImageRep(data: png)!.colorAt(x: 2, y: 1)!.usingColorSpace(.sRGB)!
        precondition(colour == expected && colour.alphaComponent == 1 && colour.redComponent > 0.95)
        print("PASS interactive selection, PNG in Pictures, same URL on Shelf, cropped image on clipboard")

        FixturePicker.selection = nil
        try await perform(state)
        let afterCancel = try FileManager.default.contentsOfDirectory(atPath: pictures.path)
        precondition(afterCancel == [saved.lastPathComponent] && state.files == [saved])
        precondition(board.clears == 1 && board.images.count == 1 && board.images[0] === copied)
        precondition(state.notice?.1 == nil && state.notice?.0 == "Capture cancelled or unavailable")
        print("PASS cancellation leaves Pictures, Shelf and clipboard unchanged")

        let full = (0..<24).map { pictures.appendingPathComponent("file-\($0)") }
        state.files = full
        FixturePicker.selection = png
        try await perform(state)
        let second = state.notice!.1!
        let secondData = try Data(contentsOf: second)
        precondition(second != saved && secondData == png && state.files == full)
        precondition(board.clears == 2 && board.images.count == 1 && FixturePicker.requests == 3)
        print("PASS full Shelf preserved, new PNG saved and copied")
    }

    static func perform(_ state: OrbitState) async throws {
        state.notice = nil
        state.expanded = true
        state.capture()
        precondition(!state.expanded)
        for _ in 0..<300 {
            if state.notice != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        fatalError("Capture did not finish")
    }
}
