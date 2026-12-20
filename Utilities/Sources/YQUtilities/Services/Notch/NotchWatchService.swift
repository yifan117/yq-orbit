// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Separate capture from cached and fresh text evaluation.

import AppKit
import Combine

/// The area a watch reads: a part of one window, followed wherever the
/// window goes, even covered or on another Space, or a fixed part of a
/// display when no window was under it.
struct NotchWatchTarget: Equatable {
    let windowID: CGWindowID?
    let displayID: CGDirectDisplayID
    /// In points from the window's top-left corner; for a display, its
    /// pixels from the display's top-left corner.
    let crop: CGRect
    let appName: String
    let processID: pid_t?
    let windowTitle: String?

    var appIcon: NSImage? {
        processID.flatMap { NSRunningApplication(processIdentifier: $0)?.icon }
    }
}

enum NotchWatchState: Equatable {
    case idle
    case watching
    /// The window is there but cannot be read now, as when it is minimized
    /// or the screen is locked. Watching continues when it can.
    case hidden
    case finished(NotchWatchOutcome)
}

/// Turns any part of any window into a live activity: reads it every second
/// or two on the Mac itself, shows the reading in the closed island and
/// speaks up once the rule the person chose is met.
final class NotchWatchService: ObservableObject {
    static let shared = NotchWatchService()

    @Published private(set) var target: NotchWatchTarget?
    @Published private(set) var state: NotchWatchState = .idle
    @Published private(set) var preview: CGImage?
    @Published private(set) var text = ""
    @Published private(set) var headline = ""
    /// The line chosen to show in the island; nil picks one automatically.
    @Published private(set) var headlineLine: Int?
    @Published private(set) var startedAt: Date?
    @Published private(set) var condition: NotchWatchCondition = NotchWatchCondition.saved()
    @Published private(set) var matchText = ""
    @Published private(set) var matchNumber: Double?
    /// Screen Recording was turned off while watching: the area stays
    /// hidden until it is allowed again.
    @Published private(set) var permissionMissing = false

    /// The page is on screen: read more often so the preview feels live.
    var pageVisible = false {
        didSet { if pageVisible, !oldValue, isActive { restartLoop() } }
    }

    var isActive: Bool { target != nil && (state == .watching || state == .hidden) }
    /// An area without text shows itself in the closed island instead.
    var showsThumbnail: Bool { headline.isEmpty && preview != nil }
    var isSelecting: Bool { selection != nil }

    private var tracker = NotchWatchTracker(condition: .changes)
    private var loop: Task<Void, Never>?
    private var generation = UUID()
    private var fingerprint: [UInt8]?
    private var signature: String?
    private var readAt: Date?
    private var regionCapture: ScreenshotCaptureEngine.RegionCapture?
    private var selection: ScreenshotSelectionController?
    /// A chosen area can still be preparing after its selector closes.
    /// Stopping or choosing again makes that preparation stale.
    private var choiceGeneration = UUID()
    private lazy var tone = NSSound(contentsOfFile: "/System/Library/Sounds/Glass.aiff", byReference: false)

    private init() {}

    func syncWithPreferences() {
        guard NotchWatchSupport.isEnabled() else { stop(); return }
        if isActive, loop == nil { restartLoop() }
    }

    // MARK: Choosing

    func chooseArea() {
        guard NotchWatchSupport.isEnabled(), selection == nil, !ScreenshotSelectionController.isSessionOnScreen else { return }
        // Asked of the system: nothing keeps the shared state current for Watch.
        guard CGPreflightScreenCaptureAccess() else {
            Permissions.shared.requestScreenRecording()
            return
        }
        let notch = NotchService.shared
        let controller = ScreenshotSelectionController(
            freeze: false, includePointer: false, showLastRegion: false, hideYQUtilitiesWindows: true,
            protectedWindowIDs: { notch.protectedWindowIDs.union(notch.captureChromeWindowIDs) },
            purpose: FeatureStrings.notchWatch(L10n.shared.language).purpose, mode: .geometry)
        let choice = UUID()
        choiceGeneration = choice
        selection = controller
        controller.begin { [weak self] outcome in
            guard let self, self.choiceGeneration == choice else { return }
            self.selection = nil
            guard case .region(let region) = outcome else { return }
            Task { @MainActor [weak self] in await self?.watch(region, choice: choice) }
        }
    }

    @MainActor
    private func watch(_ region: RecorderSupport.Region, choice: UUID) async {
        guard choiceGeneration == choice, NotchWatchSupport.isEnabled() else { return }
        let notch = NotchService.shared
        let protected = notch.protectedWindowIDs.union(notch.captureChromeWindowIDs)
        let picked: (id: CGWindowID, crop: CGRect)?
        if let windowID = region.windowID, let bounds = Self.windowInfo(windowID)?.bounds {
            picked = (windowID, CGRect(origin: .zero, size: bounds.size))
        } else {
            // The area in the window server's top-left coordinates, as the
            // window list gives each window's frame.
            let mainHeight = NSScreen.screens.first?.frame.height ?? 0
            let area = CGRect(x: region.anchorRect.minX, y: mainHeight - region.anchorRect.maxY,
                              width: region.anchorRect.width, height: region.anchorRect.height)
            let windows = ScreenshotCaptureEngine.pickableWindows(hideYQUtilitiesWindows: true,
                                                                  protectedWindowIDs: protected)
            picked = NotchWatchSupport.windowCrop(for: area, windows: windows)
        }
        let target: NotchWatchTarget
        if let picked, let info = Self.windowInfo(picked.id) {
            regionCapture = nil
            target = NotchWatchTarget(windowID: picked.id, displayID: region.displayID, crop: picked.crop,
                                      appName: info.appName, processID: info.processID, windowTitle: info.title)
        } else {
            // Nothing but the desktop or the menu bar under it: read that
            // part of the display as it is.
            // Beside the camera the island would read itself opening and
            // closing as a change, so it stays out whatever captures show.
            guard let capture = await ScreenshotCaptureEngine.prepareDisplayRegion(
                displayID: region.displayID, pixelRect: region.pixelRect, includePointer: false,
                hideYQUtilitiesWindows: true, protectedWindowIDs: protected, keepsIslandOut: true) else { return }
            guard choiceGeneration == choice, NotchWatchSupport.isEnabled() else { return }
            regionCapture = capture
            target = NotchWatchTarget(windowID: nil, displayID: region.displayID, crop: region.pixelRect,
                                      appName: FeatureStrings.notchWatch(L10n.shared.language).title,
                                      processID: nil, windowTitle: nil)
        }
        // Another area has other lines: its reading starts automatic again.
        headlineLine = nil
        begin(target)
        notch.open(.watch, feedback: false)
    }

    // MARK: Watching

    func watchAgain() {
        guard let target, NotchWatchSupport.isEnabled() else { return }
        if let windowID = target.windowID, Self.windowInfo(windowID) == nil { return }
        begin(target)
    }

    var canWatchAgain: Bool {
        guard let target, case .finished = state else { return false }
        return target.windowID.map { Self.windowInfo($0) != nil } ?? (regionCapture != nil)
    }

    func stop() {
        choiceGeneration = UUID()
        let choosing = selection
        selection = nil
        choosing?.cancel()
        cancelLoop()
        target = nil
        state = .idle
        preview = nil
        text = ""
        headline = ""
        startedAt = nil
        headlineLine = nil
        regionCapture = nil
        fingerprint = nil
        signature = nil
        readAt = nil
        permissionMissing = false
    }

    func setHeadlineLine(_ line: Int?) {
        guard line != headlineLine else { return }
        headlineLine = line
        headline = NotchWatchSupport.headline(from: text, line: line)
    }

    func setCondition(_ condition: NotchWatchCondition) {
        guard condition != self.condition else { return }
        self.condition = condition
        UserDefaults.standard.set(condition.rawValue, forKey: DefaultsKey.notchWatchCondition)
        resetTracker()
    }

    /// Typed words and numbers apply once confirmed, so a half-typed "1" on
    /// the way to 100 cannot end the watch early.
    func setMatchText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != matchText else { return }
        matchText = trimmed
        if condition == .contains { resetTracker() }
    }

    /// Read as the page writes numbers, so 1.000 is a thousand where a
    /// comma starts the decimals.
    func setMatchNumber(_ text: String) {
        let value = NotchWatchSupport.typedNumber(text, locale: L10n.shared.language.formattingLocale())
        guard value != matchNumber else { return }
        matchNumber = value
        if condition == .reaches { resetTracker() }
    }

    private func begin(_ target: NotchWatchTarget) {
        // Another area must not show the last one's picture while it is first read.
        if target != self.target { preview = nil }
        self.target = target
        state = .watching
        startedAt = Date()
        fingerprint = nil
        signature = nil
        readAt = nil
        permissionMissing = false
        text = ""
        headline = ""
        tracker = makeTracker()
        // The alert falls back to a notification where the island cannot
        // show itself; the system asks once, and only before the first watch.
        Notifier.requestPermission()
        restartLoop()
    }

    /// A new rule starts from what the area shows now.
    private func resetTracker() {
        tracker = makeTracker()
        guard isActive, state == .watching, signature != nil else { return }
        if let outcome = tracker.observe(signature: signature, reading: text, at: Date()) { finish(outcome) }
    }

    private func makeTracker() -> NotchWatchTracker {
        NotchWatchTracker(condition: condition, text: matchText, target: matchNumber, locale: .autoupdatingCurrent)
    }

    private func restartLoop() {
        cancelLoop()
        // Cancellation already rotated the generation. Capture it once for this loop.
        loop = Task { @MainActor [weak self, generation] in
            while !Task.isCancelled, let self {
                guard let delay = await self.readAndSchedule(generation) else { return }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
    }

    @MainActor private func readAndSchedule(_ request: UUID) async -> TimeInterval? {
        guard request == generation, isActive else { return nil }
        await read()
        // The read may have stopped or replaced the watch.
        guard request == generation, isActive else { return nil }
        return pageVisible && NotchService.shared.expanded
            ? NotchWatchSupport.visibleInterval : NotchWatchSupport.backgroundInterval
    }

    private func cancelLoop() {
        loop?.cancel()
        loop = nil
        generation = UUID()
    }

    @MainActor
    private func read() async {
        guard let target else { return }
        let request = generation
        let window: (CGWindowID, WindowInfo)?
        if let windowID = target.windowID {
            guard let info = Self.windowInfo(windowID) else { finish(.closed); return }
            window = (windowID, info)
        } else {
            window = nil
        }
        // Captures paused while the permission check is slow cannot read the
        // window, which says nothing about how it looks: the last reading
        // stays until they resume (issue #1863).
        guard !WindowPreviewProvider.capturesArePaused else { return }
        // Turned off in System Settings: nothing can be read, and asking the
        // capture again would only raise the system's prompt.
        guard CGPreflightScreenCaptureAccess() else {
            if state != .hidden { state = .hidden }
            if !permissionMissing { permissionMissing = true }
            return
        }
        if permissionMissing { permissionMissing = false }
        // ScreenCaptureKit draws nothing from sleeping displays, and a call
        // left waiting there would hold every other capture's turn.
        let displaysAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        let image: CGImage?
        if let (windowID, info) = window {
            image = await capture(windowID, info: info, crop: target.crop, displaysAsleep: displaysAsleep)
        } else {
            guard !displaysAsleep else { return }
            let region = regionCapture
            image = await WindowPreviewProvider.captureViaScreenCaptureKit { await region?.image() }
        }
        guard request == generation, isActive else { return }
        guard let image else {
            // A capture refused because this very turn paused captures is no
            // sign of a hidden window either.
            if !WindowPreviewProvider.capturesArePaused, state != .hidden { state = .hidden }
            return
        }
        if state != .watching { state = .watching }
        await evaluate(image, request: request)
    }

    @MainActor
    private func capture(_ windowID: CGWindowID, info: WindowInfo, crop: CGRect, displaysAsleep: Bool) async -> CGImage? {
        // Only whole windows support a proportional crop. Try the window
        // server first, then take a separate capture turn for visible windows.
        let size = info.bounds.size
        let server = await WindowPreviewProvider.captureViaWindowServer(windowID)
        var captured = server.flatMap { Self.wholeWindow($0, size: size) }
        if captured == nil, info.onScreen, !displaysAsleep {
            let independent = await WindowPreviewProvider.captureViaScreenCaptureKit {
                await ScreenshotCaptureEngine.captureIndependentWindow(windowID, scale: 2)
            }
            captured = independent.flatMap { Self.wholeWindow($0, size: size) }
        }
        guard let full = captured else { return nil }
        let pixels = CGSize(width: full.width, height: full.height)
        guard let rect = NotchWatchSupport.pixelCrop(crop, windowSize: size, imageSize: pixels) else { return nil }
        return full.cropping(to: rect)
    }

    @MainActor
    private func evaluate(_ image: CGImage, request: UUID) async {
        let picture = await Task.detached(priority: .utility) { NotchWatchSupport.fingerprint(image) }.value
        guard request == generation, isActive else { return }
        let reusable = signature != nil && NotchWatchSupport.sameFingerprint(picture, fingerprint)
            && readAt.map { Date().timeIntervalSince($0) < NotchWatchSupport.rereadInterval } == true
        if !reusable {
            let languages = MediaSupport.recognitionLanguages(for: L10n.shared.language.rawValue)
            let (previewImage, reading) = await Task.detached(priority: .utility) { () -> (CGImage, String) in
                let area = NotchWatchSupport.standalone(image)
                let result = ScreenTextService.outcome(for: Self.scaledForRecognition(area) ?? area,
                    detectQRCodes: false, removeLineBreaks: false, fallbackLanguages: languages)
                if case let .text(value) = result { return (area, value) }
                return (area, "")
            }.value
            // A discarded OCR result must leave the last fingerprint intact.
            guard request == generation, isActive else { return }
            fingerprint = picture
            readAt = Date()
            preview = previewImage
            text = reading
            let title = NotchWatchSupport.headline(from: reading, line: headlineLine)
            if headline != title { headline = title }
            signature = NotchWatchSupport.signature(text: reading, fingerprint: picture)
        }
        if let outcome = tracker.observe(signature: signature, reading: text, at: Date()) { finish(outcome) }
    }

    private func finish(_ outcome: NotchWatchOutcome) {
        guard let target, isActive else { return }
        cancelLoop()
        state = .finished(outcome)
        let strings = FeatureStrings.notchWatch(L10n.shared.language)
        let title = strings.outcome(outcome)
        if UserDefaults.standard.bool(forKey: DefaultsKey.notchWatchSound) {
            if let tone { tone.stop(); tone.play() } else { NSSound.beep() }
        }
        let notch = NotchService.shared
        let onPage = notch.expanded && notch.selected == .watch
        let shown = onPage || notch.show(NotchNotice(event: .watch, title: title, detail: target.appName,
                                                     symbol: NotchModule.watch.symbol, mascot: outcome.mascotReaction))
        // The companion takes the news in the notice, or beside the camera
        // on the open page.
        notch.reactMascot(outcome.mascotReaction)
        // Hidden in a full-screen app or while the Mac is locked, the island
        // cannot speak up, and the person is counting on hearing about it.
        if !shown { Notifier.post(title: title, body: target.windowTitle ?? target.appName) }
    }

    // MARK: Helpers

    private static func wholeWindow(_ image: CGImage, size: CGSize) -> CGImage? {
        if let grid = SwitcherSupport.alphaGrid(of: image),
           SwitcherSupport.captureLooksTransformed(alphaGrid: grid) { return nil }
        return SwitcherSupport.captureCoversWindow(imageWidth: image.width, imageHeight: image.height,
                                                   windowSize: size) ? image : nil
    }

    private struct WindowInfo {
        let bounds: CGRect
        let appName: String
        let processID: pid_t?
        let title: String?
        let onScreen: Bool
    }

    private static func windowInfo(_ windowID: CGWindowID) -> WindowInfo? {
        guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]]
        else { return nil }
        return watchedWindow(windowID, in: rows) { NSRunningApplication(processIdentifier: $0)?.localizedName }
    }

    private static func watchedWindow(_ id: CGWindowID, in rows: [[String: Any]],
                                      applicationName: (pid_t) -> String?) -> WindowInfo? {
        // Validate the first matching record, even if a second has the same ID.
        guard let row = rows.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id }),
              let fields = row[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: fields),
              rect.width > 0, rect.height > 0 else { return nil }

        let owner = row[kCGWindowOwnerPID as String] as? pid_t
        let name = owner.flatMap(applicationName) ?? row[kCGWindowOwnerName as String] as? String ?? ""
        let title = row[kCGWindowName as String] as? String ?? ""
        return WindowInfo(bounds: rect, appName: name, processID: owner, title: title.isEmpty ? nil : title,
                          onScreen: row[kCGWindowIsOnscreen as String] as? Bool ?? false)
    }

    /// Recognition is slower on big areas and no more accurate past a few
    /// hundred pixels, so a large area is read at a smaller size.
    private static func scaledForRecognition(_ image: CGImage) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > NotchWatchSupport.maximumRecognitionSide else { return nil }
        let scale = CGFloat(NotchWatchSupport.maximumRecognitionSide) / CGFloat(longest)
        let width = max(1, Int(CGFloat(image.width) * scale))
        let height = max(1, Int(CGFloat(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
