// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Rebuild media sizing, rename expansion, profile transfers and file collision handling.
// YQ modification 2026-12-20 — Validate oriented image dimensions and clear output visibility flags in one path lookup.

import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MediaTool: String, CaseIterable, Identifiable {
    case videoCompressor, gifMaker, imageCompressor, textExtractor

    var id: String { rawValue }

    var inputTypes: [UTType] {
        switch self {
        case .videoCompressor, .gifMaker:
            return [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        case .imageCompressor, .textExtractor:
            return [.image]
        }
    }

    func acceptsInputs(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, self == .imageCompressor || urls.count == 1 else { return false }
        return urls.allSatisfy { url in
            guard url.isFileURL else { return false }
            // Follow the selected link for its current type, keeping the user's
            // original URL for display and output naming.
            var current = url.resolvingSymlinksInPath()
            current.removeAllCachedResourceValues()
            guard let values = try? current.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { return false }
            return MediaSupport.inputMatchesTool(contentType: values.contentType, inputTypes: inputTypes)
        }
    }
}

/// A cancelled duration lookup remains resumable, while a successful lookup
/// stays attached to its input and tool instead of resetting a user's trim.
struct MediaDurationLoading {
    struct Request: Equatable {
        let id = UUID()
        let url: URL
        let tool: MediaTool
    }
    private var loaded: Request?
    private(set) var pending: Request?

    mutating func reset() { self = Self() }
    mutating func cancel() { pending = nil }

    mutating func start(url: URL?, tool: MediaTool) -> Request? {
        guard let url, tool == .videoCompressor || tool == .gifMaker else { reset(); return nil }
        guard loaded?.url != url || loaded?.tool != tool else { return nil }
        let request = Request(url: url, tool: tool)
        pending = request
        return request
    }

    mutating func finish(_ request: Request, duration: Double?) -> Double? {
        guard pending == request else { return nil }
        pending = nil
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        let rounded = (duration * 10).rounded() / 10
        guard rounded.isFinite, rounded > 0 else { return nil }
        loaded = request
        return rounded
    }
}

enum MediaImageFormat: String, CaseIterable, Codable, Identifiable {
    case jpeg, heic, png, pdf

    var id: String { rawValue }

    var contentType: UTType {
        switch self {
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .png: return .png
        case .pdf: return .pdf
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .png: return "png"
        case .pdf: return "pdf"
        }
    }

    static func sanitized(_ value: String) -> MediaImageFormat {
        MediaImageFormat(rawValue: value) ?? .jpeg
    }
}

enum MediaImageResizeKind: String, CaseIterable, Codable, Identifiable {
    case none, maxDimension, width, height, exact

    var id: String { rawValue }

    static func sanitized(_ value: String) -> MediaImageResizeKind {
        MediaImageResizeKind(rawValue: value) ?? .maxDimension
    }
}

enum MediaImageExactResizeMode: String, CaseIterable, Codable, Identifiable {
    case stretch, fit, fill

    var id: String { rawValue }

    static func sanitized(_ value: String) -> MediaImageExactResizeMode {
        MediaImageExactResizeMode(rawValue: value) ?? .stretch
    }
}

struct MediaImageResizeMode: Codable, Equatable {
    var kind: MediaImageResizeKind
    var maxDimension: Int
    var width: Int
    var height: Int
    var exactMode: MediaImageExactResizeMode

    init(kind: MediaImageResizeKind = .maxDimension,
         maxDimension: Int = 1600,
         width: Int = 1600,
         height: Int = 1200,
         exactMode: MediaImageExactResizeMode = .stretch) {
        self.kind = kind
        self.maxDimension = MediaSupport.sanitizedImageDimension(maxDimension, fallback: 1600)
        self.width = MediaSupport.sanitizedImageDimension(width, fallback: 1600)
        self.height = MediaSupport.sanitizedImageDimension(height, fallback: 1200)
        self.exactMode = exactMode
    }

    private enum CodingKeys: String, CodingKey {
        case kind, maxDimension, width, height, exactMode
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        let kind = try fields.decodeIfPresent(String.self, forKey: .kind)
        let mode = try fields.decodeIfPresent(String.self, forKey: .exactMode)
        // Legacy profiles may omit individual fields. Leave dimension validation
        // to the same initializer used for a newly configured resize.
        try self.init(
            kind: kind.map(MediaImageResizeKind.sanitized) ?? defaults.kind,
            maxDimension: fields.decodeIfPresent(Int.self, forKey: .maxDimension) ?? defaults.maxDimension,
            width: fields.decodeIfPresent(Int.self, forKey: .width) ?? defaults.width,
            height: fields.decodeIfPresent(Int.self, forKey: .height) ?? defaults.height,
            exactMode: mode.map(MediaImageExactResizeMode.sanitized) ?? defaults.exactMode
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(maxDimension, forKey: .maxDimension)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encode(exactMode, forKey: .exactMode)
    }

    static let none = MediaImageResizeMode(kind: .none)

    static func maxDimension(_ value: Int) -> MediaImageResizeMode {
        MediaImageResizeMode(kind: .maxDimension, maxDimension: value)
    }

    static func width(_ value: Int) -> MediaImageResizeMode {
        MediaImageResizeMode(kind: .width, width: value)
    }

    static func height(_ value: Int) -> MediaImageResizeMode {
        MediaImageResizeMode(kind: .height, height: value)
    }

    static func exact(width: Int, height: Int,
                      mode: MediaImageExactResizeMode = .stretch) -> MediaImageResizeMode {
        MediaImageResizeMode(kind: .exact, width: width, height: height, exactMode: mode)
    }

    func targetSize(for source: CGSize) -> CGSize {
        let image = MediaDimensions(source)
        let requested = CGSize(width: max(1, width), height: max(1, height))
        let output: CGSize
        switch kind {
        case .none:
            output = image.size
        case .maxDimension:
            output = image.fitting(limit: maxDimension)
        case .width:
            output = CGSize(width: requested.width, height: requested.width * image.size.height / image.size.width)
        case .height:
            output = CGSize(width: requested.height * image.size.width / image.size.height, height: requested.height)
        case .exact:
            return requested
        }
        return MediaSupport.integralImageSize(width: output.width, height: output.height)
    }
}

/// Keep fractional pixel extents until the specific renderer chooses rounding.
private struct MediaDimensions {
    let size: CGSize
    var longest: CGFloat { max(size.width, size.height) }

    init(_ size: CGSize) {
        self.size = CGSize(width: max(1, abs(size.width)), height: max(1, abs(size.height)))
    }

    func fitting(limit: Int) -> CGSize {
        scaled(by: CGFloat(max(1, limit)) / longest)
    }

    func decoded(for target: MediaDimensions, mode: MediaImageExactResizeMode) -> CGSize {
        let x = target.size.width / size.width
        let y = target.size.height / size.height
        // Stretch also needs enough pixels to sample the more demanding axis.
        return scaled(by: mode == .fit ? min(x, y) : max(x, y))
    }

    private func scaled(by ratio: CGFloat) -> CGSize {
        let factor = min(1, max(0, ratio))
        return CGSize(width: size.width * factor, height: size.height * factor)
    }
}

enum MediaImageWatermarkKind: String, CaseIterable, Codable, Identifiable {
    case off, text, logo, textAndLogo

    var id: String { rawValue }

    static func sanitized(_ value: String) -> MediaImageWatermarkKind {
        MediaImageWatermarkKind(rawValue: value) ?? .off
    }

    func withoutLogo(text: String) -> Self {
        switch self {
        case .logo: return .off
        case .textAndLogo: return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .off : .text
        case .off, .text: return self
        }
    }
}

enum MediaImageWatermarkPosition: String, CaseIterable, Codable, Identifiable {
    case topLeft, topRight, center, bottomLeft, bottomRight

    var id: String { rawValue }

    static func sanitized(_ value: String) -> MediaImageWatermarkPosition {
        MediaImageWatermarkPosition(rawValue: value) ?? .bottomRight
    }
}

enum MediaImageBackground: String, CaseIterable, Codable, Identifiable {
    case transparent, white, black

    var id: String { rawValue }

    static func sanitized(_ value: String) -> MediaImageBackground {
        MediaImageBackground(rawValue: value) ?? .transparent
    }
}

struct MediaImageWatermark: Codable, Equatable {
    var kind: MediaImageWatermarkKind
    var text: String
    var logoPath: String
    var position: MediaImageWatermarkPosition
    var opacity: Double
    var margin: Int
    var scale: Double

    init(kind: MediaImageWatermarkKind = .off,
         text: String = "",
         logoPath: String = "",
         position: MediaImageWatermarkPosition = .bottomRight,
         opacity: Double = 0.45,
         margin: Int = 32,
         scale: Double = 0.18) {
        self.kind = kind
        self.text = text
        self.logoPath = logoPath
        self.position = position
        self.opacity = MediaSupport.sanitizedOpacity(opacity)
        self.margin = min(2000, max(0, margin))
        self.scale = MediaSupport.sanitizedWatermarkScale(scale)
    }

    static let off = MediaImageWatermark()

    var usesText: Bool {
        (kind == .text || kind == .textAndLogo) && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var usesLogo: Bool {
        (kind == .logo || kind == .textAndLogo) && !logoPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isEnabled: Bool { usesText || usesLogo }
}

struct MediaImageRenamePattern: Codable, Equatable {
    var rawValue: String

    init(_ rawValue: String = "") {
        self.rawValue = rawValue
    }

    static let automatic = MediaImageRenamePattern()

    func outputBaseName(for inputURL: URL,
                        index: Int,
                        date: Date = Date(),
                        size: CGSize,
                        format: MediaImageFormat) -> String {
        let number = max(1, index)
        let stamp = Self.timestamp.string(from: date)
        let fields: [(String, String)] = [
            ("name", MediaSupport.visibleOutputBaseName(for: inputURL)),
            ("date", String(stamp.dropLast(7))),
            ("time", String(stamp.suffix(6))),
            ("datetime", stamp),
            ("width", String(max(1, Int(size.width.rounded())))),
            ("height", String(max(1, Int(size.height.rounded())))),
            ("format", format.fileExtension), ("ext", format.fileExtension)
        ]
        // Expand the name first since a source filename may itself contain tokens.
        var result = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{name}" : rawValue
        for (key, value) in fields {
            result = result.replacingOccurrences(of: "{\(key)}", with: value)
        }
        for digits in 1...6 {
            let specifier = digits == 1 ? "" : ":0\(digits)"
            let value = digits == 1 ? String(number) : String(format: "%0\(digits)d", number)
            for key in ["index", "counter"] {
                result = result.replacingOccurrences(of: "{\(key)\(specifier)}", with: value)
            }
        }
        return MediaSupport.sanitizedFileBaseName(result)
    }

    private static let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()
}

struct MediaImageOptions: Codable, Equatable {
    var quality: Double
    var maxDimension: Int
    var format: MediaImageFormat
    var stripMetadata: Bool
    var resizeMode: MediaImageResizeMode
    var watermark: MediaImageWatermark
    var renamePattern: MediaImageRenamePattern
    var background: MediaImageBackground
    var preserveModificationDate: Bool

    init(quality: Double,
         maxDimension: Int,
         format: MediaImageFormat,
         stripMetadata: Bool,
         resizeMode: MediaImageResizeMode? = nil,
         watermark: MediaImageWatermark = .off,
         renamePattern: MediaImageRenamePattern = .automatic,
         background: MediaImageBackground = .transparent,
         preserveModificationDate: Bool = false) {
        self.quality = MediaSupport.sanitizedQuality(quality)
        // Image profiles and their resize mode share one range. Keeping this
        // legacy field on the video-oriented even/7680 sanitizer let the two
        // persisted values silently disagree for large image exports.
        self.maxDimension = MediaSupport.sanitizedImageDimension(maxDimension, fallback: 1600)
        self.format = format
        self.stripMetadata = stripMetadata
        self.resizeMode = resizeMode ?? .maxDimension(self.maxDimension)
        self.watermark = watermark
        self.renamePattern = renamePattern
        self.background = background
        self.preserveModificationDate = preserveModificationDate
    }
}

struct MediaImageProfile: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var options: MediaImageOptions

    init(id: String = UUID().uuidString, name: String, options: MediaImageOptions) {
        self.id = id
        self.name = name
        self.options = options
    }
}

enum MediaVideoCodec: String, CaseIterable, Identifiable {
    case h264, hevc

    var id: String { rawValue }

    static func sanitized(_ value: String) -> MediaVideoCodec {
        MediaVideoCodec(rawValue: value) ?? .h264
    }
}

struct MediaTrimRange: Equatable {
    let start: Double
    let end: Double

    var duration: Double { max(0, end - start) }
}

/// How the video and GIF tools decide what to shrink.
///
/// `resolution` is the historical behavior: the output dimension is chosen and
/// the file weighs whatever it weighs. `targetSize` inverts it, the weight is
/// chosen and everything else is derived from it.
enum MediaSizingMode: String, CaseIterable, Identifiable {
    case resolution, targetSize

    var id: String { rawValue }

    static func sanitized(_ value: String) -> MediaSizingMode {
        MediaSizingMode(rawValue: value) ?? .resolution
    }
}

struct MediaVideoSizePlan: Equatable {
    let size: CGSize
    let videoBitRate: Int
    let audioBitRate: Int
}

struct MediaGIFSizePlan: Equatable {
    let width: Int
    let fps: Double
}

enum MediaSupport {
    static let maxImageRenderDimension = 20_000
    static let maxImageRenderPixels = 8_192 * 8_192
    static let maximumGIFFrames = 300
    static let minimumTargetMegabytes = 1
    static let maximumTargetMegabytes = 512
    static let minimumTargetVideoBitRate = 240_000
    static let minimumTargetGIFWidth = 160
    static let maximumTargetGIFWidth = 1600
    static let minimumTargetGIFFPS: Double = 6
    static let maximumTargetGIFPasses = 4
    /// Muxer overhead plus what rate control overshoots by. Asking the encoder
    /// for slightly less than the ceiling is what makes the first pass land
    /// under it instead of just above.
    static let targetSizeHeadroom = 0.94
    /// Bits a pixel needs before H.264 starts smearing detail. A budget that
    /// cannot pay this for every source pixel buys fewer pixels rather than
    /// starving the ones it keeps.
    private static let targetBitsPerPixel = 0.07
    private static let maxFilenameBytes = 255

    static func sanitizedTool(_ value: String) -> MediaTool {
        MediaTool(rawValue: value) ?? .videoCompressor
    }

    static func sanitizedQuality(_ value: Double) -> Double {
        guard value.isFinite else { return 0.7 }
        return min(1, max(0.1, value))
    }

    static func sanitizedFPS(_ value: Double, fallback: Double = 12, maxFPS: Double = 60) -> Double {
        guard value.isFinite, value > 0 else { return fallback }
        return min(maxFPS, max(1, value.rounded()))
    }

    static func sanitizedPixelDimension(_ value: Double, fallback: Int, min: Int = 64, max: Int = 7680) -> Int {
        guard value.isFinite, value > 0 else { return even(fallback) }
        return even(Swift.min(max, Swift.max(min, Int(value.rounded()))))
    }

    static func sanitizedImageDimension(_ value: Int, fallback: Int, min: Int = 1, max: Int = 20_000) -> Int {
        let clean = value > 0 ? value : fallback
        return Swift.min(max, Swift.max(min, clean))
    }

    static func sanitizedOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return 0.45 }
        return min(1, max(0.1, value))
    }

    static func sanitizedWatermarkScale(_ value: Double) -> Double {
        guard value.isFinite else { return 0.18 }
        return min(0.8, max(0.05, value))
    }

    static func sanitizedTrim(start: Double, end: Double, assetDuration: Double) -> MediaTrimRange {
        guard assetDuration.isFinite, assetDuration > 0 else {
            return MediaTrimRange(start: 0, end: 0)
        }
        let cleanStart = start.isFinite ? max(0, min(start, assetDuration)) : 0
        let proposedEnd = end.isFinite && end > 0 ? end : assetDuration
        let cleanEnd = max(cleanStart, min(proposedEnd, assetDuration))
        return MediaTrimRange(start: cleanStart, end: cleanEnd)
    }

    static func safeGIFFrameCount(duration: Double, fps: Double) -> Int? {
        guard duration.isFinite, duration > 0, fps.isFinite, fps > 0 else { return nil }
        let count = (duration * fps).rounded(.up)
        guard count.isFinite, count >= 1, count <= Double(maximumGIFFrames) else { return nil }
        return Int(count)
    }

    static func maximumGIFDuration(fps: Double) -> Int {
        guard fps.isFinite, fps > 0 else { return 1 }
        return max(1, Int(floor(Double(maximumGIFFrames) / fps)))
    }

    static func gifLoopCount(loops: Bool) -> Int? {
        loops ? 0 : nil
    }

    static func sanitizedTargetMegabytes(_ value: Int) -> Int {
        Swift.min(maximumTargetMegabytes, Swift.max(minimumTargetMegabytes, value))
    }

    /// Megabytes here are 1000 based, the way a sharing limit is written and
    /// the way Finder reports a file, so a file that fits a "20 MB" ceiling
    /// also fits a 20 MiB one and never the other way around.
    static func targetBytes(megabytes: Int) -> Int64 {
        Int64(sanitizedTargetMegabytes(megabytes)) * 1_000_000
    }

    /// A file size is a bitrate multiplied by a duration, so a target size is
    /// a bitrate budget. The budget then decides how many pixels are worth
    /// keeping, which is why this returns a size the caller did not pick.
    static func videoSizePlan(targetBytes: Int64,
                              duration: Double,
                              sourceSize: CGSize,
                              frameRate: Double,
                              hasAudio: Bool,
                              scale: Double = 1) -> MediaVideoSizePlan? {
        guard duration > 0, duration.isFinite, targetBytes > 0,
              scale > 0, scale.isFinite, sourceSize.width > 0, sourceSize.width.isFinite,
              sourceSize.height > 0, sourceSize.height.isFinite else { return nil }

        // Allocate audio once. Only the remaining video budget changes on retry.
        let total = (Double(targetBytes) * 8 * targetSizeHeadroom / duration).rounded(.down)
        let audio = hasAudio ? targetAudioBitRate(targetBytes: targetBytes, duration: duration) : 0
        guard let available = Int(exactly: total),
              let rate = Int(exactly: (Double(available - audio) * min(scale, 1)).rounded(.towardZero)),
              rate >= minimumTargetVideoBitRate else { return nil }

        let fps = sanitizedFPS(frameRate, fallback: 30, maxFPS: 60)
        let area = Double(rate) / (fps * targetBitsPerPixel)
        guard let size = videoFrame(source: sourceSize, pixelBudget: area) else { return nil }
        return MediaVideoSizePlan(size: size, videoBitRate: rate, audioBitRate: audio)
    }

    private static func videoFrame(source: CGSize, pixelBudget: Double) -> CGSize? {
        let edge = max(source.width, source.height)
        let area = source.width * source.height
        let reduction = (pixelBudget / area).squareRoot()
        // Never enlarge the source or ask for less than 480 on its long side.
        let ratio = min(1, max(480 / edge, reduction))
        guard let limit = Int(exactly: (edge * ratio).rounded()) else { return nil }
        return scaledEvenSize(source: source, maxDimension: limit)
    }

    static func targetAudioBitRate(targetBytes: Int64, duration: Double) -> Int {
        guard duration.isFinite, duration > 0, targetBytes > 0 else { return 128_000 }
        return Double(targetBytes) * 8 / duration < 1_200_000 ? 64_000 : 128_000
    }

    /// One pass of rate control lands near the budget, not on it. A pass that
    /// overshoots derives the next scale from what it actually produced, and
    /// gives up at least a tenth so the sequence always converges.
    static func targetRetryScale(current: Double, actualBytes: Int64, targetBytes: Int64) -> Double? {
        guard current.isFinite, current > 0,
              actualBytes > 0, targetBytes > 0, actualBytes > targetBytes
        else { return nil }
        let next = current * Double(targetBytes) / Double(actualBytes) * targetSizeHeadroom
        guard next.isFinite, next > 0 else { return nil }
        return Swift.min(current * 0.9, next)
    }

    /// Aiming at a size means no frame rate was picked, so the first pass takes
    /// the highest one the frame ceiling allows and the measured passes take it
    /// down from there.
    static func targetGIFStartFPS(duration: Double, preferred: Double = 15) -> Double {
        guard duration.isFinite, duration > 0 else { return preferred }
        let fitting = (Double(maximumGIFFrames) / duration).rounded(.down)
        return Swift.max(minimumTargetGIFFPS, Swift.min(preferred, fitting))
    }

    static func targetGIFStartWidth(sourceWidth: CGFloat) -> Int {
        guard sourceWidth.isFinite, sourceWidth > 0 else { return maximumTargetGIFWidth }
        return Swift.max(minimumTargetGIFWidth,
                         Swift.min(maximumTargetGIFWidth, Int(sourceWidth.rounded())))
    }

    /// A GIF has no bitrate to aim at: its weight is frames times pixels, so
    /// overshooting is corrected by dropping frames first, since motion
    /// survives a lower rate better than detail survives a smaller frame.
    static func gifSizePlan(width: Int, fps: Double,
                            actualBytes: Int64, targetBytes: Int64) -> MediaGIFSizePlan? {
        guard targetBytes > 0, actualBytes > targetBytes else { return nil }
        let start = MediaGIFSizePlan(width: max(1, width), fps: sanitizedFPS(fps, fallback: 12, maxFPS: 30))
        let keep = min(0.9, Double(targetBytes) * targetSizeHeadroom / Double(actualBytes))
        let rate = max(minimumTargetGIFFPS, (start.fps * keep).rounded())
        // Spend the reduction on frame count first. Each linear dimension
        // then absorbs the square root of the remaining area reduction.
        let retainedFrames = rate / start.fps
        let factor = min(1, keep / retainedFrames).squareRoot()
        guard let adjusted = Int(exactly: (Double(start.width) * factor).rounded()) else { return nil }
        let result = MediaGIFSizePlan(width: max(minimumTargetGIFWidth, adjusted), fps: rate)
        return result.width < start.width || result.fps < start.fps ? result : nil
    }

    static func imageDecodeMaxPixel(sourceSize: CGSize,
                                    targetSize: CGSize,
                                    resizeMode: MediaImageResizeMode) -> Int? {
        let decoded: CGSize
        if resizeMode.kind == .exact {
            decoded = MediaDimensions(sourceSize).decoded(for: MediaDimensions(targetSize), mode: resizeMode.exactMode)
        } else {
            decoded = targetSize
        }
        guard imageRenderSizeIsSafe(decoded) else { return nil }
        return Int(max(abs(decoded.width), abs(decoded.height)).rounded(.up))
    }

    static func scaledEvenSize(source: CGSize, maxDimension: Int) -> CGSize {
        let size = MediaDimensions(source).fitting(limit: max(2, maxDimension))
        return CGSize(width: even(Int(size.width.rounded())), height: even(Int(size.height.rounded())))
    }

    static func scaledVideoSize(source: CGSize, maxDimension: Int) -> CGSize {
        let size = scaledEvenSize(source: source, maxDimension: maxDimension)
        return CGSize(width: CGFloat(multipleOf16(Int(size.width))),
                      height: CGFloat(multipleOf16(Int(size.height))))
    }

    static func outputURL(for inputURL: URL, suffix: String, fileExtension: String) -> URL {
        let directory = inputURL.deletingLastPathComponent()
        let base = visibleOutputBaseName(for: inputURL)
        return outputURL(in: directory, baseName: "\(base)\(suffix)", fileExtension: fileExtension)
    }

    static func outputURL(in directory: URL, baseName: String, fileExtension: String) -> URL {
        directory
            .appendingPathComponent(sanitizedFileBaseName(baseName,
                                                          fileExtension: fileExtension,
                                                          uniquenessSuffixByteReservation: 4))
            .appendingPathExtension(fileExtension)
    }

    static func visibleOutputBaseName(for inputURL: URL) -> String {
        let raw = inputURL.deletingPathExtension().lastPathComponent
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = trimmed.drop { $0 == "." }
        return visible.isEmpty ? "Output" : String(visible)
    }

    static func uniqueOutputURL(for inputURL: URL, suffix: String, fileExtension: String,
                                fileManager: FileManager = .default) -> URL {
        let candidate = outputURL(for: inputURL, suffix: suffix, fileExtension: fileExtension)
        return uniqueOutputURL(candidate: candidate, fileManager: fileManager)
    }

    static func uniqueOutputURL(in directory: URL, baseName: String, fileExtension: String,
                                reservedPaths: Set<String> = [],
                                fileManager: FileManager = .default) -> URL {
        uniqueOutputURL(candidate: outputURL(in: directory, baseName: baseName, fileExtension: fileExtension),
                        reservedPaths: reservedPaths,
                        fileManager: fileManager)
    }

    static func imageOutputURL(for inputURL: URL,
                               outputDirectory: URL,
                               options: MediaImageOptions,
                               index: Int,
                               outputSize: CGSize,
                               reservedPaths: Set<String> = [],
                               fileManager: FileManager = .default) -> URL {
        let baseName = options.renamePattern.outputBaseName(for: inputURL,
                                                            index: index,
                                                            size: outputSize,
                                                            format: options.format)
        return uniqueOutputURL(in: outputDirectory,
                               baseName: baseName,
                               fileExtension: options.format.fileExtension,
                               reservedPaths: reservedPaths,
                               fileManager: fileManager)
    }

    static func outputURLByReplacingExtension(_ outputURL: URL,
                                              fileExtension: String,
                                              fileManager: FileManager = .default) -> URL {
        guard outputURL.pathExtension.caseInsensitiveCompare(fileExtension) != .orderedSame else {
            return outputURL
        }
        let candidate = outputURL.deletingPathExtension().appendingPathExtension(fileExtension)
        return uniqueOutputURL(candidate: candidate, fileManager: fileManager)
    }

    static func urlsInProviderOrder(_ indexedURLs: [(offset: Int, url: URL)]) -> [URL] {
        indexedURLs.sorted { $0.offset < $1.offset }.map(\.url)
    }

    static func sanitizedFileBaseName(_ value: String,
                                      fileExtension: String = "",
                                      uniquenessSuffixByteReservation: Int = 0) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\\0")
            .union(.newlines)
            .union(.controlCharacters)
        let parts = value.components(separatedBy: invalid)
        let clean = parts.joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".- "))
        let visible = clean.isEmpty ? "Output" : clean
        let extensionBytes = fileExtension.isEmpty ? 0 : fileExtension.utf8.count + 1
        let byteLimit = max(1, maxFilenameBytes - extensionBytes - max(0, uniquenessSuffixByteReservation))
        guard visible.utf8.count > byteLimit else { return visible }
        let shortened = prefix(visible, maxUTF8Bytes: byteLimit)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".- "))
        return shortened.isEmpty ? "Output" : shortened
    }

    static func imageDisplaySize(at url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any] else { return nil }
        return imageDisplaySize(properties: properties)
    }

    static func watermarkLogo(atPath path: String, maxPixel: Int = 2_048) -> CGImage? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return imageThumbnail(at: URL(fileURLWithPath: trimmed), maxPixel: maxPixel)
    }

    static func imageThumbnail(at url: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel),
        ] as CFDictionary)
    }

    static func imageDisplaySize(properties: [CFString: Any]) -> CGSize? {
        func dimension(_ key: CFString) -> CGFloat? {
            guard let number = properties[key] as? NSNumber else { return nil }
            let value = number.doubleValue
            guard value > 0, value < Double(Int.max) else { return nil }
            return CGFloat(value)
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let swapAxes = (5...8).contains(orientation)
        guard let x = dimension(swapAxes ? kCGImagePropertyPixelHeight : kCGImagePropertyPixelWidth),
              let y = dimension(swapAxes ? kCGImagePropertyPixelWidth : kCGImagePropertyPixelHeight)
        else { return nil }
        return integralImageSize(width: x, height: y)
    }

    static func imageRenderSizeIsSafe(_ size: CGSize,
                                      maxDimension: Int = maxImageRenderDimension,
                                      maxPixels: Int = maxImageRenderPixels) -> Bool {
        let width = abs(size.width)
        let height = abs(size.height)
        guard width.isFinite, height.isFinite, width >= 1, height >= 1,
              width <= CGFloat(maxDimension), height <= CGFloat(maxDimension) else { return false }
        return width * height <= CGFloat(maxPixels)
    }

    static func sanitizedImageProfiles(_ profiles: [MediaImageProfile]) -> [MediaImageProfile] {
        var seenIDs = Set<String>()
        return profiles.enumerated().map { offset, profile in
            let trimmedID = profile.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = trimmedID.isEmpty || seenIDs.contains(trimmedID) ? UUID().uuidString : trimmedID
            seenIDs.insert(id)
            let trimmedName = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmedName.isEmpty ? "Profile \(offset + 1)" : trimmedName
            return MediaImageProfile(id: id, name: name, options: profile.options)
        }
    }

    static func portableImageProfiles(_ rawValue: String) -> String? {
        guard let profiles = try? JSONDecoder().decode([MediaImageProfile].self, from: Data(rawValue.utf8)) else {
            return nil
        }
        let portable = profiles.map { profile in
            var copy = profile
            let mark = profile.options.watermark
            copy.options.watermark.kind = mark.kind.withoutLogo(text: mark.text)
            copy.options.watermark.logoPath = ""
            return copy
        }
        return encodeProfiles(portable)
    }

    private static func encodeProfiles(_ profiles: [MediaImageProfile]) -> String? {
        guard let bytes = try? JSONEncoder().encode(profiles) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    // Once an ID occurs twice it stays disqualified, even on a third occurrence.
    private static func uniqueProfileIndices(_ profiles: [MediaImageProfile]) -> [String: Int] {
        var seen = Set<String>()
        var indices = [String: Int]()
        for (offset, profile) in profiles.enumerated() where !profile.id.isEmpty {
            indices[profile.id] = seen.insert(profile.id).inserted ? offset : nil
        }
        return indices
    }

    /// Local logos can only follow a unique identity on both sides of the transfer.
    static func restoringProfileLogos(_ portable: String, local: String) -> String {
        let decoder = JSONDecoder()
        guard var incoming = try? decoder.decode([MediaImageProfile].self, from: Data(portable.utf8)),
              let saved = try? decoder.decode([MediaImageProfile].self, from: Data(local.utf8)) else { return portable }
        let localIndex = uniqueProfileIndices(saved)
        var changed = false
        for (id, position) in uniqueProfileIndices(incoming) {
            guard let source = localIndex[id] else { continue }
            let mark = saved[source].options.watermark
            var replacement = incoming[position].options.watermark
            guard mark.usesLogo, replacement.kind == mark.kind.withoutLogo(text: mark.text) else { continue }
            replacement.kind = mark.kind
            replacement.logoPath = mark.logoPath
            incoming[position].options.watermark = replacement
            changed = true
        }
        return changed ? (encodeProfiles(incoming) ?? portable) : portable
    }

    static func integralImageSize(width: CGFloat, height: CGFloat) -> CGSize {
        CGSize(width: max(1, width.rounded()),
               height: max(1, height.rounded()))
    }

    private static func uniqueOutputURL(candidate: URL,
                                        reservedPaths: Set<String> = [],
                                        fileManager: FileManager = .default) -> URL {
        func occupied(_ url: URL) -> Bool {
            reservedPaths.contains(url.standardizedFileURL.path) || fileManager.fileExists(atPath: url.path)
        }
        guard occupied(candidate) else { return candidate }
        let parent = candidate.deletingLastPathComponent()
        let original = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var counter = 1
        var next: URL
        repeat {
            counter += 1
            let suffix = " \(counter)"
            let stem = sanitizedFileBaseName(original, fileExtension: ext,
                                             uniquenessSuffixByteReservation: suffix.utf8.count)
            next = parent.appendingPathComponent(stem + suffix).appendingPathExtension(ext)
        } while occupied(next)
        return next
    }

    static func fileURLsReferToSameItem(_ lhs: URL, _ rhs: URL) -> Bool {
        func identity(_ url: URL) -> (dev_t, ino_t)? {
            url.withUnsafeFileSystemRepresentation { path in
                var info = stat()
                guard let path, stat(path, &info) == 0 else { return nil }
                return (info.st_dev, info.st_ino)
            }
        }
        if let a = identity(lhs), let b = identity(rhs) { return a == b }
        return lhs.resolvingSymlinksInPath().standardizedFileURL.path ==
            rhs.resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func temporaryOutputURL(for outputURL: URL,
                                   fileManager: FileManager = .default) throws -> URL {
        let directory = try fileManager.url(for: .itemReplacementDirectory,
                                            in: .userDomainMask,
                                            appropriateFor: outputURL,
                                            create: true)
        let ext = outputURL.pathExtension
        var temporary = directory.appendingPathComponent("Output")
        if !ext.isEmpty { temporary.appendPathExtension(ext) }
        return temporary
    }

    static func discardStagedOutput(_ stagedURL: URL,
                                    fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: stagedURL.deletingLastPathComponent())
    }

    static func installStagedOutput(_ stagedURL: URL, at outputURL: URL,
                                    replacingExisting: Bool = true) throws {
        let result: Int32 = stagedURL.withUnsafeFileSystemRepresentation { stagedPath in
            outputURL.withUnsafeFileSystemRepresentation { outputPath in
                guard let stagedPath, let outputPath else { return Int32(-1) }
                return replacingExisting ? rename(stagedPath, outputPath)
                    : renamex_np(stagedPath, outputPath, UInt32(RENAME_EXCL))
            }
        }
        guard result == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    static func makeVisibleIfNeeded(_ outputURL: URL, fileManager: FileManager = .default) {
        guard shouldForceVisibleOutput(outputURL),
              fileManager.fileExists(atPath: outputURL.path) else { return }
        try? (outputURL as NSURL).setResourceValue(false, forKey: .isHiddenKey)
        outputURL.withUnsafeFileSystemRepresentation { path in
            var info = stat()
            guard let path, lstat(path, &info) == 0 else { return }
            let hidden = UInt32(UF_HIDDEN)
            guard info.st_flags & hidden != 0 else { return }
            _ = chflags(path, info.st_flags & ~hidden)
        }
    }

    /// Whether a dropped file fits the selected tool, mirroring the open
    /// panel's filter. Without this, dropping a PDF on the image tool would
    /// "succeed" by silently rasterizing page one (ImageIO opens PDFs).
    static func inputMatchesTool(contentType: UTType?, inputTypes: [UTType]) -> Bool {
        guard let contentType else { return false }
        return inputTypes.contains { contentType.conforms(to: $0) }
    }

    /// Whether the result deserves the "came out larger" caption: growth is
    /// normal (PDF wraps the image, high quality can beat the source) but a
    /// "compressor" should say so instead of looking broken. Unknown sizes
    /// (zero) never trigger it.
    static func outputGrew(originalBytes: Int64, outputBytes: Int64) -> Bool {
        originalBytes > 0 && outputBytes > originalBytes
    }

    static func recognitionLanguages(for languageRawValue: String) -> [String] {
        switch languageRawValue {
        case "pt-BR": return ["pt-BR", "en-US"]
        case "tr": return ["tr-TR", "en-US"]
        case "ru": return ["ru-RU", "en-US"]
        case "es": return ["es-ES", "en-US"]
        case "nl": return ["nl-NL", "en-US"]
        case "de": return ["de-DE", "en-US"]
        case "fr": return ["fr-FR", "en-US"]
        case "it": return ["it-IT", "en-US"]
        case "ja": return ["ja-JP", "en-US"]
        case "ko": return ["ko-KR", "en-US"]
        case "uk": return ["uk-UA", "en-US"]
        case "zh-Hans": return ["zh-Hans", "en-US"]
        case "zh-TW", "zh-HK": return ["zh-Hant", "en-US"]
        default: return ["en-US"]
        }
    }

    private static func shouldForceVisibleOutput(_ outputURL: URL) -> Bool {
        let name = outputURL.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && !name.hasPrefix(".")
    }

    private static func even(_ value: Int) -> Int {
        let positive = max(2, value)
        return positive.isMultiple(of: 2) ? positive : positive - 1
    }

    private static func multipleOf16(_ value: Int) -> Int {
        max(16, (max(16, value) / 16) * 16)
    }

    private static func prefix(_ value: String, maxUTF8Bytes: Int) -> String {
        var end = value.startIndex
        let bytes = value.utf8
        while end < value.endIndex {
            let next = value.index(after: end)
            if bytes.distance(from: value.startIndex, to: next) > maxUTF8Bytes { break }
            end = next
        }
        return String(value[..<end])
    }
}
