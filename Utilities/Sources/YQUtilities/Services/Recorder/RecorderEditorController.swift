// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.
// YQ modification 2026-12-20 — Share lane transactions, preview candidate cuts and seek through one time map.

import AVFoundation
import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// What the editor view watches. Holds the document, the player and the
/// filmstrip; every change goes through here so undo has one thing to record.
final class RecorderEditorModel: ObservableObject, BackdropEditing {
    enum ExportPhase: Equatable {
        case saving
        case compressing
        case uploading
    }

    enum ShareFailure: Error {
        case tooLarge
        case failed
        case cancelled
    }

    let take: RecorderTakeStore.Take
    let player: AVPlayer

    @Published private(set) var duration: Double = 0
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var thumbnails: [CGImage] = []
    @Published private(set) var isExporting = false
    @Published private(set) var exportProgress: Double = 0
    @Published private(set) var exportPhase: ExportPhase = .saving
    /// The last file this recording produced. Kept so the editor can hand it
    /// over: a HUD naming a folder is not the same as giving somebody the file.
    @Published private(set) var lastExportedURL: URL?
    @Published private(set) var editPresets: [RecorderEditPreset] = []
    @Published private(set) var isUpdatingPreset = false
    @Published private(set) var audioWaveforms: [RecorderAudioSource: [Float]] = [:]
    @Published var document: RecorderEditDocument {
        didSet { documentDidChange(from: oldValue) }
    }

    /// Undo keeps whole documents. They are a few dozen bytes each, so the
    /// stack can be deep without the cost the screenshot editor pays for
    /// snapshotting images.
    fileprivate var undoStack: [RecorderEditDocument] = []
    fileprivate var redoStack: [RecorderEditDocument] = []
    fileprivate var suppressUndo = false

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    private var timeObserver: Any?
    private var thumbnailTask: Task<Void, Never>?
    private var waveformTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var compositionTask: Task<Void, Never>?
    private lazy var sourceAsset = AVURLAsset(url: take.videoURL)
    /// How long the finished video is, which is what the transport shows.
    @Published private(set) var outputDuration: Double = 0
    private(set) var sourceSize: CGSize = .zero
    private var sourceFrameRate = 60
    private var audioTrackIDs: [RecorderAudioSource: CMPersistentTrackID] = [:]
    private(set) var audioSources: Set<RecorderAudioSource> = []
    private(set) var pointerTrack = RecorderPointerTrack()
    private(set) var typingTrack = RecorderTypingTrack()
    /// True when the recording carries a pointer track at all. Without one the
    /// pointer and zoom controls have nothing to act on and are hidden rather
    /// than shown doing nothing.
    var hasPointerTrack: Bool { !pointerTrack.isEmpty }
    private var typingTimes: [Double] {
        document.zoomsOnTyping ? typingTrack.times : []
    }

    var trim: RecorderSupport.Trim {
        document.trim(duration: duration)
    }

    init(take: RecorderTakeStore.Take) {
        self.take = take
        let item = AVPlayerItem(url: take.videoURL)
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        // A recording opened for the first time starts from the person's own
        // preferences; after that the edit next to the master wins, so
        // reopening finds exactly what was left behind.
        if let saved = try? Data(contentsOf: take.editURL) {
            document = RecorderEditDocument.decoded(saved)
        } else {
            let defaults = UserDefaults.standard
            document = RecorderEditDocument(
                quality: RecorderSupport.sanitizedQuality(
                    defaults.string(forKey: DefaultsKey.recorderQuality)).rawValue,
                keepsSystemAudio: defaults.bool(forKey: DefaultsKey.recorderSystemAudio),
                gifSize: RecorderSupport.sanitizedGIFSize(
                    defaults.string(forKey: DefaultsKey.recorderGIFSize)).rawValue,
                gifFrameRate: RecorderSupport.sanitizedGIFFrameRate(
                    defaults.integer(forKey: DefaultsKey.recorderGIFFrameRate)),
                zoomEnabled: defaults.bool(forKey: DefaultsKey.recorderAutomaticZoom))
        }
        player.isMuted = false
        pointerTrack = RecorderPointerTrack.decoded(try? Data(contentsOf: take.pointerURL))
        typingTrack = RecorderTypingTrack.decoded(try? Data(contentsOf: take.typingURL))
        loadEditPresets()
        loadBackdropPresets()
        observeTime()
        load()
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        thumbnailTask?.cancel()
        waveformTask?.cancel()
        previewTask?.cancel()
        compositionTask?.cancel()
    }

    // MARK: - Loading

    private func load() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let asset = self.sourceAsset
            guard let length = try? await asset.load(.duration) else { return }
            self.duration = max(0, length.seconds)

            // Geometry fields are independent. A missing transform should still
            // leave the track's natural dimensions available to the editor.
            if let video = try? await asset.loadTracks(withMediaType: .video).first {
                async let size = try? video.load(.naturalSize)
                async let transform = try? video.load(.preferredTransform)
                let (dimensions, rotation) = await (size, transform)
                let geometry = RecorderSupport.videoGeometry(
                    naturalSize: dimensions ?? .zero, preferredTransform: rotation ?? .identity)
                self.sourceSize = geometry.size
                self.sourceFrameRate = await RecorderCaptureRate.frameRate(of: video)
            }

            let audio = await RecorderAudioSource.tracks(in: asset)
            self.audioSources = Set(audio.keys)
            self.loadAudioWaveforms(audio)
            self.document = self.document.sanitized(duration: self.duration)
            self.generateZoomsIfNeeded()
            self.loadThumbnails()
            self.rebuildComposition()
        }
    }

    /// What the player actually plays: the kept stretches, joined. Building it
    /// is what makes a piece cut out of the middle genuinely absent while
    /// scrubbing instead of skipped over by a player pretending.
    func rebuildComposition() {
        compositionTask?.cancel()
        guard duration > 0 else { return }
        let ranges = document.keptRanges(duration: duration)
        let asset = sourceAsset
        compositionTask = Task { @MainActor [weak self] in
            guard let result = await RecorderComposition.build(from: asset,
                                                               ranges: ranges,
                                                               includesAudio: true),
                  let self, !Task.isCancelled
            else { return }
            let item = AVPlayerItem(asset: result.asset)
            self.audioTrackIDs = result.audioTrackIDs
            item.audioMix = RecorderComposition.audioMix(trackIDs: result.audioTrackIDs,
                                                         document: self.document)
            self.player.replaceCurrentItem(with: item)
            self.player.isMuted = false
            self.outputDuration = CMTimeGetSeconds(result.duration)
            self.rebuildPreview()
        }
    }

    private func loadAudioWaveforms(_ tracks: [RecorderAudioSource: AVAssetTrack]) {
        waveformTask?.cancel()
        let duration = duration
        let asset = sourceAsset
        waveformTask = Task.detached(priority: .utility) { [weak self] in
            var waveforms: [RecorderAudioSource: [Float]] = [:]
            for source in RecorderAudioSource.allCases {
                guard let track = tracks[source], !Task.isCancelled else { continue }
                waveforms[source] = RecorderAudioWaveform.load(asset: asset,
                                                               track: track,
                                                               duration: duration,
                                                               count: 220)
            }
            guard !Task.isCancelled else { return }
            let result = waveforms
            await MainActor.run { [weak self] in self?.audioWaveforms = result }
        }
    }

    private func loadThumbnails() {
        let samples = RecorderSupport.filmstripTimes(duration: duration, count: 14)
        guard !samples.isEmpty else { return }
        thumbnailTask = Task.detached(priority: .userInitiated) { [weak self, url = take.videoURL] in
            guard let strip = await RecorderEditorModel.filmstrip(at: url, samples: samples) else { return }
            await MainActor.run { [weak self] in self?.thumbnails = strip }
        }
    }

    // Cancellation discards the strip. An unreadable sample leaves a gap;
    // even an empty, completed strip replaces the previous thumbnails.
    private static func filmstrip(at url: URL, samples: [Double]) async -> [CGImage]? {
        let reader = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        reader.appliesPreferredTrackTransform = true
        reader.maximumSize = CGSize(width: 240, height: 240)
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        reader.requestedTimeToleranceBefore = tolerance
        reader.requestedTimeToleranceAfter = tolerance

        var strip: [CGImage] = []
        strip.reserveCapacity(samples.count)
        for sample in samples {
            guard !Task.isCancelled else { return nil }
            let time = CMTime(seconds: sample, preferredTimescale: tolerance.timescale)
            if let frame = try? await reader.image(at: time) {
                strip.append(frame.image)
            }
        }
        return strip
    }

    // MARK: - Playback

    private func observeTime() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1.0 / 30, preferredTimescale: 600),
            queue: .main) { [weak self] time in
                guard let self else { return }
                // The player runs on the FINISHED video's clock; the strip,
                // the lane and everything else run on the recording's. One
                // conversion, in one place.
                self.currentTime = CMTimeGetSeconds(time)
                if self.isPlaying, self.currentTime >= self.outputDuration - 0.02 {
                    self.pause()
                    self.seekOutput(to: 0)
                }
            }
    }

    /// Where the playhead is in the RECORDING, which is what the timeline draws.
    var sourceTime: Double {
        RecorderTimeline.sourceTime(forOutput: currentTime,
                                    trim: document.trim(duration: duration),
                                    cuts: RecorderTimeline.normalized(cuts: document.cuts,
                                                                      duration: duration))
    }

    private func seekOutput(to seconds: Double) {
        let clamped = max(0, min(seconds, max(0, outputDuration)))
        currentTime = clamped
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero)
    }

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    /// The playhead is already on the FINISHED video's clock, and so is the
    /// composition the player holds: the trim is baked into it. So the only
    /// thing play has to catch is a playhead sitting at the very end, which
    /// would otherwise play nothing.
    func play() {
        if outputDuration > 0, currentTime >= outputDuration - 0.05 {
            seekOutput(to: 0)
        }
        player.play()
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    /// Takes a moment of the RECORDING. A moment that was cut out lands on
    /// the nearest one that still exists, so the playhead can never sit in a
    /// place the video does not have.
    func seek(to seconds: Double) {
        let clock = RecorderTimeline.TimeMap(
            trim: document.trim(duration: duration),
            cuts: RecorderTimeline.normalized(cuts: document.cuts, duration: duration))
        if let offset = clock.seekOffset(for: seconds) { seekOutput(to: offset) }
    }

    // MARK: - Editing

    func setTrimStart(_ seconds: Double) {
        var next = document
        next.trimStart = seconds
        next.trimEnd = document.trimEnd == 0 ? duration : document.trimEnd
        document = next.sanitized(duration: duration)
        seek(to: trim.start)
    }

    func setTrimEnd(_ seconds: Double) {
        var next = document
        next.trimEnd = seconds
        document = next.sanitized(duration: duration)
        seek(to: max(trim.start, trim.end - 0.05))
    }

    func toggleSound() {
        toggleAudio(.system)
    }

    func toggleAudio(_ source: RecorderAudioSource) {
        var next = document
        switch source {
        case .system: next.keepsSystemAudio.toggle()
        case .microphone: next.keepsMicrophone.toggle()
        }
        document = next
    }

    func setAudioGain(_ gain: Double, for source: RecorderAudioSource) {
        var next = document
        switch source {
        case .system: next.systemAudioGain = RecorderSupport.sanitizedAudioGain(gain)
        case .microphone: next.microphoneGain = RecorderSupport.sanitizedAudioGain(gain)
        }
        document = next
    }

    func keepsAudio(_ source: RecorderAudioSource) -> Bool {
        switch source {
        case .system: return document.keepsSystemAudio
        case .microphone: return document.keepsMicrophone
        }
    }

    func audioGain(_ source: RecorderAudioSource) -> Double {
        switch source {
        case .system: return document.systemAudioGain
        case .microphone: return document.microphoneGain
        }
    }

    func hasAudio(_ source: RecorderAudioSource) -> Bool {
        audioSources.contains(source)
    }

    private func applyAudioMix() {
        player.currentItem?.audioMix = RecorderComposition.audioMix(trackIDs: audioTrackIDs,
                                                                    document: document)
    }

    private func documentDidChange(from previous: RecorderEditDocument) {
        // Restoring history can remove a picker target even when undo is suppressed.
        func reconcileSelection() {
            if let id = selectedZoomID, zoom(id) == nil { selectedZoomID = nil }
            guard let id = selectedBlurID, !document.blurs.contains(where: { $0.id == id }) else { return }
            selectedBlurID = nil
            endPickingBlurArea()
        }

        reconcileSelection()
        guard !suppressUndo, previous != document else { return }
        undoStack.append(previous)
        redoStack.removeAll()
        persist()

        // Compound edits run only the highest-priority update.
        if previous.affectsTiming(document) { return rebuildComposition() }
        if previous.affectsAudio(document) { return applyAudioMix() }
        if previous.affectsPicture(document) { rebuildPreview() }
    }

    /// The preview is the export, one frame at a time: the same composer draws
    /// both, so what is watched here cannot disagree with what is written.
    /// Rebuilt after a beat so dragging a slider does not thrash it.
    fileprivate func rebuildPreview() {
        previewTask?.cancel()
        guard !isPickingBlurArea, !isAimingZoom, duration > 0, sourceSize.width > 0 else { return }

        // Freeze the edit now, but target the player's item after the debounce.
        previewTask = Task { @MainActor [weak self, document, pointerTrack, sourceSize,
                                         sourceFrameRate, duration] in
            do {
                try await Task.sleep(nanoseconds: 120_000_000)
                try Task.checkCancellation()
                guard let self, let item = self.player.currentItem else { return }

                let plan = RecorderComposer.makePlan(document: document, track: pointerTrack,
                                                     sourceSize: sourceSize, frameRate: sourceFrameRate,
                                                     duration: duration)
                guard let plan else {
                    item.videoComposition = nil
                    return
                }

                let asset = item.asset
                let tracks = try await asset.loadTracks(withMediaType: .video)
                try Task.checkCancellation()
                guard let video = tracks.first else { return }
                let renderer = RecorderComposer(plan: plan)
                let preview = await RecorderComposer.videoComposition(
                    track: video, asset: asset,
                    duration: CMTime(seconds: duration, preferredTimescale: 600),
                    frameRate: sourceFrameRate, composer: renderer,
                    sourceSize: sourceSize, outputSize: renderer.canvasSize)
                try Task.checkCancellation()
                item.videoComposition = preview
            } catch {
                // Cancellation or an unreadable track leaves the last preview in place.
                return
            }
        }
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(document)
        apply(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        apply(next)
    }

    private func apply(_ next: RecorderEditDocument) {
        let previous = document
        suppressUndo = true
        document = next
        suppressUndo = false
        player.isMuted = false
        persist()
        if previous.affectsTiming(next) {
            rebuildComposition()
        } else if previous.affectsAudio(next) {
            applyAudioMix()
        } else if previous.affectsPicture(next) {
            rebuildPreview()
        }
        seek(to: trim.start)
    }

    func applyLook(_ look: RecorderEditDocument.Look) {
        document = document.applying(look).restoringAutomaticZooms(
            clicks: pointerTrack.clicks,
            typingTimes: typingTimes,
            duration: duration)
    }

    func applyPreset(_ preset: RecorderEditPreset) {
        guard duration > 0, !isUpdatingPreset else { return }
        // Preserve the distinction between a legacy preset and one that
        // explicitly clears images. Neither needs to copy files.
        guard let images = preset.images, !images.isEmpty else {
            finishApplyingPreset(preset)
            return
        }

        isUpdatingPreset = true
        let store = RecorderPresetImageStore()
        Task { @MainActor [weak self, take, duration] in
            let prepared = await Task.detached(priority: .userInitiated) { () -> RecorderEditPreset? in
                guard let copies = store.restore(images, into: take, duration: duration) else { return nil }
                var local = preset
                local.images = copies
                return local
            }.value
            guard let self else { return }
            self.isUpdatingPreset = false
            if let prepared {
                self.finishApplyingPreset(prepared)
            } else {
                self.reportPresetImageFailure()
            }
        }
    }

    private func finishApplyingPreset(_ preset: RecorderEditPreset) {
        document = preset.applying(to: document)
            .restoringAutomaticZooms(clicks: pointerTrack.clicks,
                                     typingTimes: typingTimes,
                                     duration: duration)
            .sanitized(duration: duration)
        if let selectedImageID, !document.images.contains(where: { $0.id == selectedImageID }) {
            self.selectedImageID = nil
        }
    }

    func savePreset(named name: String) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isUpdatingPreset, !title.isEmpty else { return }
        isUpdatingPreset = true
        let snapshot = document
        let store = RecorderPresetImageStore()
        Task { @MainActor [weak self] in
            let captured = await Task.detached(priority: .userInitiated) {
                store.capture(snapshot.images)
            }.value
            let editor = self
            editor?.isUpdatingPreset = false
            guard let captured else {
                editor?.reportPresetImageFailure()
                return
            }

            // Transfer ownership only on a successful commit. A closed
            // editor and a failed write share the same rollback.
            if let editor {
                var preset = snapshot
                preset.images = captured
                editor.loadEditPresets()
                if editor.savePreset(named: title, document: preset) { return }
            }
            store.remove(captured)
            editor?.reportPresetImageFailure()
        }
    }

    private func savePreset(named name: String, document: RecorderEditDocument) -> Bool {
        var presets = editPresets
        if let index = presets.firstIndex(where: {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) {
            presets[index] = RecorderEditPreset(id: presets[index].id,
                                                name: name, document: document)
        } else {
            presets.append(RecorderEditPreset(name: name, document: document))
            presets = Array(presets.suffix(12))
        }
        return persistEditPresets(presets)
    }

    func removePreset(_ preset: RecorderEditPreset) {
        guard !isUpdatingPreset else { return }
        loadEditPresets()
        _ = persistEditPresets(editPresets.filter { $0.id != preset.id })
    }

    private func loadEditPresets() {
        guard let data = UserDefaults.standard.data(forKey: DefaultsKey.recorderEditorPresets),
              let presets = try? JSONDecoder().decode([RecorderEditPreset].self, from: data)
        else { return }
        editPresets = Array(presets.suffix(12))
    }

    private func persistEditPresets(_ presets: [RecorderEditPreset]) -> Bool {
        guard let data = try? JSONEncoder().encode(presets) else { return false }
        UserDefaults.standard.set(data, forKey: DefaultsKey.recorderEditorPresets)

        // Files can be shared by several presets. Compare paths against the
        // committed snapshot, preserving the old order for cleanup.
        let retained = Set(presets.lazy.flatMap { $0.images ?? [] }.map(\.path))
        let retired = editPresets.reduce(into: [RecorderImageOverlay]()) { result, preset in
            for image in preset.images ?? [] where !retained.contains(image.path) {
                result.append(image)
            }
        }
        editPresets = presets
        DispatchQueue.global(qos: .utility).async {
            RecorderPresetImageStore().remove(retired)
        }
        return true
    }

    private func reportPresetImageFailure() {
        QuickToolHUD.show(icon: "photo",
                         message: FeatureStrings.recorder(L10n.shared.language).imageImportFailed)
    }

    /// The edit lives next to the master, so reopening a recording finds it
    /// exactly as it was left.
    fileprivate func persist() {
        guard let data = document.encoded() else { return }
        try? data.write(to: take.editURL, options: .atomic)
    }

    /// The size the current preset will write, for THIS recording.
    var exportSize: CGSize {
        guard sourceSize.width > 0 else { return .zero }
        return exportSize(for: document.resolvedExportFormat, canvas: exportCanvasSize)
    }

    var exportCanvasSize: CGSize {
        guard sourceSize.width > 0 else { return .zero }
        let style = document.resolvedBackdrop
        let padding = style.kind == .none ? 0 : style.padding * 0.18
        let canvas = RecorderSupport.canvasSize(source: sourceSize,
                                                padding: padding,
                                                aspect: document.resolvedAspect,
                                                cropsToAspect: style.kind == .none)
        return canvas
    }

    func exportSize(for format: RecorderSupport.ExportFormat, canvas: CGSize) -> CGSize {
        if format == .gif {
            return RecorderSupport.gifOutputSize(source: canvas,
                                                  scalePercent: document.resolvedGIFScalePercent)
        }
        return RecorderSupport.outputSize(source: canvas, quality: document.resolvedQuality)
    }

    func setExportFormat(_ format: RecorderSupport.ExportFormat) {
        guard !isExporting else { return }
        var next = document
        next.exportFormat = format.rawValue
        document = next
    }

    func setGIFScalePercent(_ percent: Int) {
        guard !isExporting else { return }
        var next = document
        next.gifScalePercent = min(100, max(1, percent))
        document = next
    }

    func setGIFFrameRate(_ rate: Int) {
        guard !isExporting else { return }
        var next = document
        next.gifFrameRate = RecorderSupport.sanitizedGIFFrameRate(rate)
        document = next
    }

    func beginClipboardPublication() -> RecorderClipboardPublication {
        let publication = RecorderClipboardPublication()
        clipboardPublication = publication
        isExporting = true
        return publication
    }

    /// Only the current, uncancelled publication owns the editor's busy state.
    func completeClipboardPublication(_ publication: RecorderClipboardPublication) -> Bool {
        guard clipboardPublication === publication, !publication.isCancelled else { return false }
        clipboardPublication = nil
        isExporting = false
        return true
    }

    // MARK: - Cutting

    /// The stretch of the recording picked out on the filmstrip, waiting to be
    /// removed. In the recording's own time, like everything else.
    @Published var cutSelection: ClosedRange<Double>?

    func setCutSelection(_ range: ClosedRange<Double>?) {
        guard let range else {
            cutSelection = nil
            return
        }
        let lower = max(0, min(range.lowerBound, duration))
        let upper = max(0, min(range.upperBound, duration))
        guard upper - lower >= RecorderTimeline.minimumCut else {
            cutSelection = nil
            return
        }
        cutSelection = lower...upper
    }

    private var pendingCut: (seam: Double, cuts: [RecorderTimeline.Cut])? {
        guard let range = cutSelection else { return nil }
        let cut = RecorderTimeline.Cut(start: range.lowerBound, end: range.upperBound)
        let edits = RecorderTimeline.normalized(cuts: document.cuts + [cut], duration: duration)
        let clock = RecorderTimeline.TimeMap(trim: document.trim(duration: duration), cuts: edits)
        guard clock.duration >= RecorderTimeline.minimumSegment else { return nil }
        return (cut.start, edits)
    }

    var canCutSelection: Bool { pendingCut != nil }

    func cutSelectedRange() {
        guard let edit = pendingCut else { return }
        revise { $0.cuts = edit.cuts }
        cutSelection = nil
        commitZoomEdit()
        rebuildComposition()
        seek(to: edit.seam)
    }

    /// Puts back the cut a seam belongs to, for whoever cut one piece too many.
    func restoreCut(at time: Double) {
        guard let index = document.cuts.firstIndex(where: {
            time >= $0.start - 0.15 && time <= $0.end + 0.15
        }) else { return }
        revise { $0.cuts.remove(at: index) }
        commitZoomEdit()
        rebuildComposition()
    }

    // MARK: - Zooms

    @Published var selectedZoomID: UUID? {
        didSet { if selectedZoomID != oldValue { endAiming() } }
    }
    /// A drag is one edit, not one per mouse-moved: the document changes
    /// freely while the finger is down and the whole thing lands on the undo
    /// stack once, when it is let go.
    private var interactionSnapshot: RecorderEditDocument?
    /// What a new zoom inherits, so the second one matches the first without
    /// anybody setting anything.
    private var lastZoomAmount: Double?

    var selectedZoom: RecorderTimeline.ZoomSegment? {
        guard let selectedZoomID else { return nil }
        return zoom(selectedZoomID)
    }

    var canCreateAutomaticZooms: Bool {
        !RecorderTimeline.generatedSegments(
            clicks: pointerTrack.clicks,
            typingTimes: typingTimes,
            duration: duration,
            amount: document.zoomAmount).isEmpty
    }

    func setAutomaticZoomEnabled(_ enabled: Bool) {
        var next = document
        next.zoomEnabled = enabled
        if enabled {
            next = next.restoringAutomaticZooms(clicks: pointerTrack.clicks,
                                                typingTimes: typingTimes,
                                                duration: duration)
        }
        document = next
    }

    func setTypingZoomEnabled(_ enabled: Bool) {
        var next = document
        next.zoomsOnTyping = enabled
        next.zoomSegments = RecorderTimeline.generatedSegments(
            clicks: pointerTrack.clicks,
            typingTimes: enabled ? typingTrack.times : [],
            duration: duration,
            amount: RecorderSupport.sanitizedZoomAmount(next.zoomAmount))
        next.zoomEnabled = true
        next.zoomsGenerated = true
        document = next
    }

    func zoom(_ id: UUID) -> RecorderTimeline.ZoomSegment? {
        document.zoomSegments.first { $0.id == id }
    }

    func selectZoom(_ id: UUID?) {
        selectedZoomID = id
    }

    /// The first set of zooms a recording gets, from its own clicks. Done once
    /// and remembered as done, so reopening never writes over hand edits,
    /// including the edit of having deleted them all.
    private func generateZoomsIfNeeded() {
        guard !document.zoomsGenerated, duration > 0 else { return }
        var next = document.restoringAutomaticZooms(clicks: pointerTrack.clicks,
                                                    typingTimes: typingTimes,
                                                    duration: duration)
        next.zoomsGenerated = true
        suppressUndo = true
        document = next
        suppressUndo = false
        persist()
    }

    func addZoom(at time: Double) {
        guard duration > 0,
              let slot = RecorderTimeline.slotForNewSegment(at: time,
                                                            existing: document.zoomSegments,
                                                            duration: duration)
        else { return }
        let zoom = RecorderTimeline.ZoomSegment(
            start: slot.start, end: slot.end,
            amount: lastZoomAmount ?? RecorderSupport.sanitizedZoomAmount(document.zoomAmount))
        revise {
            $0.zoomSegments.append(zoom)
            $0.zoomEnabled = true
            $0.zoomsGenerated = true
        }
        selectLaneItem(.zoom, id: zoom.id)
        commitZoomEdit()
    }

    func moveZoom(_ id: UUID, to start: Double) {
        guard let segment = zoom(id) else { return }
        let result = RecorderTimeline.moved(segment, to: start, among: document.zoomSegments,
                                             duration: duration)
        edit(\.zoomSegments, id: id) { $0 = result }
    }

    func resizeZoom(_ id: UUID, edge: RecorderTimeline.Edge, to time: Double) {
        guard let segment = zoom(id) else { return }
        let result = RecorderTimeline.resized(segment, edge: edge, to: time,
                                               among: document.zoomSegments, duration: duration)
        edit(\.zoomSegments, id: id) { $0 = result }
    }

    func setSelectedZoomAmount(_ amount: Double) {
        guard let id = selectedZoomID else { return }
        let level = RecorderSupport.sanitizedZoomAmount(amount)
        lastZoomAmount = level
        edit(\.zoomSegments, id: id) { $0.amount = level }
    }

    /// Where a hand-aimed zoom looks. Nil puts it back on following the
    /// pointer, which is what an automatic one does.
    func setSelectedZoomFocus(_ focus: CGPoint?) {
        guard let id = selectedZoomID else { return }
        defer { if focus == nil { endAiming() } }
        beginInteraction()
        var next = document
        let x = focus.map { min(1, max(0, Double($0.x))) }
        let y = focus.map { min(1, max(0, Double($0.y))) }
        for index in next.zoomSegments.indices where next.zoomSegments[index].id == id {
            next.zoomSegments[index].focusX = x
            next.zoomSegments[index].focusY = y
        }
        applyDuringInteraction(next)
        commitZoomEdit()
    }

    func removeSelectedZoom() {
        guard let id = selectedZoomID else { return }
        revise { $0.zoomSegments.removeAll { $0.id == id } }
        selectedZoomID = nil
        commitZoomEdit()
    }

    /// Puts every zoom back the way the clicks would have made them, for
    /// whoever edited themselves into a corner.
    func regenerateZooms() {
        guard duration > 0 else { return }
        beginInteraction()
        var next = document
        next.zoomSegments = RecorderTimeline.generatedSegments(
            clicks: pointerTrack.clicks,
            typingTimes: typingTimes,
            duration: duration,
            amount: RecorderSupport.sanitizedZoomAmount(document.zoomAmount))
        next.zoomEnabled = true
        next.zoomsGenerated = true
        applyDuringInteraction(next)
        selectedZoomID = nil
        commitZoomEdit()
    }

    /// True while the next click on the picture sets where the selected zoom
    /// looks, instead of playing or pausing.
    @Published private(set) var isAimingZoom = false

    func beginAiming() {
        guard selectedZoomID != nil else { return }
        pause()
        endPickingBlurArea()
        previewTask?.cancel()
        player.currentItem?.videoComposition = nil
        isAimingZoom = true
    }

    func endAiming() {
        guard isAimingZoom else { return }
        isAimingZoom = false
        rebuildPreview()
    }

    /// A click on the stage, turned into a spot in the recorded area's own
    /// 0...1 space so a later change of shape or quality cannot invalidate it.
    func aim(at location: CGPoint, in viewSize: CGSize) {
        defer { endAiming() }
        guard let point = RecorderSupport.unitPoint(at: location,
                                                    in: viewSize,
                                                    sourceSize: sourceSize),
              point.x >= 0, point.x <= 1, point.y >= 0, point.y <= 1
        else { return }
        setSelectedZoomFocus(point)
    }

    private func beginInteraction() {
        guard interactionSnapshot == nil else { return }
        interactionSnapshot = document
    }

    private func applyDuringInteraction(_ next: RecorderEditDocument) {
        suppressUndo = true
        document = next
        suppressUndo = false
    }

    /// End of a drag: one undo entry for the whole thing, one save, one
    /// rebuild of the preview.
    func commitZoomEdit() {
        guard let snapshot = interactionSnapshot else { return }
        interactionSnapshot = nil
        guard snapshot != document else { return }
        undoStack.append(snapshot)
        redoStack.removeAll()
        persist()
        rebuildPreview()
    }

    // MARK: - Lanes

    /// Every lane speaks the same language to the view, so there is one set of
    /// gestures to learn and one implementation to keep right.
    @Published var selectedTextID: UUID?
    @Published var selectedImageID: UUID?
    @Published var selectedBlurID: UUID?

    var selectedText: RecorderTextOverlay? {
        guard let selectedTextID else { return nil }
        return document.texts.first { $0.id == selectedTextID }
    }

    var selectedImage: RecorderImageOverlay? {
        guard let selectedImageID else { return nil }
        return document.images.first { $0.id == selectedImageID }
    }

    var selectedBlur: RecorderBlurRegion? {
        guard let selectedBlurID else { return nil }
        return document.blurs.first { $0.id == selectedBlurID }
    }

    // Publish one document per gesture update. A snapshot survives until
    // commit, even when several updates land on the same block.
    private func revise(_ change: (inout RecorderEditDocument) -> Void) {
        beginInteraction()
        var draft = document
        change(&draft)
        applyDuringInteraction(draft)
    }

    private func edit<Item: Identifiable>(_ lane: WritableKeyPath<RecorderEditDocument, [Item]>,
                                          id: UUID, _ change: (inout Item) -> Void) where Item.ID == UUID {
        revise { draft in
            // A reopened document may contain duplicate IDs. Update them all.
            for index in draft[keyPath: lane].indices where draft[keyPath: lane][index].id == id {
                change(&draft[keyPath: lane][index])
            }
        }
    }

    private func insert<Block: RecorderTimelineBlock>(_ lane: WritableKeyPath<RecorderEditDocument, [Block]>,
                                                       kind: RecorderZoomLane.Kind, at time: Double,
                                                       make: (Double) -> Block) {
        let latest = max(0, duration - RecorderTimeline.minimumSegment)
        let block = make(max(0, min(time, latest)))
        revise { $0[keyPath: lane].append(block) }
        selectLaneItem(kind, id: block.id)
        commitZoomEdit()
    }

    func laneItems(_ kind: RecorderZoomLane.Kind) -> [RecorderZoomLane.Item] {
        func items<Block: RecorderTimelineBlock>(_ blocks: [Block], glyph: String,
                                                 label: (Block) -> String) -> [RecorderZoomLane.Item] {
            blocks.map { .init(id: $0.id, start: $0.start, end: $0.end, label: label($0), glyph: glyph) }
        }
        switch kind {
        case .zoom:
            return document.zoomSegments.map {
                let amount = String(format: "%.1f×", locale: MetricFormat.locale, $0.amount)
                return .init(id: $0.id, start: $0.start, end: $0.end, label: amount,
                             glyph: $0.followsPointer ? "\u{2197}" : "\u{25C9}")
            }
        case .text:
            return items(document.texts, glyph: "T") { String($0.text.prefix(18)) }
        case .image:
            return items(document.images, glyph: "\u{25A3}") {
                String(URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent.prefix(18))
            }
        case .blur:
            let label = FeatureStrings.recorder(L10n.shared.language).blurLaneLabel
            return items(document.blurs, glyph: "\u{25A6}") { _ in label }
        }
    }

    func laneSelection(_ kind: RecorderZoomLane.Kind) -> UUID? {
        switch kind {
        case .zoom: return selectedZoomID
        case .text: return selectedTextID
        case .image: return selectedImageID
        case .blur: return selectedBlurID
        }
    }

    func selectLaneItem(_ kind: RecorderZoomLane.Kind, id: UUID?) {
        func set(_ lane: RecorderZoomLane.Kind, to value: UUID?) {
            switch lane {
            case .zoom: selectedZoomID = value
            case .text: selectedTextID = value
            case .image: selectedImageID = value
            case .blur: selectedBlurID = value
            }
        }

        // Publish the target first. Clearing a single lane leaves the cut
        // and other lanes alone, while a new selection is exclusive.
        set(kind, to: id)
        if id != nil {
            cutSelection = nil
            for lane in [RecorderZoomLane.Kind.zoom, .text, .image, .blur] where lane != kind {
                set(lane, to: nil)
            }
        }
        if selectedBlurID == nil { endPickingBlurArea() }
    }

    func addLaneItem(_ kind: RecorderZoomLane.Kind, at time: Double) {
        switch kind {
        case .zoom: addZoom(at: time)
        case .text: addText(at: time)
        case .image: addImage(at: time)
        case .blur: addBlur(at: time)
        }
    }

    func moveLaneItem(_ kind: RecorderZoomLane.Kind, id: UUID, to start: Double) {
        switch kind {
        case .zoom: moveZoom(id, to: start)
        case .text: moveBlock(\.texts, id: id, to: start)
        case .image: moveBlock(\.images, id: id, to: start)
        case .blur: moveBlock(\.blurs, id: id, to: start)
        }
    }

    /// A block keeps its length wherever it is dropped, and never hangs off
    /// the end of the recording.
    private func moveBlock<Block: RecorderTimelineBlock & Identifiable>(
        _ blocks: WritableKeyPath<RecorderEditDocument, [Block]>,
        id: UUID,
        to start: Double) where Block.ID == UUID {
        guard let block = document[keyPath: blocks].first(where: { $0.id == id }) else { return }
        let span = block.duration
        let origin = max(0, min(start, duration - span))
        edit(blocks, id: id) {
            $0.start = origin
            $0.end = origin + span
        }
    }

    func resizeLaneItem(_ kind: RecorderZoomLane.Kind,
                        id: UUID,
                        edge: RecorderTimeline.Edge,
                        to time: Double) {
        switch kind {
        case .zoom: resizeZoom(id, edge: edge, to: time)
        case .text: resizeBlock(\.texts, id: id, edge: edge, to: time)
        case .image: resizeBlock(\.images, id: id, edge: edge, to: time)
        case .blur: resizeBlock(\.blurs, id: id, edge: edge, to: time)
        }
    }

    /// Either end can be dragged past the other only until the block would
    /// stop being a block, which is what keeps a lane grabbable.
    private func resizeBlock<Block: RecorderTimelineBlock & Identifiable>(
        _ blocks: WritableKeyPath<RecorderEditDocument, [Block]>,
        id: UUID,
        edge: RecorderTimeline.Edge,
        to time: Double) where Block.ID == UUID {
        guard let block = document[keyPath: blocks].first(where: { $0.id == id }) else { return }
        let minimum = RecorderTimeline.minimumSegment
        edit(blocks, id: id) { item in
            switch edge {
            case .start: item.start = max(0, min(time, block.end - minimum))
            case .end: item.end = min(duration, max(time, block.start + minimum))
            }
        }
    }

    func removeSelectedLaneItem(_ kind: RecorderZoomLane.Kind) {
        switch kind {
        case .zoom: removeSelectedZoom()
        case .text: removeSelectedText()
        case .image: removeSelectedImage()
        case .blur: removeSelectedBlur()
        }
    }

    // MARK: - Text

    func addText(at time: Double) {
        guard duration > 0 else { return }
        insert(\.texts, kind: .text, at: time) { start in
            RecorderTextOverlay(text: FeatureStrings.recorder(L10n.shared.language).textPlaceholder,
                                start: start, end: min(duration, start + RecorderTextOverlay.defaultLength))
        }
    }

    func updateSelectedText(_ change: (inout RecorderTextOverlay) -> Void) {
        guard let id = selectedTextID else { return }
        edit(\.texts, id: id, change)
    }

    func removeSelectedText() {
        guard let id = selectedTextID else { return }
        revise { $0.texts.removeAll { $0.id == id } }
        selectedTextID = nil
        commitZoomEdit()
    }

    // MARK: - Image

    /// A picture is picked straight away: an empty block on a lane would say
    /// nothing, and choosing the file is the first thing anyone does anyway.
    ///
    /// It runs to the end of the recording the way a blur does, because a mark
    /// of your own is normally meant to stay on the whole video.
    func addImage(at time: Double) {
        guard duration > 0, let url = Self.chooseImage() else { return }
        let take = take
        Task { @MainActor [weak self] in
            let imported = await Task.detached(priority: .userInitiated) {
                RecorderTakeStore.shared.importImage(at: url, into: take)
            }.value
            guard let self else {
                if let imported {
                    try? FileManager.default.removeItem(at: imported.deletingLastPathComponent())
                }
                return
            }
            guard let imported else {
                QuickToolHUD.show(icon: "photo",
                                 message: FeatureStrings.recorder(L10n.shared.language).imageImportFailed)
                return
            }
            self.insert(\.images, kind: .image, at: time) { start in
                RecorderImageOverlay(path: imported.path, start: start, end: self.duration)
            }
        }
    }

    /// Only a file the person picked themselves, and only one the system can
    /// copy into the recording. Decoding happens with the import off the UI thread.
    private static func chooseImage() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url
        else { return nil }
        return url
    }

    func updateSelectedImage(_ change: (inout RecorderImageOverlay) -> Void) {
        guard let id = selectedImageID else { return }
        edit(\.images, id: id, change)
    }

    func removeSelectedImage() {
        guard let id = selectedImageID else { return }
        revise { $0.images.removeAll { $0.id == id } }
        selectedImageID = nil
        commitZoomEdit()
    }

    // MARK: - Blur

    /// True while a drag on the picture draws the selected blur's area,
    /// instead of playing or pausing.
    @Published var isPickingBlurArea = false

    /// A new blur runs to the end of the recording: a name on screen at this
    /// moment is usually still there later, and a hidden thing that comes
    /// back is worse than a blur that stayed a beat too long.
    func addBlur(at time: Double) {
        guard duration > 0 else { return }
        insert(\.blurs, kind: .blur, at: time) { start in
            RecorderBlurRegion(start: start, end: duration)
        }
        beginPickingBlurArea()
    }

    /// Drawing the area happens over the recording as it was captured: no
    /// zoom, no background, nothing between the drag and the pixels it is
    /// meant to cover.
    func beginPickingBlurArea() {
        guard selectedBlurID != nil else { return }
        pause()
        endAiming()
        previewTask?.cancel()
        player.currentItem?.videoComposition = nil
        isPickingBlurArea = true
    }

    func endPickingBlurArea() {
        guard isPickingBlurArea else { return }
        isPickingBlurArea = false
        rebuildPreview()
    }

    /// The two corners of a drag on the stage, turned into the recorded
    /// picture's own space. A drag that leaves the picture is clamped to its
    /// edge; one too small to be an area leaves the blur where it was.
    func pickBlurArea(from first: CGPoint, to second: CGPoint, in viewSize: CGSize) {
        defer { endPickingBlurArea() }
        func project(_ point: CGPoint) -> CGPoint? {
            RecorderSupport.unitPoint(at: point, in: viewSize, sourceSize: sourceSize)
        }
        guard let id = selectedBlurID, let start = project(first), let end = project(second),
              let rect = RecorderBlurRegion.normalizedRect(from: start, to: end) else { return }

        edit(\.blurs, id: id) { item in
            item = RecorderBlurRegion(id: item.id, start: item.start, end: item.end, rect: rect,
                                      strength: item.strength)
        }
        commitZoomEdit()
    }

    func setSelectedBlurStrength(_ strength: Int) {
        guard let id = selectedBlurID else { return }
        let level = ScreenshotSupport.BlurStrength.sanitized(strength)
        guard document.blurs.first(where: { $0.id == id })?.strength != level else { return }
        edit(\.blurs, id: id) { $0.strength = level }
    }

    func removeSelectedBlur() {
        guard let id = selectedBlurID else { return }
        isPickingBlurArea = false
        revise { $0.blurs.removeAll { $0.id == id } }
        selectedBlurID = nil
        commitZoomEdit()
    }

    // MARK: - Background

    /// The saved looks are the SAME list the screenshot tool keeps, so a
    /// background built once is available in both places.
    @Published private(set) var backdropPresets: [ScreenshotSupport.BackdropStyle] = []

    var backdropStyle: ScreenshotSupport.BackdropStyle {
        get { document.resolvedBackdrop }
        set {
            var next = document
            let sanitized = newValue.sanitized()
            next.backdrop = sanitized.kind == .none ? "" : sanitized.encoded()
            document = next
        }
    }

    var showsBackdrop: Bool { document.resolvedBackdrop.kind != .none }

    func loadBackdropPresets() {
        backdropPresets = ScreenshotSupport.decodedBackdropPresets(
            UserDefaults.standard.string(forKey: DefaultsKey.screenshotBackdropPresets))
    }

    func saveCurrentBackdropAsPreset() {
        let style = backdropStyle.sanitized()
        guard style.kind != .none, style.kind != .preset else { return }
        var snapshot = style
        // A saved look is the look, not this recording's sliders.
        snapshot.padding = 0.5
        snapshot.cornerRadius = 0.1
        snapshot.blur = 0
        guard !backdropPresets.contains(where: {
            var candidate = $0
            candidate.padding = 0.5
            candidate.cornerRadius = 0.1
            candidate.blur = 0
            return candidate == snapshot
        }) else { return }
        backdropPresets = Array((backdropPresets + [snapshot])
            .suffix(ScreenshotSupport.backdropPresetLimit))
        persistPresets()
    }

    func removeBackdropPreset(at index: Int) {
        guard backdropPresets.indices.contains(index) else { return }
        backdropPresets.remove(at: index)
        persistPresets()
    }

    private func persistPresets() {
        UserDefaults.standard.set(ScreenshotSupport.encodedBackdropPresets(backdropPresets),
                                  forKey: DefaultsKey.screenshotBackdropPresets)
    }

    // MARK: - Export

    private var exporter: RecorderExporter?
    private var clipboardPublication: RecorderClipboardPublication?
    private var shareTask: Task<Void, Never>?

    func export(_ output: RecorderExporter.Output,
                to destination: URL,
                rememberDestination: Bool = true,
                completion: @escaping (RecorderExporter.Failure?) -> Void) {
        guard !isExporting else { return }
        pause()
        isExporting = true
        exportProgress = 0
        exportPhase = .saving
        let worker = RecorderExporter()
        exporter = worker

        Task { @MainActor [weak self, document, take] in
            let failure = await worker.export(take: take, document: document,
                                              output: output, to: destination) { [weak self] value in
                DispatchQueue.main.async { [weak self] in self?.exportProgress = value }
            }
            guard let self else { return }
            self.finishExport(savedURL: failure == nil && rememberDestination ? destination : nil)
            completion(failure)
        }
    }

    // The completion can immediately start another export or claim the clipboard.
    private func finishExport(savedURL: URL?) {
        isExporting = false
        exporter = nil
        if let savedURL { lastExportedURL = savedURL }
    }

    func share(_ duration: RecordingShareDuration,
               completion: @escaping (Result<RecordingShareRecord, ShareFailure>) -> Void) {
        guard !isExporting else { return }
        pause()
        isExporting = true
        exportProgress = 0
        exportPhase = .compressing
        let worker = RecorderExporter()
        exporter = worker

        shareTask = Task { @MainActor [weak self, take, document] in
            let (artifact, failure) = await worker.exportForSharing(take: take, document: document) {
                [weak self] progress in
                DispatchQueue.main.async { [weak self] in self?.exportProgress = progress }
            }
            guard let self else {
                artifact?.discard()
                return
            }

            // Resolve the exporter response before transferring ownership to the uploader.
            let outcome: Result<RecordingShareRecord, ShareFailure>
            switch (failure, artifact) {
            case (.cancelled?, _):
                outcome = .failure(.cancelled)
            case (.tooLargeForSharing?, _):
                outcome = .failure(.tooLarge)
            case (.some, _), (nil, nil):
                outcome = .failure(.failed)
            case (nil, let file?) where Task.isCancelled:
                file.discard()
                outcome = .failure(.cancelled)
            case (nil, let file?):
                self.exportPhase = .uploading
                self.exportProgress = 1
                do {
                    let link = try await RecordingShareService.shared.createLink(artifact: file,
                                                                                duration: duration)
                    outcome = .success(link)
                } catch {
                    outcome = .failure(Task.isCancelled ? .cancelled : .failed)
                }
            }
            self.finishSharing()
            completion(outcome)
        }
    }

    private func finishSharing() {
        isExporting = false
        exporter = nil
        shareTask = nil
    }

    func cancelExport() {
        if let publication = clipboardPublication {
            publication.cancel()
            clipboardPublication = nil
            isExporting = false
        }
        exporter?.cancel()
        shareTask?.cancel()
    }
}

/// Owns the editor window. Same shape as the screenshot editor so the two
/// read as the same product: one dark surface, a band of actions at the top,
/// and the work in the middle.
final class RecorderEditorController: NSObject, NSWindowDelegate {
    private let model: RecorderEditorModel
    private var window: NSWindow?
    private var keyMonitor: Any?
    /// True once at least one file has been written from this recording. A
    /// recording that produced something can be closed without a question; one
    /// that produced nothing asks first, because closing throws it away.
    private var exported = false
    private var confirmedClose = false

    /// The recording this window owns, so the sweep can tell a folder somebody
    /// is still working in from one a crash left behind.
    var takeID: UUID { model.take.id }

    private var strings: RecorderFeatureStrings {
        FeatureStrings.recorder(L10n.shared.language)
    }

    private var shareStrings: RecorderShareStrings {
        FeatureStrings.recorderShare(L10n.shared.language)
    }

    init(take: RecorderTakeStore.Take) {
        model = RecorderEditorModel(take: take)
        super.init()
    }

    func show() {
        let content = RecorderEditorView(model: model, controller: self)
        let host = NSHostingController(rootView: content)
        let window = NSWindow(contentViewController: host)
        window.title = strings.editorTitle
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // Dark like every other picture editor, and like the sibling tool.
        window.appearance = NSAppearance(named: .darkAqua)
        // Dragging inside the window moves the trim handles, never the window.
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]

        let visible = NSScreen.pointerVisibleFrame.size
        let width = min(max(1060, visible.width * 0.7), visible.width - 60)
        let height = min(max(600, visible.height * 0.68), visible.height - 80)
        window.setContentSize(CGSize(width: width.rounded(), height: height.rounded()))
        window.contentMinSize = CGSize(width: 940, height: 560)
        window.center()

        self.window = window
        installKeyMonitor()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    // MARK: - Actions

    private var selectedExport: RecorderEditorExportSelection {
        RecorderEditorExportSelection(format: model.document.resolvedExportFormat)
    }

    func save() {
        guard !model.isExporting else { return }
        let selection = selectedExport
        let destination = ScreenRecorderService.saveDestination(strings: strings,
                                                                fileExtension: selection.fileExtension)
        run(selection.output, to: destination)
    }

    func copySelected() {
        copySelectedAndDelete(false)
    }

    private func copySelectedAndDelete(_ deletesRecording: Bool) {
        switch selectedExport.format {
        case .video: copyVideoAndDelete(deletesRecording)
        case .gif: copyGIFAndDelete(deletesRecording)
        }
    }

    func saveVideo() {
        let destination = ScreenRecorderService.saveDestination(strings: strings,
                                                                fileExtension: "mp4")
        run(.video, to: destination)
    }

    func saveGIF() {
        let destination = ScreenRecorderService.saveDestination(strings: strings,
                                                                fileExtension: "gif")
        run(.gif, to: destination)
    }

    func saveAs() {
        guard !model.isExporting, let window else { return }
        let selection = selectedExport
        let suggested = ScreenRecorderService.saveDestination(strings: strings,
                                                               fileExtension: selection.fileExtension)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [selection.contentType]
        panel.canCreateDirectories = true
        panel.directoryURL = suggested.deletingLastPathComponent()
        panel.nameFieldStringValue = suggested.lastPathComponent
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.run(selection.output, to: url)
        }
    }

    func chooseSaveFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            UserDefaults.standard.set(url.path, forKey: DefaultsKey.recorderSaveFolder)
        }
    }

    func copyVideo() {
        copyVideoAndDelete(false)
    }

    func copyGIF() {
        copyGIFAndDelete(false)
    }

    private func copyGIFAndDelete(_ deletesRecording: Bool) {
        guard !model.isExporting else { return }
        guard let destination = copyDestination(fileExtension: "gif") else {
            QuickToolHUD.show(icon: "record.circle", message: strings.exportFailed)
            return
        }

        let publish: (URL) -> Void = { [weak self] url in
            guard let self else { return }
            let publication = self.model.beginClipboardPublication()
            // Check cancellation both before decoding and at the point
            // where the pasteboard would be replaced.
            let allowed = { !publication.isCancelled }
            GeneralPasteboardAccess.shared.async({
                allowed() && RecorderGIFClipboard.publish(fileURL: url, shouldPublish: allowed)
            }, then: { [weak self] published in
                guard let self, self.model.completeClipboardPublication(publication) else { return }
                self.finishClipboardPublication(published, deletesRecording: deletesRecording)
            })
        }
        run(.gif, to: destination, rememberDestination: false, onSuccess: publish)
    }

    func copyAndDelete() {
        copySelectedAndDelete(true)
    }

    func share(_ duration: RecordingShareDuration,
               completion: @escaping (RecordingShareRecord) -> Void) {
        model.share(duration) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(record):
                completion(record)
            case .failure(.cancelled):
                break
            case .failure(.tooLarge):
                NSSound.beep()
                QuickToolHUD.show(icon: "link", message: self.shareStrings.tooLarge)
            case .failure(.failed):
                NSSound.beep()
                QuickToolHUD.show(icon: "link", message: self.shareStrings.failed)
            }
        }
    }

    private func copyVideoAndDelete(_ deletesRecording: Bool) {
        guard !model.isExporting else { return }
        guard let destination = copyDestination(fileExtension: "mp4") else {
            QuickToolHUD.show(icon: "record.circle", message: strings.exportFailed)
            return
        }
        run(.video, to: destination, rememberDestination: false) { [weak self] url in
            guard let self else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let published = pasteboard.writeObjects([url as NSURL])
            if published { pasteboard.declareYQUtilitiesSource() }
            self.finishClipboardPublication(published, deletesRecording: deletesRecording)
        }
    }

    private func finishClipboardPublication(_ published: Bool, deletesRecording: Bool) {
        guard published else {
            NSSound.beep()
            QuickToolHUD.show(icon: "record.circle", message: strings.exportFailed)
            return
        }
        exported = true
        QuickToolHUD.show(icon: "doc.on.doc", message: strings.copiedHUD)
        if deletesRecording {
            confirmedClose = true
            window?.close()
        }
    }

    func saveCurrentPreset() {
        guard let window else { return }
        let field = NSTextField(string: "")
        field.placeholderString = strings.presetNamePlaceholder
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        let alert = NSAlert()
        alert.messageText = strings.savePreset
        alert.accessoryView = field
        alert.addButton(withTitle: strings.saveButton)
        alert.addButton(withTitle: strings.cancelButton)
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.model.savePreset(named: field.stringValue)
        }
    }

    private func copyDestination(fileExtension: String) -> URL? {
        let files = FileManager.default
        guard let cache = files.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let identifier = Bundle.main.bundleIdentifier else { return nil }
        let folder = cache.appendingPathComponent(identifier, isDirectory: true)
            .appendingPathComponent("Copied Recordings", isDirectory: true)
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        removeExpiredCopies(in: folder, using: files)
        let proposed = ScreenshotSupport.fileName(prefix: strings.fileNamePrefix,
                                                  date: Date(), fileExtension: fileExtension)
        let available = ScreenshotSupport.uniqueFileName(proposed) {
            files.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        return folder.appendingPathComponent(available)
    }

    private func removeExpiredCopies(in folder: URL, using files: FileManager) {
        // Cleanup is best effort. A missing date never proves a file is old.
        let key = URLResourceKey.contentModificationDateKey
        guard let copies = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [key])
        else { return }
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        for copy in copies {
            guard let modified = try? copy.resourceValues(forKeys: [key]).contentModificationDate,
                  modified < cutoff else { continue }
            try? files.removeItem(at: copy)
        }
    }

    private func run(_ output: RecorderExporter.Output,
                     to destination: URL,
                     rememberDestination: Bool = true,
                     onSuccess: ((URL) -> Void)? = nil) {
        model.export(output, to: destination, rememberDestination: rememberDestination) {
            [weak self] failure in
            guard let self else { return }
            if let failure {
                guard failure != .cancelled else { return }
                NSSound.beep()
                QuickToolHUD.show(icon: "record.circle", message: self.strings.exportFailed)
                return
            }

            // A clipboard export still enters Recents, but only publication
            // can mark that recording safe to discard.
            if rememberDestination { self.exported = true }
            RecentCaptureService.shared.recordRecording(at: destination)
            guard let onSuccess else {
                let folder = destination.deletingLastPathComponent().lastPathComponent
                QuickToolHUD.show(icon: "record.circle",
                                  message: String(format: self.strings.savedHUDFormat, folder))
                return
            }
            onSuccess(destination)
        }
    }

    /// Throwing the recording away, or closing a window that never produced a
    /// file, is the same act: the recording only exists here.
    func discard() {
        askBeforeLosingTheRecording { [weak self] in
            self?.confirmedClose = true
            self?.window?.close()
        }
    }

    private func askBeforeLosingTheRecording(_ confirmed: @escaping () -> Void) {
        guard let window else { return }
        model.pause()
        let alert = NSAlert()
        alert.messageText = strings.discardTitle
        alert.informativeText = exported ? strings.discardSavedMessage : strings.discardMessage
        alert.alertStyle = .warning
        alert.addButton(withTitle: strings.discardButton)
        alert.addButton(withTitle: strings.cancelButton)
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            confirmed()
        }
    }

    // MARK: - Window

    /// A recording that was never saved asks before it disappears. One that
    /// was saved closes straight away: the file it produced is what matters,
    /// and the master behind it has no life of its own.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.isExporting {
            model.cancelExport()
        }
        guard !exported, !confirmedClose else { return true }
        askBeforeLosingTheRecording { [weak self] in
            self?.confirmedClose = true
            self?.window?.close()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        model.pause()
        model.cancelExport()
        // The recording lives exactly as long as its editor.
        RecorderTakeStore.shared.delete(model.take)
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        window = nil
        ScreenRecorderService.shared.editorDidClose(self)
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window,
                  ScreenshotSupport.editorOwnsKeyEvent(
                    eventWindowNumber: event.windowNumber,
                    editorWindowNumber: window.windowNumber,
                    editorIsKey: window.isKeyWindow)
            else { return event }
            return self.handleKey(Int(event.keyCode),
                                  flags: event.modifierFlags.intersection(.deviceIndependentFlagsMask),
                                  editing: window.firstResponder is NSTextView) ? nil : event
        }
    }

    private func handleKey(_ key: Int, flags: NSEvent.ModifierFlags, editing: Bool) -> Bool {
        guard !model.isExporting || key == kVK_Escape else { return false }
        // Save commands remain available inside a caption field.
        if key == kVK_ANSI_S {
            if flags == .command { save(); return true }
            if flags == [.command, .shift] { saveAs(); return true }
        }
        guard !editing else { return false }
        if flags == .command && key == kVK_ANSI_Z { model.undo() }
        else if flags == [.command, .shift] && key == kVK_ANSI_Z { model.redo() }
        else if flags == .command && key == kVK_ANSI_C { copySelected() }
        else if flags == [.command, .option] && key == kVK_ANSI_C { copyAndDelete() }
        else if flags.isEmpty { return handlePlainKey(key) }
        else { return false }
        return true
    }

    private func handlePlainKey(_ key: Int) -> Bool {
        func selection() -> RecorderZoomLane.Kind? {
            let order: [RecorderZoomLane.Kind] = [.zoom, .text, .image, .blur]
            return order.first { model.laneSelection($0) != nil }
        }
        switch key {
        case kVK_Space:
            model.togglePlay()
        case kVK_Delete, kVK_ForwardDelete:
            if model.cutSelection != nil { model.cutSelectedRange() }
            else if let lane = selection() { model.removeSelectedLaneItem(lane) }
            else { discard() }
        case kVK_Escape:
            if model.isExporting { model.cancelExport() }
            else if model.isAimingZoom { model.endAiming() }
            else if model.isPickingBlurArea { model.endPickingBlurArea() }
            else if let lane = selection() {
                if lane == .zoom { model.selectZoom(nil) }
                else { model.selectLaneItem(lane, id: nil) }
            } else { return false }
        default: return false
        }
        return true
    }
}

/// A single captured selection keeps a Save As sheet's extension, type and
/// encoder consistent even if the editor selection later changes.
struct RecorderEditorExportSelection {
    let format: RecorderSupport.ExportFormat

    var output: RecorderExporter.Output { format == .gif ? .gif : .video }
    var fileExtension: String { format == .gif ? "gif" : "mp4" }
    var contentType: UTType { format == .gif ? .gif : .mpeg4Movie }
}

/// Cancellation crosses from the editor's main thread to the pasteboard lane.
/// An AppKit call already in progress may finish, but cannot complete the
/// cancelled editor operation or interfere with a later export.
final class RecorderClipboardPublication: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
