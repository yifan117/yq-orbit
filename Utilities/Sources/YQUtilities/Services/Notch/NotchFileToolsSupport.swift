// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: centralise cancellation checks around archive launch and installation.

import Darwin
import Foundation

enum NotchFileToolsSupport {
    static let dropSpacing: CGFloat = 12

    static func mediaDropArea(in geometry: NotchGeometry, size: CGSize) -> CGRect {
        let content = geometry.contentSize(for: size)
        return CGRect(x: size.width / 2 + dropSpacing / 2,
                      y: geometry.pageTopInset,
                      width: max(0, (content.width - dropSpacing) / 2), height: content.height)
    }

    static func optimizationTool(for urls: [URL]) -> MediaTool? {
        if MediaTool.imageCompressor.acceptsInputs(urls) { return .imageCompressor }
        if MediaTool.videoCompressor.acceptsInputs(urls) { return .videoCompressor }
        return nil
    }

    static func destinationIsOutsideInputs(_ destination: URL, inputs: [URL]) -> Bool {
        guard !inputs.isEmpty, destination.isFileURL, inputs.allSatisfy(\.isFileURL) else { return false }
        let manager = FileManager.default
        // A new archive has no file identity yet. Check its containing directory instead.
        var target = destination.resolvingSymlinksInPath().standardizedFileURL
        if !manager.fileExists(atPath: target.path) { target.deleteLastPathComponent() }
        target = target.resolvingSymlinksInPath()

        do {
            for input in inputs {
                let source = input.resolvingSymlinksInPath().standardizedFileURL
                guard source.path != "/" else { return false }
                // Use volume-aware identity for aliases and case-insensitive names.
                var relation = FileManager.URLRelationship.other
                try manager.getRelationship(&relation, ofDirectoryAt: source, toItemAt: target)
                guard relation == .other else { return false }
            }
            return true
        } catch {
            return false
        }
    }
}

/// Owns one requested archive operation; cancellation and installation share a lock
/// so a cancelled job cannot publish a partly written file over an existing item.
final class NotchArchiveOperation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?
    private let makeProcess: (URL, URL, Bool) -> Process

    init(makeProcess: ((URL, URL, Bool) -> Process)? = nil) {
        self.makeProcess = makeProcess ?? Self.archiver
    }

    func cancel(immediately: Bool = false) {
        let child = lock.withLock { () -> Process? in
            cancelled = true
            guard let process else { return nil }
            if process.isRunning {
                if immediately { kill(process.processIdentifier, SIGKILL) }
                else { process.terminate() }
            }
            return process
        }
        guard let child, !immediately else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
    }

    func archive(_ input: URL, to output: URL) throws {
        let mayStart = lock.withLock { !cancelled }
        guard mayStart else { throw CancellationError() }
        guard input.isFileURL, output.isFileURL,
              NotchFileToolsSupport.destinationIsOutsideInputs(output, inputs: [input]) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let values = try input.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true || values.isDirectory == true || values.isSymbolicLink == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let staged = try MediaSupport.temporaryOutputURL(for: output)
        defer { MediaSupport.discardStagedOutput(staged) }
        let child = makeProcess(input, staged, values.isDirectory == true)
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in finished.signal() }
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            try child.run()
            process = child
        }
        // No lock while waiting. Cancellation must be able to reach the child.
        finished.wait()
        try lock.withLock {
            defer { process = nil }
            guard !cancelled else { throw CancellationError() }
            guard child.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
            try MediaSupport.installStagedOutput(staged, at: output, replacingExisting: false)
        }
    }

    private static func archiver(_ input: URL, _ output: URL, _ directory: Bool) -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        child.arguments = ["-c", "-k", "--sequesterRsrc"]
            + (directory ? ["--keepParent"] : [])
            + [input.path, output.path]
        return child
    }
}
