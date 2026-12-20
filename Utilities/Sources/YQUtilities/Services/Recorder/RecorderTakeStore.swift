// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Share metadata checks and classify private takes before recovery.
// Modified by YQ Software Solutions on 2026-12-20: Limit rollback to copied files and validate leased masters before removal.

import AVFoundation
import Darwin
import Foundation

/// Where recordings live before they become a file the person keeps.
///
/// A recording is a small folder holding the untouched master, so the editor
/// can always start over from the original pixels instead of from an already
/// rendered result. The person never sees the folder: they see a recording,
/// and then a video file wherever they chose to save it. The folder lives
/// exactly as long as the editor that owns it, so there is never a pile of
/// intermediates nobody asked for.
final class RecorderTakeStore: @unchecked Sendable {
    static let shared = RecorderTakeStore()

    enum AudioContainer: String, Sendable {
        case m4a, mov

        init(systemAudio: Bool, microphone: Bool) {
            self = systemAudio && microphone ? .mov : .m4a
        }
    }

    struct Take: Equatable, Sendable {
        let id: UUID
        let folder: URL
        let audioContainer: AudioContainer?

        init(id: UUID, folder: URL, audioContainer: AudioContainer? = nil) {
            self.id = id
            self.folder = folder
            self.audioContainer = audioContainer
        }

        var videoURL: URL {
            folder.appendingPathComponent(audioContainer.map { "audio." + $0.rawValue }
                ?? RecorderSupport.takeVideoName)
        }
        var pointerURL: URL { folder.appendingPathComponent(RecorderSupport.takePointerName) }
        var typingURL: URL { folder.appendingPathComponent(RecorderSupport.takeTypingName) }
        var editURL: URL { folder.appendingPathComponent(RecorderSupport.takeEditName) }
    }

    private let manager = FileManager.default
    private let root: URL?
    private let lock = NSLock()
    private var audioLeases: [UUID: Int32] = [:]

    init(root: URL? = PrivateFileStore.containerURL?
        .appendingPathComponent("Recordings", isDirectory: true)) {
        self.root = root
    }

    deinit {
        for descriptor in audioLeases.values { close(descriptor) }
    }

    // MARK: - Location

    /// Space left where recordings are written, the way the system reports it
    /// for something the person actually wants to keep.
    func freeBytes() -> Int64 {
        guard let root else { return 0 }
        let probe = manager.fileExists(atPath: root.path)
            ? root
            : manager.homeDirectoryForCurrentUser
        return freeBytes(at: probe)
    }

    private var recordingRoot: URL? {
        guard let root, !isSymbolicLink(root), !isSymbolicLink(root.deletingLastPathComponent())
        else { return nil }
        return root
    }

    // MARK: - Lifecycle

    func makeTake(audioContainer: AudioContainer? = nil) -> Take? {
        lock.withLock {
            guard let root = recordingRoot else { return nil }
            let id = UUID()
            let folder = root.appendingPathComponent(RecorderSupport.takeFolderName(id: id),
                                                     isDirectory: true)
            guard PrivateFileStore.createDirectory(at: folder, container: root.deletingLastPathComponent())
            else { return nil }
            let take = Take(id: id, folder: folder, audioContainer: audioContainer)
            if audioContainer != nil {
                guard let descriptor = try? lease(take) else {
                    try? manager.removeItem(at: folder)
                    return nil
                }
                audioLeases[id] = descriptor
            }
            return take
        }
    }

    func finishAudioCapture(_ take: Take, written: Bool) {
        lock.withLock {
            guard let descriptor = audioLeases.removeValue(forKey: take.id) else { return }
            defer { close(descriptor) }
            if written, owns(take) {
                // Discovery can still recover a readable master if the app
                // stops before this marker is written or storage is full.
                PrivateFileStore.write(Data([1]), to: take.folder.appendingPathComponent("audio-ready"))
            }
        }
    }

    /// A directory lease needs no mutable lockfile and dies with the process.
    /// A second app instance cannot sweep or discard a live audio take.
    private func lease(_ take: Take) throws -> Int32 {
        guard ownsFolder(take) else { throw CocoaError(.fileNoSuchFile) }
        let descriptor = open(take.folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            close(descriptor)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(error))
        }
        return descriptor
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    /// Gives an ordinary movie the same private, disposable master a screen
    /// recording gets. The copy is intentionally independent: edits or
    /// external changes to either file can never affect the other one.
    func importVideo(at sourceURL: URL) -> Take? {
        guard let take = makeTake() else { return nil }
        guard importVideo(at: sourceURL, into: take) else {
            delete(take)
            return nil
        }
        return take
    }

    /// The file operation is separate from choosing the private folder so the
    /// transactional contract can be exercised without touching app storage.
    func importVideo(at sourceURL: URL, into take: Take) -> Bool {
        guard fits(sourceURL, in: take.folder) else { return false }
        do {
            try manager.copyItem(at: sourceURL, to: take.videoURL)
            return true
        } catch {
            try? manager.removeItem(at: take.videoURL)
            return false
        }
    }

    static func canImport(fileSize: Int64, availableBytes: Int64) -> Bool {
        guard fileSize > 0, availableBytes >= fileSize else { return false }
        return availableBytes - fileSize >= RecorderSupport.minimumFreeBytesToContinue
    }

    /// Keep one independent file for both preview and export. Its folder lives
    /// until the take closes, including while undo can still restore the image.
    func importImage(at sourceURL: URL, into take: Take) -> URL? {
        copyImage(at: sourceURL, into: take.folder)
    }

    /// The same private image copy is used by recordings and saved presets.
    /// The destination must already exist, so a closed recording stays closed.
    func copyImage(at sourceURL: URL, into directory: URL) -> URL? {
        guard fits(sourceURL, in: directory) else { return nil }
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = folder.appendingPathComponent(sourceURL.lastPathComponent)
        do {
            // Never recreate a take that closed while this import was queued.
            try manager.createDirectory(at: folder, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            try manager.copyItem(at: sourceURL, to: destination)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            guard MediaSupport.imageThumbnail(at: destination, maxPixel: 1) != nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return destination
        } catch {
            try? manager.removeItem(at: folder)
            return nil
        }
    }

    /// Recovery must distinguish a missing or unsuitable master from one
    /// whose metadata is temporarily unavailable. Only the former can expire.
    private enum FileState {
        case regular(Int64)
        case unavailable
        case other
    }

    private func inspect(_ url: URL) -> FileState {
        do {
            let keys: Set<URLResourceKey> = [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey]
            let info = try url.resourceValues(forKeys: keys)
            guard info.isRegularFile == true && info.isSymbolicLink != true else { return .other }
            guard let bytes = info.fileSize else { return .unavailable }
            return .regular(Int64(bytes))
        } catch {
            let failure = error as NSError
            switch (failure.domain, failure.code) {
            case (NSCocoaErrorDomain, CocoaError.fileNoSuchFile.rawValue),
                 (NSCocoaErrorDomain, CocoaError.fileReadNoSuchFile.rawValue),
                 (NSPOSIXErrorDomain, Int(ENOENT)):
                return .other
            default:
                return .unavailable
            }
        }
    }

    private func fits(_ source: URL, in directory: URL) -> Bool {
        guard case let .regular(bytes) = inspect(source), bytes > 0 else { return false }
        return Self.canImport(fileSize: bytes, availableBytes: freeBytes(at: directory))
    }

    private func freeBytes(at url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// Sharing never accepts a raw caller-supplied URL. The staged master must
    /// still be the regular file inside the exact private recording folder
    /// this store assigned to its id, with no symbolic-link escape.
    func owns(_ take: Take) -> Bool {
        guard ownsFolder(take), case let .regular(bytes) = inspect(take.videoURL) else { return false }
        return bytes > 0
    }

    private func ownsFolder(_ take: Take) -> Bool {
        guard let root = recordingRoot else { return false }
        let expected = root.appendingPathComponent(RecorderSupport.takeFolderName(id: take.id),
                                                    isDirectory: true)
        guard take.folder.standardizedFileURL == expected.standardizedFileURL,
              let values = try? expected.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    func delete(_ take: Take) {
        lock.withLock {
            try? manager.removeItem(at: take.folder)
            if let descriptor = audioLeases.removeValue(forKey: take.id) { close(descriptor) }
        }
    }

    /// Turns a finished take into the file the person keeps. The take stays
    /// intact if either step fails, so the editor can still recover it.
    func saveDirectly(_ take: Take, to destination: URL) throws {
        // Only a successful copy gives us a destination we may roll back.
        try manager.copyItem(at: take.videoURL, to: destination)
        var committed = false
        defer {
            if !committed { try? manager.removeItem(at: destination) }
        }
        try manager.removeItem(at: take.folder)
        committed = true
    }

    /// A completed audio file is its own recovery record. This also finds
    /// legacy audio-only takes named take.mov and fragments readable after
    /// interruption, with no registration gap after AVAssetWriter finishes.
    func recoverableAudioTakes() async -> [Take] {
        var dated: [(take: Take, finished: Date)] = []
        for candidate in takes() {
            guard await audioStatus(candidate) == .audio,
                  let token = try? lease(candidate) else { continue }
            defer { close(token) }
            guard owns(candidate) else { continue }
            // Snapshot once while leased so sorting performs no file I/O.
            dated.append((candidate, finishedAt(candidate) ?? .distantPast))
        }
        return dated.sorted { $0.finished > $1.finished }.map { $0.take }
    }

    func saveAudio(_ take: Take, to destination: URL) async throws {
        func outsideRecordings(_ directory: URL) -> Bool {
            guard let root else { return false }
            let base = root.resolvingSymlinksInPath().path
            let path = directory.resolvingSymlinksInPath().path
            if path.caseInsensitiveCompare(base) == .orderedSame { return false }
            return !path.lowercased().hasPrefix(base.lowercased() + "/")
        }

        let descriptor = try lease(take)
        defer { close(descriptor) }
        guard await audioStatus(take) == .audio else { throw CocoaError(.fileReadCorruptFile) }
        let master = take.videoURL
        guard owns(take), destination.isFileURL,
              destination.pathExtension.lowercased() == master.pathExtension,
              outsideRecordings(destination.deletingLastPathComponent()) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }

        // Stage beside the destination so exclusive publication is a single
        // rename even when the private recording lives on another volume.
        let folder = RecorderSupport.stagingURL(for: destination)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        let copy = folder.appendingPathComponent(destination.lastPathComponent)
        try manager.copyItem(at: master, to: copy)
        if renamex_np(copy.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        // Report a failed master removal without rolling back the saved copy.
        try manager.removeItem(at: master)
        try? manager.removeItem(at: take.folder)
    }

    func discardAudio(_ take: Take) async throws {
        let descriptor = try lease(take)
        defer { close(descriptor) }
        let status = await audioStatus(take)
        try removeAudioMaster(take, status: status)
    }

    private func removeAudioMaster(_ take: Take, status: AudioStatus) throws {
        // Status can suspend. Check ownership immediately before removal while still leased.
        guard status == .audio, owns(take) else { throw CocoaError(.fileReadCorruptFile) }
        try manager.removeItem(at: take.videoURL)
        // Once the master is gone, an empty folder must not make discard fail.
        try? manager.removeItem(at: take.folder)
    }

    func takes() -> [Take] {
        guard let root = recordingRoot,
              let entries = try? manager.contentsOfDirectory(atPath: root.path) else { return [] }
        return entries.compactMap { name in
            guard let id = RecorderSupport.takeID(fromFolderName: name) else { return nil }
            return identify(id: id, folder: root.appendingPathComponent(name, isDirectory: true))
        }
    }

    private func identify(id: UUID, folder: URL) -> Take? {
        let video = Take(id: id, folder: folder)
        guard ownsFolder(video) else { return nil }
        // Preserve audio priority even when a symbolic link is dangling.
        // The ownership check separately rejects links as usable masters.
        let audio = [AudioContainer.m4a, .mov].lazy.map {
            Take(id: id, folder: folder, audioContainer: $0)
        }
        return audio.first { candidate in
            let url = candidate.videoURL
            return manager.fileExists(atPath: url.path) || isSymbolicLink(url)
        } ?? video
    }

    /// When a take stopped being written, read from the master itself so no
    /// extra bookkeeping file has to stay in sync with reality.
    func finishedAt(_ take: Take) -> Date? {
        let values = try? take.videoURL.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate
    }

    private enum AudioStatus {
        case audio, other, uncertain
    }

    private func audioStatus(_ take: Take) async -> AudioStatus {
        guard ownsFolder(take) else { return .uncertain }
        switch inspect(take.videoURL) {
        case .unavailable: return .uncertain
        case .other: return .other
        case .regular(let bytes) where bytes <= 0: return .other
        case .regular: break
        }
        if take.audioContainer != nil {
            let marker = take.folder.appendingPathComponent("audio-ready")
            if case .regular(1) = inspect(marker), (try? Data(contentsOf: marker)) == Data([1]) {
                return .audio
            }
        }
        guard manager.isReadableFile(atPath: take.videoURL.path) else { return .uncertain }
        let asset = AVURLAsset(url: take.videoURL)
        do {
            let tracks = try await asset.load(.tracks)
            guard tracks.contains(where: { $0.mediaType == .audio }),
                  !tracks.contains(where: { $0.mediaType == .video }),
                  try await asset.load(.isPlayable),
                  try await asset.load(.duration).seconds > 0 else { return .other }
            return .audio
        } catch {
            let error = error as NSError
            if error.domain == AVFoundationErrorDomain,
               [AVError.fileFormatNotRecognized.rawValue, AVError.fileFailedToParse.rawValue,
                AVError.invalidSourceMedia.rawValue].contains(error.code) {
                return .other
            }
            // Access or service failures do not establish that a nonempty
            // audio file is disposable. Retry inspection on the next sweep.
            // Pre-upgrade audio also used take.mov. An inspection failure
            // cannot prove that one is a disposable video take.
            return .uncertain
        }
    }

    // MARK: - Sweep

    /// Eligible abandoned and incomplete takes expire. Recoverable audio runs
    /// through the same filesystem discovery the settings view uses.
    func sweep(keeping owned: Set<UUID> = [], now: Date = Date()) async {
        // Apply the age policy once to a snapshot. Only unfinished takes
        // need a second metadata read to date the folder itself.
        let candidates = takes().filter { !owned.contains($0.id) }
        let dates = candidates.map { take in
            let finished = finishedAt(take)
            let created = finished == nil
                ? try? take.folder.resourceValues(forKeys: [.creationDateKey]).creationDate
                : nil
            return (id: take.id, finishedAt: finished, createdAt: created)
        }
        let expired = Set(RecorderSupport.orphanTakeIDs(dates, now: now))
        for (take, snapshot) in zip(candidates, dates) where expired.contains(take.id) {
            guard let descriptor = try? lease(take) else { continue }
            defer { close(descriptor) }
            // A writer may have finished either before the lease or during inspection.
            guard finishedAt(take) == snapshot.finishedAt, await audioStatus(take) == .other,
                  ownsFolder(take), finishedAt(take) == snapshot.finishedAt else { continue }
            try? manager.removeItem(at: take.folder)
        }
    }
}
