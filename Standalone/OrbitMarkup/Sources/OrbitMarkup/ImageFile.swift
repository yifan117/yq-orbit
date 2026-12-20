// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageError: LocalizedError {
    case invalid, tooLarge, encode, collision, destination

    var errorDescription: String? {
        switch self {
        case .invalid: "Choose a readable, single-frame PNG, JPEG or TIFF image."
        case .tooLarge: "Choose an image up to 50 megapixels and 32,768 pixels per side."
        case .encode: "Couldn’t create the PNG. Try a smaller image."
        case .collision: "That name is already in use. Choose a new name for the PNG copy."
        case .destination: "Choose a different local file with a .png extension."
        }
    }
}

struct ImageFile {
    static let types: [UTType] = [.png, .jpeg, .tiff]
    let url: URL
    let pixels: CGImage
    var size: CGSize { CGSize(width: pixels.width, height: pixels.height) }
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    init(_ url: URL) throws {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let type = CGImageSourceGetType(source),
            Self.types.contains(where: { $0.identifier == type as String }),
            CGImageSourceGetCount(source) == 1,
            let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let w = info[kCGImagePropertyPixelWidth] as? Int,
            let h = info[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0
        else { throw ImageError.invalid }
        guard w <= 32768, h <= 32768, w * h <= 50_000_000 else { throw ImageError.tooLarge }
        guard
            let raster = CGImageSourceCreateImageAtIndex(
                source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw ImageError.invalid }
        let orientation = info[kCGImagePropertyOrientation] as? Int ?? 1
        let rotated = (5...8).contains(orientation)
        // Map raw image edges to upright pixels in Quartz's bottom-left coordinates.
        let x = CGFloat(w)
        let y = CGFloat(h)
        let transform: CGAffineTransform
        switch orientation {
        case 1: transform = .identity
        case 2: transform = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: x, ty: 0)
        case 3: transform = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: x, ty: y)
        case 4: transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: y)
        case 5: transform = CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: y, ty: x)
        case 6: transform = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: x)
        case 7: transform = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: y, ty: 0)
        default: throw ImageError.invalid
        }
        guard
            let context = CGContext(
                data: nil, width: rotated ? h : w, height: rotated ? w : h,
                bitsPerComponent: 8, bytesPerRow: 0, space: Self.space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ImageError.invalid }
        context.concatenate(transform)
        context.interpolationQuality = .none
        context.draw(raster, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let copy = context.makeImage() else { throw ImageError.invalid }
        self.pixels = copy
        self.url = url
    }

    func png(_ marks: [Mark]) throws -> Data {
        guard
            let context = CGContext(
                data: nil, width: pixels.width, height: pixels.height,
                bitsPerComponent: 8, bytesPerRow: 0, space: Self.space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ImageError.encode }
        context.draw(pixels, in: CGRect(origin: .zero, size: size))
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        Mark.paint(marks, in: context)

        let data = NSMutableData()
        guard let flat = context.makeImage(),
            let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw ImageError.encode }
        // Only the newly painted buffer reaches ImageIO. No original properties or thumbnail.
        CGImageDestinationAddImage(writer, flat, nil)
        guard CGImageDestinationFinalize(writer) else { throw ImageError.encode }
        return try Self.pixelChunks(data as Data)
    }

    // Even a new CGContext can acquire an automatic eXIf chunk from ImageIO.
    // Keep only image data and the standard colour information for our sRGB buffer.
    private static func pixelChunks(_ encoded: Data) throws -> Data {
        let allowed: Set<String> = [
            "IHDR", "PLTE", "tRNS", "IDAT", "IEND", "sRGB", "gAMA", "cHRM", "iCCP", "cICP",
        ]
        var clean = Data(encoded.prefix(8))
        var offset = 8
        while offset + 12 <= encoded.count {
            let length = encoded[offset..<(offset + 4)].reduce(0) { $0 * 256 + Int($1) }
            let end = offset + length + 12
            guard end <= encoded.count else { throw ImageError.encode }
            let type = String(decoding: encoded[(offset + 4)..<(offset + 8)], as: UTF8.self)
            if allowed.contains(type) { clean.append(encoded[offset..<end]) }
            if type == "IEND" { return clean }
            offset = end
        }
        throw ImageError.encode
    }

    // Give the panel a fresh name. Exclusive rename remains the final collision check.
    func suggestedName(in directory: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent + " Marked"
        for number in 1...100 {
            let name = stem + (number == 1 ? "" : " \(number)") + ".png"
            do {
                try validate(directory.appendingPathComponent(name))
                return name
            } catch ImageError.collision {
                continue
            } catch {
                break
            }
        }
        return stem + " " + UUID().uuidString.prefix(8) + ".png"
    }

    func validate(_ target: URL) throws {
        guard target.isFileURL, target.pathExtension.lowercased() == "png",
            target.standardizedFileURL != url.standardizedFileURL
        else { throw ImageError.destination }
        var info = stat()
        if lstat(target.path, &info) == 0 { throw ImageError.collision }
        if errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    @discardableResult
    func export(_ marks: [Mark], to destination: URL?) throws -> Bool {
        guard let destination else { return false }
        try validate(destination)
        let data = try png(marks)
        let folder = destination.deletingLastPathComponent().appendingPathComponent(
            ".markup-" + UUID().uuidString)
        let manager = FileManager.default
        try manager.createDirectory(
            at: folder, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        let staged = folder.appendingPathComponent("copy.png")
        try data.write(to: staged, options: .withoutOverwriting)
        // Close the race between panel validation and export without replacing any file.
        if renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
            let code = errno
            if code == EEXIST { throw ImageError.collision }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return true
    }
}
