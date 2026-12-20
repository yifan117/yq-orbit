// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Separated metadata probing and AppKit fallback.
// Modified by YQ Software Solutions on 2026-12-20. Resolve pasteboard candidates before falling back to a rendered image.

import AppKit
import ImageIO
import UniformTypeIdentifiers

/// AppKit can read the original NSURL directly. Its Swift overlay takes a path URL.
@objc private protocol ScreenshotFileImageReader {
    @objc(imageRepsWithContentsOfURL:)
    static func representationsForFile(_ file: NSURL) -> [NSImageRep]?
}

/// Reads encoded dimensions before decoding, so declining a large file allocates no bitmap.
struct ScreenshotImageImport {
    static let maximumDimension = 6_000
    private let source: CGImageSource
    private let sourceIndex: Int
    let pixelSize: CGSize
    let sourceFormat: MediaImageFormat
    private let scale: CGFloat

    var requiresSizeChoice: Bool {
        max(pixelSize.width, pixelSize.height) > CGFloat(Self.maximumDimension)
    }

    var reducedMaximumDimension: Int {
        let size = MediaImageResizeMode.maxDimension(Self.maximumDimension).targetSize(for: pixelSize)
        return Int(max(size.width, size.height))
    }

    private init?(source: CGImageSource) {
        let primary = CGImageSourceGetPrimaryImageIndex(source)
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, primary, nil) as NSDictionary?
        else { return nil }
        func number(_ key: CFString) -> Double? { (info[key] as? NSNumber)?.doubleValue }
        guard let w = number(kCGImagePropertyPixelWidth), w > 0,
              let h = number(kCGImagePropertyPixelHeight), h > 0 else { return nil }

        self.source = source
        sourceIndex = primary
        sourceFormat = Self.format(of: source)
        let pixels = CGSize(width: w, height: h)
        let orientation = (info[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        pixelSize = (5...8).contains(orientation) ? CGSize(width: h, height: w) : pixels
        // Density tags describe the encoded axes, before orientation.
        let points = CGSize(width: w * 72 / (number(kCGImagePropertyDPIWidth) ?? 72),
                            height: h * 72 / (number(kCGImagePropertyDPIHeight) ?? 72))
        scale = ScreenshotSupport.clipboardImageScale(pixelSize: pixels, pointSize: points)
    }

    private static func format(of source: CGImageSource) -> MediaImageFormat {
        guard CGImageSourceGetCount(source) == 1,
              let identifier = CGImageSourceGetType(source) as String? else { return .png }
        switch identifier {
        case UTType.jpeg.identifier: return .jpeg
        case UTType.heic.identifier: return .heic
        default: return .png
        }
    }

    init?(url: URL) {
        self.init(file: url as NSURL)
    }

    init?(file: NSURL) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        if let source = CGImageSourceCreateWithURL(file as CFURL, options),
           let metadata = Self(source: source) {
            self = metadata
            return
        }
        guard let tiff = Self.fallbackImage(file)?.tiffRepresentation else { return nil }
        self.init(data: tiff)
    }

    private static func fallbackImage(_ file: NSURL) -> NSImage? {
        guard file.isFileReferenceURL() else { return NSImage(contentsOf: file as URL) }
        // Preserve file references when asking the native reader for representations.
        let reader: AnyClass = NSImageRep.self
        guard let reps = reader.representationsForFile?(file), let size = reps.first?.size else { return nil }
        let image = NSImage(size: size)
        image.addRepresentations(reps)
        return image
    }

    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        self.init(source: source)
    }

    init?(pasteboard: NSPasteboard) {
        // Probe a file first and defer costly synthesized representations
        // until every available encoded format has failed.
        func encodedInput() -> Self? {
            if let file = Self.fileURL(from: pasteboard), let input = Self(url: file) { return input }
            for type in [UTType.png, .jpeg, .heic, .tiff] {
                let key = NSPasteboard.PasteboardType(type.identifier)
                guard let bytes = pasteboard.data(forType: key) else { continue }
                if let input = Self(data: bytes) { return input }
            }
            return nil
        }
        guard let input = encodedInput() ?? NSImage(pasteboard: pasteboard)?.tiffRepresentation
            .flatMap({ Self(data: $0) }) else { return nil }
        self = input
    }

    static func fileURL(from pasteboard: NSPasteboard) -> URL? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier]
        ]
        return (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [NSURL])?.first as URL?
    }

    func decode() -> (image: CGImage, scale: CGFloat)? {
        guard let image = MediaImageProcessing.decode(source, at: sourceIndex,
                                                      maximumDimension: reducedMaximumDimension) else { return nil }
        return (image, scale)
    }
}
