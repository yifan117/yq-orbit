// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Share staged movie processing, batch accounting and cancellation waits.

import AppKit
import AVFoundation
import Darwin
import ImageIO
import UniformTypeIdentifiers
import Vision

struct MediaVideoOptions: Equatable {
    var start: Double
    var end: Double
    var quality: Double
    var maxDimension: Int
    var fps: Double
    var keepAudio: Bool
    var codec: MediaVideoCodec
    var sizing: MediaSizingMode = .resolution
    var targetBytes: Int64 = 0
}

struct MediaGIFOptions: Equatable {
    var start: Double
    var end: Double
    var quality: Double
    var width: Int
    var fps: Double
    var loops: Bool
    var sizing: MediaSizingMode = .resolution
    var targetBytes: Int64 = 0
}

struct MediaTextOptions: Equatable {
    var accurate: Bool
    var languageCorrection: Bool
    var recognitionLanguages: [String]
}

struct MediaImageBatchItemResult: Identifiable, Equatable {
    let id = UUID()
    let inputURL: URL
    let outputURL: URL?
    let originalBytes: Int64
    let outputBytes: Int64
    let failure: MediaFailure?
}

struct MediaResult: Identifiable, Equatable {
    let id = UUID()
    let tool: MediaTool
    let inputURL: URL
    let outputURL: URL?
    let outputURLs: [URL]
    let originalBytes: Int64
    let outputBytes: Int64
    let elapsed: TimeInterval
    let text: String?
    let imageBatchItems: [MediaImageBatchItemResult]

    init(tool: MediaTool,
         inputURL: URL,
         outputURL: URL?,
         outputURLs: [URL]? = nil,
         originalBytes: Int64,
         outputBytes: Int64,
         elapsed: TimeInterval,
         text: String?,
         imageBatchItems: [MediaImageBatchItemResult] = []) {
        self.tool = tool
        self.inputURL = inputURL
        self.outputURL = outputURL
        self.outputURLs = outputURLs ?? outputURL.map { [$0] } ?? []
        self.originalBytes = originalBytes
        self.outputBytes = outputBytes
        self.elapsed = elapsed
        self.text = text
        self.imageBatchItems = imageBatchItems
    }

    var processedCount: Int {
        imageBatchItems.isEmpty ? (outputURL == nil && text == nil ? 0 : 1) : imageBatchItems.filter { $0.outputURL != nil }.count
    }

    var failedCount: Int {
        imageBatchItems.filter { $0.failure != nil }.count
    }
}

enum MediaFailure: Equatable {
    case noInput
    case noVideoTrack
    case sameOutput
    case unsupported
    case imageTooLarge
    case gifTooLong(maxSeconds: Int)
    case targetTooSmall
    case watermarkUnavailable
    case cancelled
    case failed(String)
}

enum MediaServiceState: Equatable {
    case idle
    case ready
    case running(progress: Double, message: String)
    case completed(MediaResult)
    case failed(MediaFailure)
    case cancelled
}

private final class MediaCancellationToken {
    private let lock = NSLock()
    private var _isCancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isCancelled
    }

    func cancel() {
        lock.lock()
        _isCancelled = true
        lock.unlock()
    }
}

private final class AsyncResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?

    func set(_ result: Result<T, Error>) {
        lock.lock()
        self.result = result
        lock.unlock()
    }

    func get() -> Result<T, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}

/// The containing window keeps its own export accessible when the user
/// leaves the media page and opens it again.
final class MediaWorkspaceHost {
    var lastExport: MediaWorkspaceSelection?

    func resumeExport() -> MediaWorkspaceSelection? {
        switch lastExport?.state {
        case .running, .completed: return lastExport
        default:
            lastExport = nil
            return nil
        }
    }
}

/// A workspace can outlive its visible panel while its requested export runs.
final class MediaWorkspaceSelection: ObservableObject {
    @Published var inputURLs: [URL] = []
    @Published var inputImageSize: CGSize?
    @Published var outputURL: URL?
    @Published var outputWasChosenManually = false
    @Published var tool: MediaTool?
    @Published var trimStart = 0.0
    @Published var trimEnd = 0.0
    @Published fileprivate(set) var state: MediaServiceState = .idle
    var pendingDrop: UUID?
    var loadedInitialInputs = false
    var durationLoading = MediaDurationLoading()

    func matches(_ result: MediaResult) -> Bool {
        let inputs = result.imageBatchItems.isEmpty ? [result.inputURL] : result.imageBatchItems.map(\.inputURL)
        return tool == result.tool && inputURLs == inputs
    }

    func rejectUnsupportedInput() {
        state = .failed(.unsupported)
    }
}

final class MediaService: ObservableObject {
    static let shared = MediaService()

    @Published private(set) var state: MediaServiceState = .idle

    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.media", qos: .userInitiated)
    private let lock = NSLock()
    private var operationID: UUID?
    private var workspace: MediaWorkspaceSelection?
    private var token: MediaCancellationToken?
    private var activeProcess: Process?
    private var activeVisionRequest: VNRequest?

    private let replacesExistingOutputs: Bool

    init(replacesExistingOutputs: Bool = true) {
        self.replacesExistingOutputs = replacesExistingOutputs
    }

    func reset(for workspace: MediaWorkspaceSelection? = nil) {
        stop(with: .idle, for: workspace, immediately: false)
    }

    func cancel(immediately: Bool = false, for workspace: MediaWorkspaceSelection? = nil) {
        stop(with: .cancelled, for: workspace, immediately: immediately)
    }

    private func stop(with state: MediaServiceState, for requester: MediaWorkspaceSelection?, immediately: Bool) {
        lock.lock()
        if let requester, requester !== workspace {
            lock.unlock()
            if state == .idle { requester.state = .idle }
            return
        }
        token?.cancel()
        if let activeProcess, activeProcess.isRunning {
            if immediately { kill(activeProcess.processIdentifier, SIGKILL) }
            else { activeProcess.terminate() }
        }
        activeVisionRequest?.cancel()
        // A queued progress update or stop must never replace a newer job.
        let id = UUID()
        operationID = id
        token = nil
        activeProcess = nil
        activeVisionRequest = nil
        lock.unlock()
        publish(state, operationID: id)
    }

    func compressVideo(inputURL: URL, outputURL: URL, options: MediaVideoOptions,
                       workspace: MediaWorkspaceSelection? = nil) {
        run(.videoCompressor, workspace: workspace) { [weak self] id, token in
            try self?.compressVideoWork(inputURL: inputURL, outputURL: outputURL, options: options,
                                        operationID: id, token: token)
        }
    }

    func makeGIF(inputURL: URL, outputURL: URL, options: MediaGIFOptions,
                 workspace: MediaWorkspaceSelection? = nil) {
        run(.gifMaker, workspace: workspace) { [weak self] id, token in
            try self?.makeGIFWork(inputURL: inputURL, outputURL: outputURL, options: options,
                                  operationID: id, token: token)
        }
    }

    func compressImage(inputURL: URL, outputURL: URL, options: MediaImageOptions,
                       workspace: MediaWorkspaceSelection? = nil) {
        run(.imageCompressor, workspace: workspace) { [weak self] id, token in
            try self?.processImagesWork(inputURLs: [inputURL],
                                        outputDirectory: outputURL.deletingLastPathComponent(),
                                        explicitOutputURL: outputURL,
                                        options: options,
                                        operationID: id,
                                        token: token)
        }
    }

    func processImages(inputURLs: [URL], outputDirectory: URL, options: MediaImageOptions,
                       workspace: MediaWorkspaceSelection? = nil) {
        run(.imageCompressor, workspace: workspace) { [weak self] id, token in
            try self?.processImagesWork(inputURLs: inputURLs,
                                        outputDirectory: outputDirectory,
                                        explicitOutputURL: nil,
                                        options: options,
                                        operationID: id,
                                        token: token)
        }
    }

    func extractText(inputURL: URL, outputURL: URL?, options: MediaTextOptions,
                     workspace: MediaWorkspaceSelection? = nil) {
        run(.textExtractor, workspace: workspace) { [weak self] id, token in
            try self?.extractTextWork(inputURL: inputURL, outputURL: outputURL, options: options,
                                      operationID: id, token: token)
        }
    }

    private func run(_ tool: MediaTool, workspace: MediaWorkspaceSelection?,
                     _ work: @escaping (UUID, MediaCancellationToken) throws -> Void) {
        let id = UUID()
        let token = MediaCancellationToken()
        lock.lock()
        // The UI can deliver two actions before SwiftUI redraws its disabled buttons.
        guard operationID == nil else {
            lock.unlock()
            return
        }
        self.workspace = workspace
        self.operationID = id
        self.token = token
        lock.unlock()
        publish(.running(progress: 0, message: tool.rawValue), operationID: id)

        queue.async { [weak self] in
            do {
                try work(id, token)
            } catch let failure as MediaFailureBox {
                self?.publish(.failed(failure.failure), operationID: id)
            } catch {
                if token.isCancelled {
                    self?.publish(.cancelled, operationID: id)
                } else {
                    self?.publish(.failed(.failed(error.localizedDescription)), operationID: id)
                }
            }
        }
    }

    private func compressVideoWork(inputURL: URL, outputURL: URL, options: MediaVideoOptions,
                                   operationID: UUID, token: MediaCancellationToken) throws {
        try renderMovie(.videoCompressor, input: inputURL, output: outputURL,
                        range: (options.start, options.end), geometry: true,
                        id: operationID, token: token) { asset, metadata, trim, file, start in
            switch options.sizing {
            case .resolution:
                try convertVideo(inputURL: inputURL, stagedOutputURL: file, trim: trim,
                                 options: options, displaySize: metadata.displaySize, started: start,
                                 operationID: operationID, token: token)
            case .targetSize:
                try encodeVideoToTargetSize(asset: asset, geometry: metadata.geometry,
                                            stagedOutputURL: file, trim: trim, targetBytes: options.targetBytes,
                                            operationID: operationID, token: token)
            }
        }
    }

    private func renderMovie(_ tool: MediaTool, input: URL, output: URL,
                             range: (start: Double, end: Double), geometry: Bool,
                             id: UUID, token: MediaCancellationToken,
                             render: (AVURLAsset, VideoMetadata, MediaTrimRange, URL, Date) throws -> Void) throws {
        let began = Date()
        let file = try stagedOutput(inputURL: input, outputURL: output)
        defer { MediaSupport.discardStagedOutput(file) }
        let asset = AVURLAsset(url: input)
        let info = try loadVideoMetadata(from: asset, includeGeometry: geometry, token: token)
        let trim = MediaSupport.sanitizedTrim(start: range.start, end: range.end, assetDuration: info.duration)
        guard trim.duration > 0 else { throw MediaFailureBox(.unsupported) }
        try render(asset, info, trim, file, began)
        try commit(file, at: output, operationID: id, token: token)
        MediaSupport.makeVisibleIfNeeded(output)
        if tool == .videoCompressor {
            publish(.running(progress: 1, message: "video"), operationID: id)
        }
        publish(.completed(MediaResult(tool: tool, inputURL: input, outputURL: output,
                                      originalBytes: fileSize(input), outputBytes: fileSize(output),
                                      elapsed: Date().timeIntervalSince(began), text: nil)), operationID: id)
    }

    private func convertVideo(inputURL: URL,
                              stagedOutputURL: URL,
                              trim: MediaTrimRange,
                              options: MediaVideoOptions,
                              displaySize: CGSize,
                              started: Date,
                              operationID: UUID,
                              token: MediaCancellationToken) throws {
        func timestamp(_ seconds: Double) -> String {
            // avconvert always expects a decimal point, regardless of region.
            String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), seconds)
        }

        final class Diagnostics: @unchecked Sendable {
            private let lock = NSLock()
            private var tail = ""

            func append(_ bytes: Data) {
                guard !bytes.isEmpty, let text = String(data: bytes, encoding: .utf8) else { return }
                lock.withLock {
                    tail += text
                    if tail.count > 8_000 { tail = String(tail.suffix(8_000)) }
                }
            }

            var failure: String {
                let snapshot = lock.withLock { tail }
                let message = snapshot.trimmingCharacters(in: .whitespacesAndNewlines)
                return message.isEmpty ? "avconvert failed." : message
            }
        }

        let size = MediaSupport.scaledVideoSize(source: displaySize, maxDimension: options.maxDimension)
        let preset = avconvertPreset(codec: options.codec, maxDimension: max(Int(size.width), Int(size.height)),
                                     quality: options.quality)
        var arguments = ["--source", inputURL.path, "--preset", preset, "--output", stagedOutputURL.path,
                         "--replace", "--progress", "--start", timestamp(trim.start),
                         "--duration", timestamp(trim.duration)]
        if options.quality >= 0.82 { arguments.append("--multiPass") }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/avconvert")
        process.arguments = arguments
        let diagnostics = Diagnostics()
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let reader = pipe.fileHandleForReading
        reader.readabilityHandler = { diagnostics.append($0.availableData) }
        defer {
            reader.readabilityHandler = nil
            if process.isRunning { process.terminate() }
        }

        try launch(process: process, operationID: operationID, token: token)
        let estimate = max(1, trim.duration * 0.75)
        while process.isRunning {
            try checkCancellation(token)
            let fraction = Date().timeIntervalSince(started) / estimate
            publish(.running(progress: min(0.95, fraction), message: "video"), operationID: operationID)
            Thread.sleep(forTimeInterval: 0.08)
        }
        try checkCancellation(token)
        if process.terminationStatus != 0 {
            throw MediaFailureBox(.failed(diagnostics.failure))
        }
    }

    private func encodeVideoToTargetSize(asset: AVAsset,
                                         geometry: VideoGeometry?,
                                         stagedOutputURL: URL,
                                         trim: MediaTrimRange,
                                         targetBytes: Int64,
                                         operationID: UUID,
                                         token: MediaCancellationToken) throws {
        guard let geometry else { throw MediaFailureBox(.noVideoTrack) }
        let source = MediaVideoTargetEncoder.Source(asset: asset,
                                                    videoTrack: geometry.videoTrack,
                                                    audioTracks: geometry.audioTracks,
                                                    naturalSize: geometry.naturalSize,
                                                    preferredTransform: geometry.preferredTransform,
                                                    frameRate: geometry.frameRate)
        var publishedPercent = -1
        do {
            _ = try MediaVideoTargetEncoder.encode(
                source: source,
                trim: trim,
                targetBytes: targetBytes,
                destination: stagedOutputURL,
                isCancelled: { token.isCancelled },
                progress: { value in
                    // The encoder reports every frame, which would put thousands
                    // of hops on the main queue for one conversion.
                    let percent = Int(value * 100)
                    guard percent != publishedPercent else { return }
                    publishedPercent = percent
                    self.publish(.running(progress: value, message: "video"),
                                 operationID: operationID)
                })
        } catch let error as MediaVideoTargetEncoder.EncodeError {
            throw MediaFailureBox(mediaFailure(for: error))
        }
    }

    private func mediaFailure(for error: MediaVideoTargetEncoder.EncodeError) -> MediaFailure {
        switch error {
        case .unsupported: return .unsupported
        case .targetTooSmall: return .targetTooSmall
        case .cancelled: return .cancelled
        case let .failed(message): return .failed(message)
        }
    }

    private func makeGIFWork(inputURL: URL, outputURL: URL, options: MediaGIFOptions,
                             operationID: UUID, token: MediaCancellationToken) throws {
        let targeted = options.sizing == .targetSize
        try renderMovie(.gifMaker, input: inputURL, output: outputURL,
                        range: (options.start, options.end), geometry: targeted,
                        id: operationID, token: token) { asset, metadata, trim, file, _ in
            var plan = targeted
                ? MediaGIFSizePlan(width: MediaSupport.targetGIFStartWidth(sourceWidth: metadata.displaySize.width),
                                   fps: MediaSupport.targetGIFStartFPS(duration: trim.duration))
                : MediaGIFSizePlan(width: options.width,
                                   fps: MediaSupport.sanitizedFPS(options.fps, fallback: 12, maxFPS: 30))
            for pass in 1...MediaSupport.maximumTargetGIFPasses {
                try writeGIF(asset: asset, stagedOutputURL: file, trim: trim, width: plan.width,
                             fps: plan.fps, options: options, operationID: operationID, token: token)
                guard targeted else { return }
                let bytes = fileSize(file)
                guard bytes > options.targetBytes else { return }
                guard pass < MediaSupport.maximumTargetGIFPasses,
                      let smaller = MediaSupport.gifSizePlan(width: plan.width, fps: plan.fps,
                                                             actualBytes: bytes, targetBytes: options.targetBytes)
                else { break }
                plan = smaller
            }
            throw MediaFailureBox(.targetTooSmall)
        }
    }

    private func writeGIF(asset: AVAsset,
                          stagedOutputURL: URL,
                          trim: MediaTrimRange,
                          width: Int,
                          fps: Double,
                          options: MediaGIFOptions,
                          operationID: UUID,
                          token: MediaCancellationToken) throws {
        guard let frameCount = MediaSupport.safeGIFFrameCount(duration: trim.duration, fps: fps) else {
            throw MediaFailureBox(.gifTooLong(maxSeconds: MediaSupport.maximumGIFDuration(fps: fps)))
        }
        let properties = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps],
            kCGImageDestinationLossyCompressionQuality: MediaSupport.sanitizedQuality(options.quality),
        ] as CFDictionary
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let maximumFrameDimension = CGFloat(max(1, width))
        generator.maximumSize = CGSize(width: maximumFrameDimension, height: maximumFrameDimension)

        try? FileManager.default.removeItem(at: stagedOutputURL)
        guard let destination = CGImageDestinationCreateWithURL(stagedOutputURL as CFURL,
                                                               UTType.gif.identifier as CFString,
                                                               frameCount,
                                                               nil) else {
            throw MediaFailureBox(.unsupported)
        }
        if let loopCount = MediaSupport.gifLoopCount(loops: options.loops) {
            CGImageDestinationSetProperties(destination, [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFLoopCount: loopCount,
                ],
            ] as CFDictionary)
        }

        for index in 0..<frameCount {
            try checkCancellation(token)
            let second = min(trim.end, trim.start + Double(index) / fps)
            let image = try generateCGImage(from: generator, at: seconds(second), token: token)
            let resized = resize(image, maxDimension: width) ?? image
            CGImageDestinationAddImage(destination, resized, properties)
            publish(.running(progress: Double(index + 1) / Double(frameCount), message: "gif"),
                    operationID: operationID)
        }

        guard CGImageDestinationFinalize(destination) else { throw MediaFailureBox(.unsupported) }
    }

    private func processImagesWork(inputURLs: [URL],
                                   outputDirectory: URL,
                                   explicitOutputURL: URL?,
                                   options: MediaImageOptions,
                                   operationID: UUID,
                                   token: MediaCancellationToken) throws {
        let started = Date()
        let inputs = inputURLs.filter { !$0.path.isEmpty }
        guard !inputs.isEmpty else { throw MediaFailureBox(.noInput) }
        if explicitOutputURL == nil {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        }

        let logo: CGImage? = options.watermark.usesLogo
            ? MediaSupport.watermarkLogo(atPath: options.watermark.logoPath) : nil
        guard logo != nil || !options.watermark.usesLogo else { throw MediaFailureBox(.watermarkUnavailable) }

        // Reserve each final path as soon as its geometry is known. Failed
        // writes still own their slot for the remainder of the batch.
        var reserved = Set<String>()
        func render(_ input: URL, index: Int) throws -> URL {
            let prepared = try makeProcessedImage(inputURL: input, options: options,
                                                  watermarkLogo: logo, token: token)
            let output = explicitOutputURL ?? MediaSupport.imageOutputURL(
                for: input, outputDirectory: outputDirectory, options: options, index: index,
                outputSize: prepared.size, reservedPaths: reserved)
            reserved.insert(output.standardizedFileURL.path)
            let file = try stagedOutput(inputURL: input, outputURL: output)
            defer { MediaSupport.discardStagedOutput(file) }
            try writeImage(prepared.image, properties: prepared.properties, outputURL: file, options: options)
            try commit(file, at: output, operationID: operationID, token: token)
            MediaSupport.makeVisibleIfNeeded(output)
            preserveModificationDateIfNeeded(from: input, to: output, options: options)
            return output
        }

        let rows = try inputs.enumerated().map { offset, input -> MediaImageBatchItemResult in
            try checkCancellation(token)
            let size = fileSize(input)
            let row: MediaImageBatchItemResult
            do {
                let output = try render(input, index: offset + 1)
                row = .init(inputURL: input, outputURL: output, originalBytes: size,
                            outputBytes: fileSize(output), failure: nil)
            } catch {
                guard inputs.count > 1 else { throw error }
                let failure = (error as? MediaFailureBox)?.failure ?? .failed(error.localizedDescription)
                row = .init(inputURL: input, outputURL: nil, originalBytes: size, outputBytes: 0, failure: failure)
            }
            let progress = Double(offset + 1) / Double(inputs.count)
            publish(.running(progress: progress, message: "image"), operationID: operationID)
            return row
        }
        let outputs = rows.compactMap(\.outputURL)
        guard let first = outputs.first else {
            throw MediaFailureBox(rows.lazy.compactMap(\.failure).first ?? .unsupported)
        }
        let completed = rows.lazy.filter { $0.outputURL != nil }
        let result = MediaResult(tool: .imageCompressor, inputURL: inputs[0], outputURL: first,
                                 outputURLs: outputs, originalBytes: completed.reduce(0) { $0 + $1.originalBytes },
                                 outputBytes: completed.reduce(0) { $0 + $1.outputBytes },
                                 elapsed: Date().timeIntervalSince(started), text: nil, imageBatchItems: rows)
        publish(.completed(result), operationID: operationID)
    }

    private struct PreparedImage {
        let image: CGImage
        let properties: [CFString: Any]
        let size: CGSize
    }

    private struct ImageInput {
        let source: CGImageSource
        let properties: [CFString: Any]

        init(_ url: URL, options: CFDictionary?) throws {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
                  let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            else { throw MediaFailureBox(.unsupported) }
            self.source = source
            properties = metadata
        }

        func displaySize() throws -> CGSize {
            guard let size = MediaSupport.imageDisplaySize(properties: properties)
            else { throw MediaFailureBox(.unsupported) }
            return size
        }

        func checkedSize(_ size: CGSize) throws -> CGSize {
            guard MediaSupport.imageRenderSizeIsSafe(size) else { throw MediaFailureBox(.imageTooLarge) }
            return size
        }
    }

    private func makeProcessedImage(inputURL: URL,
                                    options: MediaImageOptions,
                                    watermarkLogo: CGImage?,
                                    token: MediaCancellationToken) throws -> PreparedImage {
        let input = try ImageInput(inputURL, options: [kCGImageSourceShouldCache: false] as CFDictionary)
        try checkCancellation(token)
        let dimensions = try input.displaySize()
        let mode = options.resizeMode
        let expected = try input.checkedSize(mode.targetSize(for: dimensions))
        guard let limit = MediaSupport.imageDecodeMaxPixel(sourceSize: dimensions, targetSize: expected,
                                                            resizeMode: mode) else { throw MediaFailureBox(.imageTooLarge) }
        guard let pixels = MediaImageProcessing.decode(input.source, maximumDimension: limit)
        else { throw MediaFailureBox(.unsupported) }
        // Thumbnail decoding can round either axis. Recheck allocation using
        // actual pixels while retaining the original metadata for export.
        let decoded = CGSize(width: pixels.width, height: pixels.height)
        let size = try input.checkedSize(mode.targetSize(for: decoded))
        let opaque = options.format == .jpeg || options.format == .pdf
        guard let image = renderImage(pixels, targetSize: size, resizeMode: mode, watermark: options.watermark,
                                      watermarkLogo: watermarkLogo, background: options.background,
                                      forceOpaque: opaque) else { throw MediaFailureBox(.unsupported) }
        return PreparedImage(image: image, properties: input.properties,
                             size: CGSize(width: image.width, height: image.height))
    }

    private func writeImage(_ image: CGImage,
                            properties: [CFString: Any],
                            outputURL: URL,
                            options: MediaImageOptions) throws {
        if options.format == .pdf {
            try writePDF(image: image, outputURL: outputURL,
                         quality: MediaSupport.sanitizedQuality(options.quality))
        } else {
            let type = options.format.contentType.identifier
            guard let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, type as CFString, 1, nil) else {
                throw MediaFailureBox(.unsupported)
            }
            var outputProperties: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: MediaSupport.sanitizedQuality(options.quality),
            ]
            if !options.stripMetadata {
                outputProperties.merge(sanitizedImageProperties(properties, image: image)) { current, _ in current }
            }
            CGImageDestinationAddImage(destination, image, outputProperties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw MediaFailureBox(.unsupported) }
        }
    }

    private func extractTextWork(inputURL: URL, outputURL: URL?, options: MediaTextOptions,
                                 operationID: UUID, token: MediaCancellationToken) throws {
        let started = Date()
        let input = try ImageInput(inputURL, options: nil)
        _ = try input.checkedSize(input.displaySize())
        let decode = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(input.source, 0, decode)
        else { throw MediaFailureBox(.unsupported) }
        try checkCancellation(token)
        publish(.running(progress: 0.2, message: "ocr"), operationID: operationID)
        let text = try recognize(image, options: options, id: operationID, token: token)
        if let file = outputURL {
            let scratch = try stagedOutput(inputURL: inputURL, outputURL: file)
            defer { MediaSupport.discardStagedOutput(scratch) }
            try text.write(to: scratch, atomically: true, encoding: .utf8)
            try commit(scratch, at: file, operationID: operationID, token: token)
            MediaSupport.makeVisibleIfNeeded(file)
        }
        let result = MediaResult(tool: .textExtractor, inputURL: inputURL, outputURL: outputURL,
                                 originalBytes: fileSize(inputURL),
                                 outputBytes: outputURL.map(fileSize) ?? Int64(text.utf8.count),
                                 elapsed: Date().timeIntervalSince(started), text: text)
        publish(.completed(result), operationID: operationID)
    }

    private func recognize(_ image: CGImage, options: MediaTextOptions, id: UUID,
                           token: MediaCancellationToken) throws -> String {
        let task = VNRecognizeTextRequest()
        task.recognitionLevel = options.accurate ? .accurate : .fast
        task.usesLanguageCorrection = options.languageCorrection
        let available = Set((try? task.supportedRecognitionLanguages()) ?? [])
        let languages = options.recognitionLanguages.filter(available.contains)
        if !languages.isEmpty { task.recognitionLanguages = languages }
        try setActiveVisionRequest(task, operationID: id, token: token)
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([task])
        try checkCancellation(token)
        var lines = [String]()
        for region in task.results ?? [] {
            if let match = region.topCandidates(1).first { lines.append(match.string) }
        }
        return lines.joined(separator: "\n")
    }

    private func stagedOutput(inputURL: URL, outputURL: URL) throws -> URL {
        guard !MediaSupport.fileURLsReferToSameItem(inputURL, outputURL) else {
            throw MediaFailureBox(.sameOutput)
        }
        return try MediaSupport.temporaryOutputURL(for: outputURL)
    }

    private func commit(_ stagedURL: URL,
                        at outputURL: URL,
                        operationID: UUID,
                        token: MediaCancellationToken) throws {
        lock.lock()
        defer { lock.unlock() }
        guard self.operationID == operationID, !token.isCancelled else {
            throw MediaFailureBox(.cancelled)
        }
        try MediaSupport.installStagedOutput(stagedURL, at: outputURL,
                                             replacingExisting: replacesExistingOutputs)
    }

    private func resize(_ image: CGImage, maxDimension: Int) -> CGImage? {
        let size = MediaSupport.scaledEvenSize(source: CGSize(width: image.width, height: image.height),
                                               maxDimension: maxDimension)
        guard Int(size.width) != image.width || Int(size.height) != image.height else { return image }
        guard let context = CGContext(data: nil,
                                      width: Int(size.width),
                                      height: Int(size.height),
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }

    private func renderImage(_ image: CGImage,
                             targetSize: CGSize,
                             resizeMode: MediaImageResizeMode,
                             watermark: MediaImageWatermark,
                             watermarkLogo: CGImage?,
                             background: MediaImageBackground,
                             forceOpaque: Bool) -> CGImage? {
        let width = max(1, Int(targetSize.width.rounded()))
        let height = max(1, Int(targetSize.height.rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: width,
                                         pixelsHigh: height,
                                         bitsPerSample: 8,
                                         samplesPerPixel: 4,
                                         hasAlpha: true,
                                         isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0,
                                         bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }

        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        let size = NSSize(width: CGFloat(width), height: CGFloat(height))
        let rect = NSRect(origin: .zero, size: size)
        if let fill = backgroundColor(background, forceOpaque: forceOpaque) {
            fill.setFill()
            rect.fill()
        }
        let drawRect = imageDrawRect(sourceSize: CGSize(width: image.width, height: image.height),
                                     canvasSize: size,
                                     resizeMode: resizeMode)
        NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)).draw(in: drawRect,
                                                 from: .zero,
                                                 operation: .sourceOver,
                                                 fraction: 1,
                                                 respectFlipped: false,
                                                 hints: [.interpolation: NSImageInterpolation.high.rawValue])
        drawWatermark(watermark, logo: watermarkLogo, canvasSize: size)
        NSGraphicsContext.current = previous
        return rep.cgImage
    }

    private func imageDrawRect(sourceSize: CGSize,
                               canvasSize: NSSize,
                               resizeMode: MediaImageResizeMode) -> NSRect {
        let canvas = NSRect(origin: .zero, size: canvasSize)
        guard resizeMode.kind == .exact, resizeMode.exactMode != .stretch else { return canvas }
        let width = max(1, sourceSize.width)
        let height = max(1, sourceSize.height)
        let x = canvasSize.width / width
        let y = canvasSize.height / height
        let scale = resizeMode.exactMode == .fit ? min(x, y) : max(x, y)
        let size = NSSize(width: width * scale, height: height * scale)
        let point = NSPoint(x: (canvasSize.width - size.width) / 2, y: (canvasSize.height - size.height) / 2)
        return NSRect(origin: point, size: size)
    }

    private func backgroundColor(_ background: MediaImageBackground, forceOpaque: Bool) -> NSColor? {
        switch background {
        case .transparent:
            return forceOpaque ? .white : nil
        case .white:
            return .white
        case .black:
            return .black
        }
    }

    private func drawWatermark(_ watermark: MediaImageWatermark,
                               logo: CGImage?,
                               canvasSize: NSSize) {
        guard watermark.isEnabled, NSGraphicsContext.current != nil else { return }
        let opacity = CGFloat(MediaSupport.sanitizedOpacity(watermark.opacity))
        let side = max(1, min(canvasSize.width, canvasSize.height))
        let margin = CGFloat(watermark.margin)

        func caption(_ text: String, points: CGFloat, minimumBlur: CGFloat) -> NSAttributedString {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = max(minimumBlur, points * 0.14)
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.45 * opacity)
            return NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: max(8, points), weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(opacity),
                .shadow: shadow
            ])
        }

        let image = watermark.usesLogo ? logo.map {
            NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
        } : nil
        let text = watermark.usesText ? watermark.text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        guard image != nil || !text.isEmpty else { return }
        var imageSize = NSSize.zero
        if let size = image?.size {
            let limit = max(12, side * CGFloat(watermark.scale))
            let ratio = min(limit / size.width, limit / size.height)
            imageSize = NSSize(width: size.width * ratio, height: size.height * ratio)
        }
        let points = max(12, min(96, side * 0.045))
        var label = text.isEmpty ? nil : caption(text, points: points, minimumBlur: 2)
        let gap = image != nil && label != nil ? max(6, side * 0.015) : 0
        let width = imageSize.width + gap + (label?.size().width ?? 0)
        let available = max(1, canvasSize.width - 2 * margin)
        let factor = width > available ? available / width : 1
        if factor < 1 {
            imageSize.width *= factor
            imageSize.height *= factor
            if let original = label {
                let font = original.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
                label = caption(text, points: max(8, font?.pointSize ?? 12) * factor, minimumBlur: 1)
            }
        }

        // The gap stays fixed. Measure again after applying the minimum font size.
        let labelSize = label?.size() ?? .zero
        let advance = imageSize.width + gap
        let content = NSSize(width: advance + labelSize.width, height: max(imageSize.height, labelSize.height))
        let origin = watermarkOrigin(position: watermark.position, contentSize: content,
                                     canvasSize: canvasSize, margin: margin)
        func centeredY(_ height: CGFloat) -> CGFloat { origin.y + (content.height - height) / 2 }
        if let image {
            let corner = NSPoint(x: origin.x, y: centeredY(imageSize.height))
            image.draw(in: NSRect(origin: corner, size: imageSize), from: .zero,
                       operation: .sourceOver, fraction: opacity)
        }
        label?.draw(at: NSPoint(x: origin.x + advance, y: centeredY(labelSize.height)))
    }

    private func watermarkOrigin(position: MediaImageWatermarkPosition,
                                 contentSize: NSSize,
                                 canvasSize: NSSize,
                                 margin: CGFloat) -> NSPoint {
        let maxX = max(margin, canvasSize.width - contentSize.width - margin)
        let maxY = max(margin, canvasSize.height - contentSize.height - margin)
        switch position {
        case .topLeft:
            return NSPoint(x: margin, y: maxY)
        case .topRight:
            return NSPoint(x: maxX, y: maxY)
        case .center:
            return NSPoint(x: max(margin, (canvasSize.width - contentSize.width) / 2),
                           y: max(margin, (canvasSize.height - contentSize.height) / 2))
        case .bottomLeft:
            return NSPoint(x: margin, y: margin)
        case .bottomRight:
            return NSPoint(x: maxX, y: margin)
        }
    }

    private func avconvertPreset(codec: MediaVideoCodec, maxDimension: Int, quality: Double) -> String {
        let level = MediaSupport.sanitizedQuality(quality)
        guard level >= 0.4 else { return "PresetLowQuality" }
        let best = codec == .hevc ? "PresetHEVCHighestQuality" : "PresetHighestQuality"
        guard level < 0.82 else { return best }
        let ladder: [(edge: Int, name: String)]
        if codec == .hevc {
            ladder = [(1920, "PresetHEVC1920x1080"), (3840, "PresetHEVC3840x2160")]
        } else {
            guard level >= 0.58 else { return "PresetMediumQuality" }
            ladder = [(640, "Preset640x480"), (960, "Preset960x540"),
                      (1280, "Preset1280x720"), (1920, "Preset1920x1080")]
        }
        return ladder.first { maxDimension <= $0.edge }?.name ?? best
    }

    private func seconds(_ value: Double) -> CMTime {
        CMTime(seconds: value, preferredTimescale: 600)
    }

    private struct VideoGeometry {
        let videoTrack: AVAssetTrack
        let audioTracks: [AVAssetTrack]
        let naturalSize: CGSize
        let preferredTransform: CGAffineTransform
        let frameRate: Double
    }

    private struct VideoMetadata {
        let duration: Double
        let displaySize: CGSize
        let geometry: VideoGeometry?
    }

    private func loadVideoMetadata(from asset: AVAsset,
                                   includeGeometry: Bool,
                                   token: MediaCancellationToken) throws -> VideoMetadata {
        try runAsync(token: token) {
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard let track = tracks.first else { throw MediaFailureBox(.noVideoTrack) }

            let duration = try await asset.load(.duration).seconds
            guard includeGeometry else {
                return VideoMetadata(duration: duration, displaySize: .zero, geometry: nil)
            }

            let naturalSize = try await track.load(.naturalSize)
            let preferredTransform = try await track.load(.preferredTransform)
            let frameRate = Double(try await track.load(.nominalFrameRate))
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            let transformed = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
            let displaySize = CGSize(width: abs(transformed.width), height: abs(transformed.height))
            return VideoMetadata(duration: duration,
                                 displaySize: displaySize,
                                 geometry: VideoGeometry(videoTrack: track,
                                                         audioTracks: audioTracks,
                                                         naturalSize: naturalSize,
                                                         preferredTransform: preferredTransform,
                                                         frameRate: frameRate))
        }
    }

    private func generateCGImage(from generator: AVAssetImageGenerator,
                                 at time: CMTime,
                                 token: MediaCancellationToken) throws -> CGImage {
        let response = AsyncResultBox<CGImage>()
        let done = DispatchSemaphore(value: 0)
        generator.generateCGImageAsynchronously(for: time) { image, _, error in
            if let image { response.set(.success(image)) }
            else { response.set(.failure(error ?? MediaFailureBox(.failed("Video frame unavailable.")))) }
            done.signal()
        }
        return try awaitResult(response, signal: done, token: token, missing: "Video frame unavailable.") {
            generator.cancelAllCGImageGeneration()
        }
    }

    private func runAsync<T>(token: MediaCancellationToken,
                             _ operation: @escaping () async throws -> T) throws -> T {
        let response = AsyncResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        let task = Task {
            do { response.set(.success(try await operation())) }
            catch { response.set(.failure(error)) }
            done.signal()
        }
        return try awaitResult(response, signal: done, token: token, missing: "Video metadata unavailable.") {
            task.cancel()
        }
    }

    private func awaitResult<T>(_ response: AsyncResultBox<T>, signal: DispatchSemaphore,
                                token: MediaCancellationToken, missing: String, cancel: () -> Void) throws -> T {
        while signal.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
            if token.isCancelled {
                cancel()
                throw MediaFailureBox(.cancelled)
            }
        }
        try checkCancellation(token)
        guard let result = response.get() else { throw MediaFailureBox(.failed(missing)) }
        return try result.get()
    }

    private func sanitizedImageProperties(_ properties: [CFString: Any], image: CGImage) -> [CFString: Any] {
        var clean = properties
        clean.removeValue(forKey: kCGImagePropertyOrientation)
        clean[kCGImagePropertyPixelWidth] = image.width
        clean[kCGImagePropertyPixelHeight] = image.height
        return clean
    }

    /// CGImageDestination accepts com.adobe.pdf but ignores the lossy quality,
    /// embedding the bitmap losslessly. Re-encoding as JPEG at the chosen
    /// quality and drawing that image into a PDF context makes Quartz embed
    /// the JPEG stream as-is, so the quality slider keeps working for PDF.
    private func writePDF(image: CGImage, outputURL: URL, quality: Double) throws {
        let jpegData = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(jpegData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MediaFailureBox(.unsupported)
        }
        CGImageDestinationAddImage(encoder, image, [
            kCGImageDestinationLossyCompressionQuality: quality,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(encoder),
              let encodedSource = CGImageSourceCreateWithData(jpegData, nil),
              let encoded = CGImageSourceCreateImageAtIndex(encodedSource, 0, nil) else {
            throw MediaFailureBox(.unsupported)
        }
        var mediaBox = CGRect(x: 0, y: 0, width: CGFloat(encoded.width), height: CGFloat(encoded.height))
        guard let pdf = CGContext(outputURL as CFURL, mediaBox: &mediaBox, nil) else {
            throw MediaFailureBox(.unsupported)
        }
        pdf.beginPDFPage(nil)
        pdf.draw(encoded, in: mediaBox)
        pdf.endPDFPage()
        pdf.closePDF()
    }

    private func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    private func preserveModificationDateIfNeeded(from inputURL: URL,
                                                  to outputURL: URL,
                                                  options: MediaImageOptions) {
        guard options.preserveModificationDate,
              let date = try? inputURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return }
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: outputURL.path)
    }

    private func checkCancellation(_ token: MediaCancellationToken) throws {
        if token.isCancelled { throw MediaFailureBox(.cancelled) }
    }

    /// Launch and cancellation share one lock, so a process either starts and
    /// becomes cancellable before the lock is released, or never starts after
    /// its operation was replaced or cancelled.
    private func launch(process: Process,
                        operationID: UUID,
                        token: MediaCancellationToken) throws {
        lock.lock()
        defer { lock.unlock() }
        guard self.operationID == operationID, !token.isCancelled else {
            throw MediaFailureBox(.cancelled)
        }
        try process.run()
        activeProcess = process
    }

    private func setActiveVisionRequest(_ request: VNRequest,
                                        operationID: UUID,
                                        token: MediaCancellationToken) throws {
        lock.lock()
        defer { lock.unlock() }
        guard self.operationID == operationID, !token.isCancelled else {
            throw MediaFailureBox(.cancelled)
        }
        activeVisionRequest = request
    }

    private func publish(_ state: MediaServiceState, operationID id: UUID) {
        let deliver = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard self.operationID == id else { self.lock.unlock(); return }
            let owner = self.workspace
            if state.isTerminal || state == .idle {
                self.operationID = nil
                self.token = nil
                self.activeProcess = nil
                self.activeVisionRequest = nil
                self.workspace = nil
            }
            self.lock.unlock()
            owner?.state = state
            self.state = state
        }
        if Thread.isMainThread { deliver() } else { DispatchQueue.main.async(execute: deliver) }
    }
}

private extension MediaServiceState {
    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled:
            return true
        case .idle, .ready, .running:
            return false
        }
    }
}

private struct MediaFailureBox: Error {
    let failure: MediaFailure

    init(_ failure: MediaFailure) {
        self.failure = failure
    }
}
