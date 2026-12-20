// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

final class ExportTests {
    private var folder: URL!
    private let fm = FileManager.default
    private let secret = "PRIVATE-DATA-ANNOTATION-93819"

    func setUpWithError() throws {
        folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    func tearDownWithError() throws { try fm.removeItem(at: folder) }

    private func fixture(
        orientation: Int = 1, type: UTType = .tiff, width: Int = 24,
        height: Int = 16, hidden: CGFloat = 1
    ) throws -> URL {
        let url = folder.appendingPathComponent(UUID().uuidString + "." + type.preferredFilenameExtension!)
        let g = try unwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // R G / B Y corners with clear and translucent pixels inside.
        for (x, y, r, b, c) in [
            (0, height - 4, 1, 0, 0), (width - 4, height - 4, 0, 1, 0),
            (0, 0, 0, 0, 1), (width - 4, 0, 1, 1, 0),
        ] {
            g.setFillColor(red: CGFloat(r), green: CGFloat(b), blue: CGFloat(c), alpha: 1)
            g.fill(CGRect(x: x, y: y, width: 4, height: 4))
        }
        g.setFillColor(red: hidden, green: 0, blue: 1, alpha: 0.5)
        g.fill(CGRect(x: 6, y: height - 6, width: 10, height: 4))
        let writer = try unwrap(
            CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation, kCGImagePropertyDPIWidth: 144,
            kCGImagePropertyDPIHeight: 144,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFImageDescription: secret,
                kCGImagePropertyTIFFArtist: secret,
            ],
            kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGComment: secret],
        ]
        CGImageDestinationAddImage(writer, try unwrap(g.makeImage()), metadata as CFDictionary)
        try check(CGImageDestinationFinalize(writer))
        return url
    }

    private struct Decoded {
        let w: Int
        let h: Int
        let bytes: [UInt8]
        init(_ data: Data) throws {
            let source = try unwrap(CGImageSourceCreateWithData(data as CFData, nil))
            try equal(CGImageSourceGetCount(source), 1)
            let image = try unwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            w = image.width
            h = image.height
            let g = try unwrap(
                CGContext(
                    data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            g.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            bytes = Array(
                UnsafeBufferPointer(start: g.data!.assumingMemoryBound(to: UInt8.self), count: 4 * w * h))
        }
        subscript(_ x: Int, _ y: Int) -> [UInt8] {
            let offset = (y * w + x) * 4
            return Array(bytes[offset..<(offset + 4)])
        }
    }

    func testAllOrientationsAndRetinaDimensions() throws {
        let colors: [[UInt8]] = [
            [255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255], [255, 255, 0, 255],
        ]
        let orders = [
            [0, 1, 2, 3], [1, 0, 3, 2], [3, 2, 1, 0], [2, 3, 0, 1],
            [0, 2, 1, 3], [2, 0, 3, 1], [3, 1, 2, 0], [1, 3, 0, 2],
        ]
        for o in 1...8 {
            let file = try ImageFile(fixture(orientation: o))
            try equal(file.size, o < 5 ? CGSize(width: 24, height: 16) : CGSize(width: 16, height: 24))
            let image = try Decoded(file.png([]))
            try equal(
                [image[0, 0], image[image.w - 1, 0], image[0, image.h - 1], image[image.w - 1, image.h - 1]],
                orders[o - 1].map { colors[$0] }, "orientation \(o)")
            let marked = try Decoded(
                file.png([Mark(tool: .redact, rect: CGRect(x: 0, y: 0, width: 2, height: 1))]))
            try equal(marked[0, 0], [0, 0, 0, 255])
            try equal(marked[1, 0], [0, 0, 0, 255])
            try equal(marked[0, 1], image[0, 1])
        }
    }

    func testRedactionEliminatesHiddenContentAndMetadata() throws {
        let url = try fixture()
        let source = try Data(contentsOf: url)
        try present(source.range(of: Data(secret.utf8)))
        let file = try ImageFile(url)
        let rect = CGRect(x: 5, y: 1, width: 12, height: 6)
        let marks = [Tool.redact, .outline, .highlight].map { Mark(tool: $0, rect: rect) }
        let target = folder.appendingPathComponent("result.png")
        try check(try file.export(marks, to: target))
        let copy = try Data(contentsOf: target)
        try equal(try Data(contentsOf: url), source)
        try absent(copy.range(of: Data(secret.utf8)))
        let result = try Decoded(copy)
        let baseline = try Decoded(source)
        for y in 0..<result.h {
            for x in 0..<result.w {
                let covered = (5..<17).contains(x) && (1..<7).contains(y)
                try equal(result[x, y], covered ? [0, 0, 0, 255] : baseline[x, y])
            }
        }
        let differentSecret = try ImageFile(fixture(hidden: 0))
        try equal(try differentSecret.png(marks), copy)
        var index = 8
        while index < copy.count {
            let count = copy[index..<index + 4].reduce(0) { $0 * 256 + Int($1) }
            let name = String(decoding: copy[index + 4..<index + 8], as: UTF8.self)
            try check(["IHDR", "IDAT", "IEND", "sRGB", "gAMA", "cHRM", "iCCP", "cICP"].contains(name), name)
            index += count + 12
        }
        try equal(index, copy.count)
    }

    func testPNGAlphaAndMarkGeometry() throws {
        let file = try ImageFile(fixture(type: .png))
        let output = try Decoded(
            file.png([
                Mark(tool: .highlight, rect: CGRect(x: 0, y: 0, width: 2, height: 4)),
                Mark(tool: .outline, rect: CGRect(x: 9, y: 4, width: 14, height: 12)),
            ]))
        try check((127...129).contains(output[7, 4][3]))
        try equal(output[7, 10], [0, 0, 0, 0])
        try equal(output[15, 10], [0, 0, 0, 0])
        try larger(output[0, 0][1], 50)
        try equal(output[2, 0], [255, 0, 0, 255])
        try larger(output[9, 10][0], 200)
        try equal(output[9, 10][3], 255)
    }

    func testCancellationCollisionAndUnreadableInput() throws {
        let source = try fixture(type: .png)
        let original = try Data(contentsOf: source)
        let file = try ImageFile(source)
        try reject(try file.export([], to: nil))
        try equal(try fm.contentsOfDirectory(atPath: folder.path).count, 1)
        try mustFail(try file.export([], to: source))
        let other = folder.appendingPathComponent("copy.png")
        try file.validate(other)
        try Data("exists".utf8).write(to: other)
        try mustFail(try file.export([], to: other))
        try mustFail(try ImageFile(other))
        try equal(try Data(contentsOf: other), Data("exists".utf8))
        let link = folder.appendingPathComponent("linked.png")
        try fm.createSymbolicLink(at: link, withDestinationURL: source)
        try mustFail(try file.export([], to: link))
        let hard = folder.appendingPathComponent("hard.png")
        try fm.linkItem(at: source, to: hard)
        try mustFail(try file.export([], to: hard))
        try mustFail(try file.export([], to: folder.appendingPathComponent("bad.jpg")))
        try equal(try Data(contentsOf: source), original)
    }

    func testDragResizeClampHistory() throws {
        let size = CGSize(width: 60, height: 40)
        let create = Drag(start: CGPoint(x: 32.3, y: 12), action: .create(.redact))
        let mark = try unwrap(create.result(at: CGPoint(x: -1, y: 3.6), size: size))
        try equal(mark.rect, CGRect(x: 0, y: 3, width: 33, height: 9))
        let move = Drag(start: .zero, action: .move(mark))
        let moved = try unwrap(move.result(at: CGPoint(x: 99, y: 93), size: size))
        try equal(moved.rect, CGRect(x: 27, y: 31, width: 33, height: 9))
        let resize = Drag(start: moved.corners[0], action: .resize(moved, opposite: moved.corners[2]))
        let resized = try unwrap(resize.result(at: CGPoint(x: 20, y: 19), size: size))
        try equal(resized.id, mark.id)
        try equal(resized.rect, CGRect(x: 20, y: 19, width: 40, height: 21))
        var history = History()
        history.commit([mark])
        history.commit([moved])
        history.didExport()
        history.commit([resized])
        try check(history.dirty)
        history.undo()
        try reject(history.dirty)
        history.redo()
        try equal(history.marks, [resized])
        history.undo()
        history.commit([])
        try reject(history.canRedo)
        history.undo()
        try equal(history.marks, [moved])
    }

    @MainActor func testBoardAtMultipleScales() throws {
        let file = try ImageFile(fixture(type: .png, width: 600, height: 420))
        for scale: CGFloat in [0.25, 1, 2.5] {
            let editor = Editor()
            editor.file = file
            let board = Board(frame: CGRect(x: 0, y: 0, width: 600 * scale, height: 420 * scale))
            board.editor = editor
            board.zoom = scale
            board.file = file
            func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
                let p = board.convert(CGPoint(x: x * scale, y: y * scale), to: nil)
                return try unwrap(
                    NSEvent.mouseEvent(
                        with: type, location: p, modifierFlags: [], timestamp: 0,
                        windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            func drag(_ x: CGFloat, _ y: CGFloat, _ u: CGFloat, _ v: CGFloat) throws {
                board.mouseDown(with: try event(.leftMouseDown, x, y))
                board.mouseDragged(with: try event(.leftMouseDragged, u, v))
                board.mouseUp(with: try event(.leftMouseUp, u, v))
            }
            editor.tool = .redact
            try drag(20, 40, 260, 180)
            try equal(editor.selected?.rect, CGRect(x: 20, y: 40, width: 240, height: 140))
            try drag(100, 120, 160, 160)
            try equal(editor.selected?.rect, CGRect(x: 80, y: 80, width: 240, height: 140))
            try drag(320, 220, 440, 320)
            try equal(editor.selected?.rect, CGRect(x: 80, y: 80, width: 360, height: 240))
            let image = try Decoded(file.png(editor.history.marks))
            try equal(image[79, 80], [0, 0, 0, 0])
            try equal(image[80, 80], [0, 0, 0, 255])
            try equal(image[439, 319], [0, 0, 0, 255])
            try equal(image[440, 319], [0, 0, 0, 0])
            board.mouseDown(with: try event(.leftMouseDown, 180, 170))
            board.mouseDragged(with: try event(.leftMouseDragged, 200, 190))
            board.cancelOperation(nil)
            board.mouseUp(with: try event(.leftMouseUp, 200, 190))
            try equal(editor.selected?.rect, CGRect(x: 80, y: 80, width: 360, height: 240))
            editor.delete()
            try check(editor.history.marks.isEmpty)
            editor.undo()
            try equal(editor.history.marks.count, 1)
            editor.redo()
            try check(editor.history.marks.isEmpty)
        }
    }

    func testLossyInputAndBadFrames() throws {
        let input = try fixture(orientation: 6, type: .jpeg, width: 240, height: 160)
        let file = try ImageFile(input)
        try equal(file.size, CGSize(width: 160, height: 240))
        let visible = try Decoded(file.png([]))
        try larger(visible[1, 1][2], 100)
        try larger(visible[158, 1][0], 100)
        let data = try file.png([Mark(tool: .redact, rect: CGRect(origin: .zero, size: file.size))])
        try absent(data.range(of: Data(secret.utf8)))
        let image = try Decoded(data)
        try equal(image[image.w - 1, image.h - 1], [0, 0, 0, 255])
        try equal(image[0, 0], [0, 0, 0, 255])
        let source = try ImageFile(fixture())
        let pages = folder.appendingPathComponent("pages.tiff")
        let writer = try unwrap(
            CGImageDestinationCreateWithURL(pages as CFURL, UTType.tiff.identifier as CFString, 2, nil))
        for _ in 0..<2 { CGImageDestinationAddImage(writer, source.pixels, nil) }
        try check(CGImageDestinationFinalize(writer))
        try mustFail(try ImageFile(pages))
        let large = try fixture(type: .png, width: 32769, height: 12)
        do {
            _ = try ImageFile(large)
            throw Failure("Oversize input accepted", #line)
        } catch ImageError.tooLarge {}
    }

    func testConcurrentCopies() throws {
        let file = try ImageFile(fixture(type: .png))
        let path = folder.appendingPathComponent("simultaneous.png")
        let lock = NSLock()
        var successes = 0
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            if (try? file.export([], to: path)) == true {
                lock.lock()
                successes += 1
                lock.unlock()
            }
        }
        try equal(successes, 1)
        try equal(try Data(contentsOf: path), try file.png([]))
        try equal(try fm.contentsOfDirectory(atPath: folder.path).count, 2)
    }

    @MainActor func testWorkspaceLabels() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXManualAccessibility"))
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        let editor = Editor()
        editor.file = try ImageFile(fixture(type: .png))
        let view = NSHostingView(rootView: Workspace(editor: editor))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 820, height: 480),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        editor.window = window
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        // Some SwiftUI accessibility elements expose the AppKit selectors
        // without declaring full NSAccessibilityProtocol conformance.
        func labels(_ element: NSObject) -> [String] {
            func value(_ name: String) -> Any? {
                guard element.responds(to: NSSelectorFromString(name)) else { return nil }
                return element.value(forKey: name)
            }
            let children = value("accessibilityChildren") as? [NSObject] ?? []
            let own =
                (value("accessibilityRole") as? String) == "AXButton"
                ? ["accessibilityLabel", "accessibilityTitle"].compactMap { value($0) as? String } : []
            return own + children.flatMap(labels)
        }
        let names = labels(view)
        print("Toolbar buttons", names)
        for label in ["Open image", "Zoom out", "Zoom in"] {
            try check(names.contains(label), label)
        }
    }

    func testFreshExportName() throws {
        let original = folder.appendingPathComponent("Review.png")
        try fm.copyItem(at: fixture(type: .png), to: original)
        let file = try ImageFile(original)
        for name in ["Review Marked.png", "Review Marked 2.png", "Review Marked 3.png"] {
            try equal(file.suggestedName(in: folder), name)
            try file.export([], to: folder.appendingPathComponent(name))
        }
        let other = folder.appendingPathComponent("other")
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        try equal(file.suggestedName(in: other), "Review Marked.png")
    }
}
