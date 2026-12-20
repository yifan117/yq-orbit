// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import AppKit

enum OrbitCaptureRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Tools = QuickToolsSupport
        suite.expect(Tools.gridIndex(after: 5, count: 7, flow: .columns(rows: 3), direction: .down) == 5,
                     "a column rail stops before the next column")
        suite.expect(Tools.gridIndex(after: 3, count: 7, flow: .columns(rows: 3), direction: .right) == 6,
                     "a rail can move onto the only cell of its final column")
        suite.expect(Tools.gridIndex(after: 4, count: 7, flow: .columns(rows: 3), direction: .right) == 4,
                     "a short column has no target for the second row")
        let lines: [Tools.RecognizedLine] = [
            .init(text: " 한 ", x: 0, y: 0.1),
            .init(text: "文 ", x: 0.7, y: 0.805),
            .init(text: " 中", x: 0.2, y: 0.8),
            .init(text: "  ", x: 0.1, y: 0.3)
        ]
        let codes = lines.map { Tools.DecodedBarcode(payload: $0.text, x: $0.x, y: $0.y) }
        suite.expect(Tools.joinedRecognizedText(lines, removingLineBreaks: true) == "中文 한",
                     "CJK joins across close baselines while Korean retains a space")
        suite.expect(Tools.joinedBarcodePayloads(codes) == " 中\n文 \n 한 ",
                     "codes follow reading order without trimming nonempty payloads")
        checkImages(suite)
        checkHistory(suite)
    }

    private static func checkImages(_ suite: TestSuite) {
        let bounds = CGRect(x: 0, y: 0, width: 31, height: 17)
        guard let canvas = CGContext(data: nil, width: 31, height: 17, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            suite.expect(false, "allocate odd-width capture")
            return
        }
        canvas.setFillColor(CGColor(gray: 1, alpha: 1))
        canvas.fill(bounds)
        guard let opaque = canvas.makeImage() else {
            suite.expect(false, "snapshot opaque capture")
            return
        }
        canvas.clear(CGRect(x: 30, y: 0, width: 1, height: 1))
        guard let transparent = canvas.makeImage(),
              let file = ScreenshotImageFile.encode(.init(image: transparent, scale: 2), preferredFormat: .jpeg),
              let input = ScreenshotImageImport(data: file.data), let decoded = input.decode() else {
            suite.expect(false, "round trip a single transparent corner")
            return
        }
        suite.expect(file.format == .png && input.sourceFormat == .png && input.pixelSize == bounds.size,
                     "one transparent pixel forces lossless export")
        suite.expect(abs(decoded.scale - 2) < 0.01, "PNG fallback retains retina density")
        let jpeg = ScreenshotImageFile.encode(.init(image: opaque, scale: 2), preferredFormat: .jpeg)
        suite.expect(jpeg?.format == .jpeg, "row padding does not introduce transparency")

        let area = CGRect(x: 2, y: 2, width: 7, height: 5)
        let cache = ScreenshotRenderer.EraseCache()
        cache.beginPass(image: opaque, textRuns: nil)
        guard let first = cache.patch(for: area, in: opaque) else {
            suite.expect(false, "erase can sample a flat background")
            return
        }
        cache.beginPass(image: opaque, textRuns: nil)
        suite.expect(cache.patch(for: area.insetBy(dx: 0.2, dy: 0.2), in: opaque)?.image === first.image,
                     "fractional moves within the same pixel envelope reuse the fill")
        cache.beginPass(image: opaque, textRuns: [])
        let next = cache.patch(for: area, in: opaque)
        suite.expect(next != nil && next?.image !== first.image, "finished recognition invalidates pending fills")

        let layers = ScreenshotRenderer.ImageLayerCache()
        let mark = ScreenshotSupport.Annotation(tool: .pixelate, rect: area, blurStyle: .erase)
        let layer = ScreenshotSupport.Annotation(tool: .image, rect: area, imageAsset: .init(image: transparent))
        layers.beginPass(base: opaque)
        let source = layers.sources(for: mark, images: [layer], original: .init(textRuns: []))
        suite.expect(source?.textRuns == [area] && source?.image?.width == 17,
                     "erase reads the clipped margin and treats pasted pixels as unrecognised text")
        let repeatSource = layers.sources(for: mark, images: [layer], original: .none)
        suite.expect(repeatSource?.image === source?.image && repeatSource?.textRuns == nil,
                     "reusing a composite does not reuse the first caller’s recognition state")
        var replaced = layer
        replaced.imageAsset = .init(image: transparent)
        let other = layers.sources(for: mark, images: [replaced], original: .none)
        suite.expect(other?.image != nil && other?.image !== source?.image,
                     "identical geometry and pixels do not alias a replacement asset")
        layers.beginPass(base: opaque)
        layers.beginPass(base: opaque)
        let remade = layers.sources(for: mark, images: [layer], original: .none)
        suite.expect(remade?.image != nil && remade?.image !== source?.image && remade?.textRuns == nil,
                     "an unused erase composite expires and pending recognition stays pending")
    }

    private static func checkHistory(_ suite: TestSuite) {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = RecentCaptureStore(directoryURL: root)
        do {
            try manager.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: root) }
            let fresh = root.appendingPathComponent("new", isDirectory: true)
            let empty = RecentCaptureStore(directoryURL: fresh)
            suite.expect(empty.loadIfNeeded() && empty.persist(), "a new cache can commit empty history")
            let saved = try Data(contentsOf: fresh.appendingPathComponent("history.json"))
            suite.expect(saved == Data("[]".utf8), "the first empty index is materialised on disk")
            let owned = root.appendingPathComponent("\(UUID().uuidString)-thumbnail.png")
            let unrelated = root.appendingPathComponent("other.png")
            let index = root.appendingPathComponent("history.json")
            try Data([1]).write(to: owned)
            try Data([2]).write(to: unrelated)
            suite.expect(!store.loadIfNeeded() && !store.persist() && manager.fileExists(atPath: owned.path),
                         "a missing index with a thumbnail cannot authorise cleanup")
            try Data("[]".utf8).write(to: index)
            suite.expect(store.loadIfNeeded() && store.persist(), "the same store retries a recovered index")
            suite.expect(!manager.fileExists(atPath: owned.path) && manager.fileExists(atPath: unrelated.path),
                         "unchanged history still cleans only unreferenced capture names")
        } catch {
            suite.expect(false, "temporary history fixture failed with \(error)")
        }
    }
}
