// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum Images {
    final class Cache {
        var removed = [String]()
        func removeValue(for key: String) { removed.append(key) }
    }
    static let thumbnails = Cache()
    static var directory: URL?
    static let fileIcons = NSCache<NSString, NSString>()
    static var fileIconPaths: Set<String> = ["keep", "drop"]
    static func isImageFile(atPath path: String) -> Bool { path.hasSuffix(".tiff") }

    static func check(_ suite: TestSuite, _ root: URL) throws {
        for path in fileIconPaths { fileIcons.setObject("icon", forKey: path as NSString) }
        cleanup(keeping: [], filePaths: ["keep", "new"])
        suite.expect(fileIconPaths == ["keep"] && fileIcons.object(forKey: "drop") == nil,
                     "icons pruned independently of missing image directory")
        let folder = root.appendingPathComponent("images")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        directory = folder
        let file = folder.appendingPathComponent("fixture.tiff")
        let other = folder.appendingPathComponent("other.dat")
        let context = CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = context.makeImage()!
        let bitmap = NSBitmapImageRep(cgImage: image)
        History.checkConversion(suite, png: bitmap.representation(using: .png, properties: [:])!,
                                tiff: bitmap.tiffRepresentation!)
        for orientation in 1...8 {
            let target = CGImageDestinationCreateWithURL(file as CFURL, "public.tiff" as CFString, 1, nil)!
            CGImageDestinationAddImage(target, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
            suite.expect(CGImageDestinationFinalize(target), "write image fixture")
            let size = imageDimensions(atPath: file.path)
            let expected = orientation < 5 ? (3, 2) : (2, 3)
            suite.expect(size?.width == expected.0 && size?.height == expected.1,
                         "display axes for TIFF orientation \(orientation)")
        }
        try FileManager.default.copyItem(at: file, to: other)
        suite.expect(imageDimensions(atPath: other.path) == nil, "reject non-image extension before decoding")
        cleanup(keeping: ["fixture.tiff"], filePaths: [])
        suite.expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["fixture.tiff"]
                     && thumbnails.removed == ["stored:other.dat"], "sweep only unreferenced stored previews")
    }
}

struct FinderNewFileStrings { let text = "Text" }

enum Finder {
    static var replayGuard = FinderNewFileReplayGuard()
    static var io = IO()
    struct IO { var ticket: UUID? = UUID() }
    static var enabled = true, extensionEnabled = true, quitting = false
    static var items = [FinderNewFileItem(id: FinderNewFileKind.text.itemID, enabled: false)]
    static var actions = [URL?]()
    static func enqueueCreation(of item: FinderNewFileItem, in folder: URL, ticket: UUID) { actions.append(folder) }
    static func chooseDirectory(for item: FinderNewFileItem, ticket: UUID) { actions.append(nil) }

    final class Denied: FileManager, @unchecked Sendable {
        override func moveItem(at srcURL: URL, to dstURL: URL) throws { throw POSIXError(.EACCES) }
    }

    static func check(_ suite: TestSuite, _ root: URL) throws {
        let manager = FileManager.default
        let folder = root.appendingPathComponent("destination")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let source = root.appendingPathComponent("file.txt")
        let target = folder.appendingPathComponent("file 2.txt")
        var callbacks = [URL]()
        suite.expect(move(source, into: root, fm: manager) { callbacks.append($0) } == .moved,
                     "same-folder no-op precedes existence checks")
        suite.expect(move(source, into: folder, fm: manager) { callbacks.append($0) } == .failed
                     && callbacks.isEmpty, "missing source has no progress callback")
        try Data([1]).write(to: source)
        try Data([2]).write(to: folder.appendingPathComponent("file.txt"))
        suite.expect(move(source, into: folder, fm: Denied()) == .needsPrivileges, "classify synthetic denial")
        suite.expect(move(source, into: folder.appendingPathComponent("absent"), fm: manager) == .failed,
                     "ordinary move failure does not ask for privileges")
        let result = move(source, into: folder, fm: manager) { url in
            callbacks.append(url)
            suite.expect(manager.fileExists(atPath: source.path) && !manager.fileExists(atPath: url.path),
                         "progress callback precedes filesystem move")
        }
        suite.expect(try result == .moved && callbacks == [target] && Data(contentsOf: target) == Data([1]),
                     "move to the exact deduplicated destination")

        let request = FinderNewFileRequest(kind: .text, directory: root)
        handle(request)
        items[0].enabled = true
        quitting = true
        handle(request)
        quitting = false
        extensionEnabled = false
        handle(request)
        suite.expect(actions.isEmpty, "disabled, quitting and unelected requests are ignored")
        extensionEnabled = true
        handle(request)
        handle(request)
        let picker = FinderNewFileRequest(choosingDirectoryFor: items[0].id)
        io.ticket = nil
        handle(picker)
        io.ticket = UUID()
        handle(picker)
        suite.expect(actions == [root], "invalid configuration preserves replay eligibility, missing ticket consumes it")
        handle(.init(choosingDirectoryFor: items[0].id))
        suite.expect(actions == [root, nil], "custom request reaches picker exactly once")
    }
}

final class Organizer {
    enum DefaultsKey { static let whatsAppOrganizerDestinationPath = "path" }
    final class UserDefaults {
        static let standard = UserDefaults()
        var value = "initial"
        func set(_ path: String, forKey: String) { value = path }
    }
    var downloadsURL: URL?
    var synced = [String]()
    func syncWithPreferences() { synced.append(UserDefaults.standard.value) }

    func check(_ suite: TestSuite, _ root: URL) {
        suite.expect(!setDestination(nil), "reset requires a downloads root")
        downloadsURL = root
        let folder = root.appendingPathComponent("destination")
        suite.expect(!setDestination(folder.appendingPathComponent("..")) &&
                     !setDestination(folder.appendingPathComponent("file.txt")) &&
                     !setDestination(root.appendingPathComponent("missing")) &&
                     synced.isEmpty && UserDefaults.standard.value == "initial", "invalid destinations are inert")
        suite.expect(setDestination(folder.appendingPathComponent(".")) && setDestination(nil) &&
                     synced == [folder.standardizedFileURL.path, ""], "persist before resync including reset")
    }
}
