// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Index stream leases and process stereo ring spans and resampling carry in place.

import AppKit
import AVFoundation
import AVKit
import Combine
import CoreMedia
import Foundation
import ObjectiveC

/// Bridges macOS native AirPlay output routing into YQUtilities.
///
/// Discovers and connects AirPlay devices using the system's trusted routing
/// stack (`AVOutputContext` / `AVRoutePickerView`), bypassing Core Audio HAL's
/// inability to enumerate offline AirPlay endpoints.
final class AirPlayRouteManager: NSObject, ObservableObject {
    static let shared = AirPlayRouteManager()

    /// Virtual UID used by YQUtilities to represent an AirPlay output route.
    static let airPlaySentinelUID = "yqutilities.output.airplay"

    @Published private(set) var isAvailable: Bool = false
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var activeSpeakerName: String?
    /// Main thread. Static so the panel's dismissal check can read it
    /// without creating the manager, which loads the private routing stack:
    /// a YQUtilities without the mixer must not pay for AirPlay at all.
    private(set) static var isPresentingPicker = false

    /// What the mixer's device refresh needs, readable from its HAL queue
    /// without creating the manager (which must happen on the main thread).
    private static let snapshotLock = NSLock()
    private static var snapshotIsListed = false
    private static var snapshotSpeakerName: String?
    private static var snapshotIsConnected = false

    /// True while the mixer is running and AirPlay can actually be streamed to.
    static var isListed: Bool {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return snapshotIsListed
    }

    /// True while a speaker is picked, so the AirPlay entry can carry audio.
    static var isSpeakerConnected: Bool {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return snapshotIsConnected
    }

    /// The speaker chosen in the picker, if any.
    static var currentSpeakerName: String? {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return snapshotSpeakerName
    }

    private var cachedIsConnected: Bool = false
    private var cachedSpeakerName: String?

    private var routingContext: NSObject?
    private var routingContextID: String?
    /// The backup check, scheduled only while a renderer streams to the speaker.
    private var pollTimer: Timer?
    private var contextObservers: [NSObjectProtocol] = []
    /// Called on the main thread when the connection or speaker changes.
    private var onChange: (() -> Void)?

    private typealias MsgSendClass = @convention(c) (AnyClass, Selector) -> AnyObject?
    private typealias MsgSendObj = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
    private typealias MsgSendObjReturn = @convention(c) (AnyObject, Selector) -> AnyObject?

    private let msgSendSym = dlsym(dlopen(nil, RTLD_NOW), "objc_msgSend")

    private override init() {
        dispatchPrecondition(condition: .onQueue(.main))
        super.init()
        // The private routing objects exist on older systems too, but only on
        // macOS 27 was the shared context seen to stay apart from the Mac's
        // own route and the renderer seen to reach the speaker.
        let systemSupported: Bool
        if #available(macOS 27, *) { systemSupported = true } else { systemSupported = false }
        if systemSupported {
            dlopen("/System/Library/Frameworks/AVKit.framework/AVKit", RTLD_NOW)
            dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_NOW)
            setupContext()
        }
        self.isAvailable = AirPlayAvailability.isAvailable(
            mixerSupported: systemSupported,
            hasContext: routingContext != nil,
            contextID: routingContextID,
            pickerCanBind: AVRoutePickerView.instancesRespond(to: sel_registerName("setOutputContextID:")),
            rendererCanBind: AVSampleBufferAudioRenderer.instancesRespond(to: sel_registerName("setOutputContext:")))
    }

    deinit {
        pollTimer?.invalidate()
    }

    /// Starts tracking the picked speaker while the mixer runs. Main thread.
    ///
    /// Nothing wakes up on a schedule for someone who never uses AirPlay: the
    /// context announces when its output devices change. Only while a stream
    /// is live does a slow check back that up, so a speaker that disappears
    /// without a notification still hands its apps back to the Mac.
    func activate(onChange: @escaping () -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        self.onChange = onChange
        Self.snapshotLock.lock()
        Self.snapshotIsListed = isAvailable
        Self.snapshotLock.unlock()
        guard isAvailable, let context = routingContext else { return }
        refreshActiveDevice()
        if contextObservers.isEmpty {
            contextObservers = ["AVOutputContextOutputDeviceDidChangeNotification",
                                "AVOutputContextOutputDevicesDidChangeNotification"].map { name in
                NotificationCenter.default.addObserver(forName: Notification.Name(name), object: context,
                                                       queue: .main) { [weak self] _ in
                    self?.refreshActiveDevice()
                }
            }
        }
        updateStreamCheck()
    }

    /// Stops tracking; the mixer no longer lists AirPlay. Main thread.
    func deactivate() {
        dispatchPrecondition(condition: .onQueue(.main))
        contextObservers.forEach(NotificationCenter.default.removeObserver)
        contextObservers = []
        pollTimer?.invalidate()
        pollTimer = nil
        idleCheck?.cancel()
        idleCheck = nil
        streamLock.lock()
        idleTimer.forgetSilence()
        streamLock.unlock()
        onChange = nil
        Self.snapshotLock.lock()
        Self.snapshotIsListed = false
        Self.snapshotIsConnected = false
        Self.snapshotLock.unlock()
    }

    /// Only the default shared context: the system audio context is the route
    /// of the whole Mac, which a per-app route must never move.
    private func setupContext() {
        guard let cls = NSClassFromString("AVOutputContext"), let sym = msgSendSym else { return }
        let msgClass = unsafeBitCast(sym, to: MsgSendClass.self)
        let defaultShared = sel_registerName("defaultSharedOutputContext")
        // Only when this macOS still has it: sending a class method that is
        // gone raises instead of returning nil.
        guard class_getClassMethod(cls, defaultShared) != nil,
              let context = msgClass(cls, defaultShared) as? NSObject else { return }
        routingContext = context
        routingContextID = AirPlayPrivateAPI.string(context, "ID")
    }

    /// Creates an `AVRoutePickerView` bound to the routing context, or nil
    /// when it cannot be bound: an unbound picker works on the whole Mac's
    /// audio route, so it is never handed out.
    private func makeRoutePickerView() -> AVRoutePickerView? {
        guard isAvailable, let contextID = routingContextID, let sym = msgSendSym else { return nil }
        let picker = AVRoutePickerView()
        let msgObj = unsafeBitCast(sym, to: MsgSendObj.self)
        let setCtxSel = sel_registerName("setOutputContextID:")
        guard picker.responds(to: setCtxSel) else { return nil }
        msgObj(picker, setCtxSel, contextID as AnyObject)
        picker.delegate = self
        return picker
    }

    private var fallbackWindow: NSWindow?
    /// The picker hosted in `fallbackWindow`; its delegate callback closes the window.
    private weak var fallbackPicker: AVRoutePickerView?
    /// Tells a picker that is presenting now from one whose late callbacks
    /// arrive after another took its place.
    private var pickerGeneration = 0

    /// Opens the system's speaker list at the pointer, where the choice that
    /// asked for it was made: an app's output menu in the panel, Settings or
    /// the island. A transparent window anchors it there.
    func presentPicker() {
        guard isAvailable else { return }
        closePickerWindow()
        let pointer = NSEvent.mouseLocation
        guard let picker = makeRoutePickerView() else { return }

        let anchor = pickerAnchor(at: pointer)
        picker.frame = anchor.contentView?.bounds ?? .zero
        anchor.contentView?.addSubview(picker)
        anchor.orderFrontRegardless()
        fallbackWindow = anchor
        fallbackPicker = picker

        // A late timeout must never dismiss a newer speaker list.
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { [weak self, weak anchor] in
            guard let anchor, self?.fallbackWindow === anchor else { return }
            self?.closePickerWindow()
        }
        findButton(in: picker)?.performClick(nil)
    }

    private func pickerAnchor(at point: NSPoint) -> NSWindow {
        let rect = NSRect(origin: point, size: .zero).insetBy(dx: -10, dy: -10)
        let anchor = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        anchor.isReleasedWhenClosed = false
        anchor.isOpaque = false
        anchor.backgroundColor = .clear
        anchor.alphaValue = 0.01
        anchor.hasShadow = false
        anchor.level = .popUpMenu
        anchor.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return anchor
    }

    private func closePickerWindow() {
        fallbackWindow?.orderOut(nil)
        fallbackWindow = nil
        fallbackPicker = nil
        pickerGeneration += 1
        Self.isPresentingPicker = false
    }

    private func findButton(in view: NSView) -> NSButton? {
        if let button = view as? NSButton { return button }
        for subview in view.subviews {
            if let found = findButton(in: subview) { return found }
        }
        return nil
    }

    /// Refreshes the currently connected AirPlay device name and status.
    func refreshActiveDevice() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let context = routingContext, let sym = msgSendSym else { return }
        let msgObjReturn = unsafeBitCast(sym, to: MsgSendObjReturn.self)

        func speakerName(_ object: NSObject) -> String? {
            guard let label = AirPlayPrivateAPI.string(object, "name"),
                  !label.isEmpty, !label.hasPrefix("APEndpoint") else { return nil }
            return label
        }
        let many = sel_registerName("outputDevices")
        let single = sel_registerName("outputDevice")
        let members = context.responds(to: many) ? msgObjReturn(context, many) as? [NSObject] : nil
        let labels = (members ?? []).compactMap(speakerName).sorted()
        let name: String?
        if labels.isEmpty {
            let device = context.responds(to: single) ? msgObjReturn(context, single) as? NSObject : nil
            name = device.flatMap(speakerName)
        } else {
            name = labels.joined(separator: " + ")
        }
        let hasDevice = context.responds(to: single) && msgObjReturn(context, single) != nil
        let connected = AirPlayAvailability.isConnected(hasDevice: hasDevice, speakerName: name,
                                                        failedSpeakerName: streamingFailedFor)

        let connectedChanged = cachedIsConnected != connected
        let nameChanged = cachedSpeakerName != name
        cachedIsConnected = connected
        cachedSpeakerName = name
        Self.snapshotLock.lock()
        Self.snapshotSpeakerName = name
        Self.snapshotIsConnected = connected
        Self.snapshotLock.unlock()

        if connectedChanged {
            self.isConnected = connected
        }
        if nameChanged {
            self.activeSpeakerName = name
        }
        if connectedChanged || nameChanged {
            onChange?()
        }
    }

    /// Binds an audio object (such as AVSampleBufferAudioRenderer) to the routing context.
    func bindOutputContext(to audioObject: AnyObject) -> Bool {
        guard let context = routingContext, let sym = msgSendSym else { return false }
        let setCtxSel = sel_registerName("setOutputContext:")
        guard audioObject.responds(to: setCtxSel) else { return false }
        let msgObj = unsafeBitCast(sym, to: MsgSendObj.self)
        msgObj(audioObject, setCtxSel, context)
        return true
    }

    // MARK: - Per-App AirPlay Streaming

    private var airPlayRenderer: AirPlayRenderer?
    private let mixerSource = MixingAudioSource()
    private lazy var streams = AirPlayStreamRegistry(mixer: mixerSource)
    private let streamLock = NSLock()

    /// A connected speaker can be paused while the tap still has a clock.
    var hasRunningRenderer: Bool {
        streamLock.withLock { airPlayRenderer != nil }
    }

    /// Adds one engine's stream to the mix. The engine owns the returned
    /// registration and ends it when it stops; nil when no renderer could be
    /// started. Each app is heard once, through its newest live engine, and
    /// an engine can only ever end its own registration.
    func addAudioStream(appID: String, buffer: AudioRingBuffer) -> AirPlayStreamRegistration? {
        streamLock.lock()
        defer { streamLock.unlock() }
        // Paused for silence: a silent app rebuilt meanwhile joins the mix
        // without waking the speaker; the next sound starts a renderer.
        if idleTimer.startsRendererForNewStream {
            startRendererIfNeeded()
            guard airPlayRenderer != nil else { return nil }
        }
        let registration = streams.register(appID: appID, buffer: buffer) { [weak self] token in
            self?.endAudioStream(token)
        }
        DispatchQueue.main.async { [weak self] in
            self?.updateStreamCheck()
            self?.scheduleIdleCheck()
        }
        return registration
    }

    // MARK: Pausing for silence

    /// Under `streamLock`, which the build queue holds when it asks whether
    /// a joining engine starts a renderer. Only the main thread reports to it.
    private var idleTimer = AirPlayIdleTimer()
    /// Main thread.
    private var idleCheck: DispatchWorkItem?

    /// Main thread: whether any app routed to AirPlay is producing sound.
    ///
    /// The renderer otherwise streams silence for as long as an app is
    /// routed, and to the speaker that is playback: phones keep showing the
    /// Mac as playing. Like a paused player, the stream stops once nothing
    /// routed has played for a while, and starts again with the next sound.
    func routedAudioChanged(active: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        streamLock.withLock {
            // Compare times under the lock that serialises renderer creation.
            let restart = idleTimer.update(active: active, now: ProcessInfo.processInfo.systemUptime,
                                           rendererStartedAt: airPlayRenderer?.startedAt)
            guard restart else { return }
            stopRenderer()
            if !streams.isEmpty { startRendererIfNeeded() }
        }
        if active {
            idleCheck?.cancel()
            idleCheck = nil
            updateStreamCheck()
        } else {
            scheduleIdleCheck()
        }
    }

    private func scheduleIdleCheck() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard idleCheck == nil else { return }
        streamLock.lock()
        let remaining = idleTimer.secondsUntilStop(now: ProcessInfo.processInfo.systemUptime,
                                                   rendererStartedAt: airPlayRenderer?.startedAt)
        streamLock.unlock()
        guard let remaining else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.idleCheck = nil
            self?.stopIfSilent()
        }
        idleCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
    }

    private func stopIfSilent() {
        let remaining = streamLock.withLock { () -> TimeInterval? in
            let now = ProcessInfo.processInfo.systemUptime
            let start = airPlayRenderer?.startedAt
            if idleTimer.stopsForSilence(now: now, rendererStartedAt: start) {
                stopRenderer()
                return 0
            }
            return idleTimer.secondsUntilStop(now: now, rendererStartedAt: start)
        }
        guard let remaining else { return }
        if remaining <= 0 { updateStreamCheck() }
        else { scheduleIdleCheck() }
    }

    /// Runs the backup check exactly while the mixer is active and a renderer
    /// streams to the speaker. Main thread; reads the live state when it runs,
    /// so updates that arrive out of order still settle on the right answer.
    private func updateStreamCheck() {
        dispatchPrecondition(condition: .onQueue(.main))
        let streaming = hasRunningRenderer
        let wanted = AirPlayAvailability.runsBackupCheck(rendererRunning: streaming, mixerActive: onChange != nil,
                                                         available: isAvailable)
        if wanted, pollTimer == nil {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                self?.refreshActiveDevice()
            }
        } else if !wanted, let timer = pollTimer {
            timer.invalidate()
            pollTimer = nil
        }
    }

    /// The speaker a renderer could not be started for. While it is still the
    /// picked one, AirPlay reports no connection: routed apps fall back to the
    /// Mac and show as unavailable instead of claiming AirPlay while playing
    /// locally, and builds stop being retried. Picking again clears it.
    private var streamingFailedFor: String?

    /// Main thread. A renderer already replaced reports nothing about the
    /// speaker the current one plays to.
    private func rendererFailed(_ renderer: AirPlayRenderer) {
        streamLock.lock()
        let current = airPlayRenderer === renderer
        streamLock.unlock()
        if current { reportStreamingFailure() }
    }

    /// Main thread: a build could not get a renderer.
    func reportStreamingFailure() {
        dispatchPrecondition(condition: .onQueue(.main))
        streamingFailedFor = cachedSpeakerName ?? ""
        refreshActiveDevice()
    }

    /// Makes sure a renderer is running before an engine taps its app, so a
    /// failure here never mutes the app or reads as a missing permission.
    func prepareToStream() -> Bool {
        streamLock.lock()
        defer { streamLock.unlock() }
        // Paused for silence after a renderer already worked: nothing to prove.
        if !idleTimer.startsRendererForNewStream { return true }
        startRendererIfNeeded()
        return airPlayRenderer != nil
    }

    /// Stops a renderer that a failed build started and nobody uses.
    func stopIfIdle() {
        streamLock.lock()
        defer { streamLock.unlock() }
        if streams.isEmpty {
            stopRenderer()
        }
    }

    private func endAudioStream(_ token: Int) {
        streamLock.lock()
        defer { streamLock.unlock() }
        if streams.remove(token) {
            stopRenderer()
            idleTimer.lastStreamEnded()
            DispatchQueue.main.async { [weak self] in self?.updateStreamCheck() }
        }
    }

    private func startRendererIfNeeded() {
        guard airPlayRenderer == nil else { return }
        guard let renderer = AirPlayRenderer(source: mixerSource, manager: self) else { return }
        // A renderer that fails or stops taking audio leaves the tapped apps
        // silent everywhere; reported like one that could not start, they
        // fall back to the Mac until the speaker is picked again.
        renderer.onFailure = { [weak self, weak renderer] in
            guard let self, let renderer else { return }
            self.rendererFailed(renderer)
        }
        renderer.start()
        self.airPlayRenderer = renderer
    }

    private func stopRenderer() {
        airPlayRenderer?.stop()
        airPlayRenderer = nil
    }
}

// MARK: - Private API access

/// Reads from the private routing objects without trusting that this macOS
/// still has the property: key-value coding raises for an unknown key, which
/// would take the app down on the next poll instead of hiding AirPlay.
enum AirPlayPrivateAPI {
    static func string(_ object: NSObject, _ key: String) -> String? {
        guard object.responds(to: NSSelectorFromString(key)) else { return nil }
        return object.value(forKey: key) as? String
    }
}

// MARK: - Availability

/// AirPlay is offered only when every private piece it depends on is there.
/// Each one matters on its own: without the context id or the picker's
/// context setter the picker falls back to the whole Mac's route, and without
/// the renderer binding the stream would play on the Mac.
enum AirPlayAvailability {
    /// A speaker counts as connected when the context has one with a name,
    /// unless streaming to that very speaker just failed.
    static func isConnected(hasDevice: Bool, speakerName: String?, failedSpeakerName: String?) -> Bool {
        guard hasDevice, let speakerName else { return false }
        return speakerName != failedSpeakerName
    }

    static func isAvailable(mixerSupported: Bool, hasContext: Bool, contextID: String?,
                            pickerCanBind: Bool, rendererCanBind: Bool) -> Bool {
        mixerSupported && hasContext && !(contextID?.isEmpty ?? true) && pickerCanBind && rendererCanBind
    }

    /// The backup check runs only while a renderer streams to the speaker.
    /// A stream paused for silence sends it nothing, so nothing wakes up on
    /// a schedule until the next sound starts a renderer again.
    static func runsBackupCheck(rendererRunning: Bool, mixerActive: Bool, available: Bool) -> Bool {
        rendererRunning && mixerActive && available
    }
}

// MARK: - Silence

/// When the AirPlay stream should pause because nothing routed is playing,
/// and how it comes back. Unknown counts as playing, so a stream is never
/// stopped before the mixer has said anything; a short gap between tracks
/// does not stop it either. The manager tells it what the mixer and the
/// renderer do and carries out what it answers.
struct AirPlayIdleTimer {
    static let delay: TimeInterval = 10
    /// A pause at least this long resumes on a fresh renderer. Paused from a
    /// phone, the speaker pauses its own session, and the renderer that fed it
    /// stays silent after playback resumes; only a new stream wakes it. A
    /// shorter gap (between tracks) keeps the stream running.
    static let freshStreamAfter: TimeInterval = 1
    private var silentSince: TimeInterval?
    /// The renderer was stopped because nothing routed played. One already
    /// ran, so AirPlay is known to work.
    private var isPaused = false

    /// A report from the mixer, with when the renderer running now started
    /// (nil while none runs). Answers whether to replace that renderer with a
    /// fresh one; repeated reports of the same state answer false.
    @discardableResult
    mutating func update(active: Bool, now: TimeInterval, rendererStartedAt: TimeInterval?) -> Bool {
        if !active {
            // Only the leading edge of silence starts a countdown.
            silentSince = silentSince ?? now
            return false
        }

        // Consume the gap even if there is no renderer to replace.
        defer { silentSince = nil }
        if isPaused {
            isPaused = false
            return true
        }
        return Self.needsFreshStream(afterSilenceSince: silentSince, now: now, rendererStartedAt: rendererStartedAt)
    }

    // A renderer created during the gap already opened a new session.
    private static func needsFreshStream(afterSilenceSince pauseBegan: TimeInterval?, now: TimeInterval,
                                         rendererStartedAt: TimeInterval?) -> Bool {
        guard let pauseBegan, let rendererStartedAt, rendererStartedAt < pauseBegan else { return false }
        return now - pauseBegan >= Self.freshStreamAfter
    }

    /// Seconds left before the stream may stop, or nil while something plays.
    /// A renderer started during the silence, for an app routed meanwhile,
    /// counts from its own start: the speaker only just saw its session
    /// begin, and stopping it at once would leave the first play waiting for
    /// another.
    func secondsUntilStop(now: TimeInterval, rendererStartedAt: TimeInterval?) -> TimeInterval? {
        guard let silentSince else { return nil }
        let quietSince = max(silentSince, rendererStartedAt ?? silentSince)
        return max(0, quietSince + Self.delay - now)
    }

    /// Answers whether the renderer that started at `rendererStartedAt` (nil
    /// while none runs) stops because nothing routed has played for the whole
    /// delay. The stream then stays paused until the next sound.
    mutating func stopsForSilence(now: TimeInterval, rendererStartedAt: TimeInterval?) -> Bool {
        guard rendererStartedAt != nil,
              let remaining = secondsUntilStop(now: now, rendererStartedAt: rendererStartedAt),
              remaining <= 0 else { return false }
        isPaused = true
        return true
    }

    /// Whether an engine joining the mix starts a renderer. Not while paused:
    /// a silent app rebuilt meanwhile joins without waking the speaker, and
    /// the next sound starts one.
    var startsRendererForNewStream: Bool { !isPaused }

    /// The last stream ended, and its renderer with it. Nothing is left to
    /// pause, so the next engine proves AirPlay with a renderer of its own.
    mutating func lastStreamEnded() {
        isPaused = false
    }

    /// The mixer stopped reporting: until it says something again, nothing
    /// counts as silent.
    mutating func forgetSilence() {
        silentSince = nil
    }
}

// MARK: - Stream registrations

/// Which engines currently feed the AirPlay mix. An app is heard once: its
/// lane plays the newest live registration for that app. A replacement engine
/// registers while it is still being built, before the old one is stopped, so
/// it takes the lane over at once instead of adding a second copy; ending a
/// registration removes only that registration, and if it was the one being
/// heard (a discarded build) the lane falls back to the previous live one.
final class AirPlayStreamRegistry: @unchecked Sendable {
    private let mixer: MixingAudioSource
    private let lock = NSLock()
    private var nextToken = 0
    private var streams: [Int: (app: String, buffer: AudioRingBuffer)] = [:]
    // Newest token wins for each app. Keep predecessors for failed handoffs.
    private var order: [String: [Int]] = [:]

    init(mixer: MixingAudioSource) {
        self.mixer = mixer
    }

    func register(appID: String, buffer: AudioRingBuffer,
                  onEnd: @escaping (Int) -> Void) -> AirPlayStreamRegistration {
        let token = lock.withLock {
            nextToken += 1
            streams[nextToken] = (appID, buffer)
            order[appID, default: []].append(nextToken)
            activate(buffer, for: appID)
            return nextToken
        }
        return AirPlayStreamRegistration(token: token, onEnd: onEnd)
    }

    private func activate(_ buffer: AudioRingBuffer, for app: String) {
        // Record the cutover now. Only the feed queue may advance the reader.
        mixer.setBuffer(buffer, forKey: app, startingAt: buffer.writePosition)
    }

    var isEmpty: Bool {
        lock.withLock { streams.isEmpty }
    }

    /// Removes one registration; true when the mix has no lanes left.
    /// Removing a registration that is already gone changes nothing and
    /// reports false.
    func remove(_ token: Int) -> Bool {
        lock.withLock {
            guard let app = streams.removeValue(forKey: token)?.app else { return false }
            let audible = order[app]?.last == token
            order[app]?.removeAll { $0 == token }
            if audible {
                if let previous = order[app]?.last, let fallback = streams[previous] {
                    activate(fallback.buffer, for: app)
                } else {
                    order[app] = nil
                    mixer.removeBuffer(forKey: app)
                }
            }
            return streams.isEmpty
        }
    }
}

/// One engine's place in the AirPlay mix. Ending it is idempotent, so a stop
/// followed by the stop in `deinit` cannot touch anyone else's stream.
final class AirPlayStreamRegistration: @unchecked Sendable {
    let token: Int
    private let lock = NSLock()
    private var onEnd: ((Int) -> Void)?

    init(token: Int, onEnd: @escaping (Int) -> Void) {
        self.token = token
        self.onEnd = onEnd
    }

    func end() {
        lock.lock()
        let pending = onEnd
        onEnd = nil
        lock.unlock()
        pending?(token)
    }
}

// MARK: - Feed scheduling

/// Runs a renderer's feed steps. All renderers share one serial queue, so two
/// of them never read the mixing source at once. `stop()` returns only after a
/// step that is already running has finished, and no step starts afterwards.
final class AirPlayFeedDriver: @unchecked Sendable {
    static let sharedQueue = DispatchQueue(label: "com.yqsoftware.utilities.airplay.render", qos: .userInitiated)
    private static let queueKey = DispatchSpecificKey<Void>()

    private let queue: DispatchQueue
    private let interval: DispatchTimeInterval
    private let timerLock = NSLock()
    private var timer: DispatchSourceTimer?
    /// Read and written on `queue` only.
    private var isActive = false

    init(queue: DispatchQueue = AirPlayFeedDriver.sharedQueue, interval: DispatchTimeInterval = .milliseconds(25)) {
        self.queue = queue
        self.interval = interval
        queue.setSpecific(key: Self.queueKey, value: ())
    }

    func start(_ step: @escaping () -> Void) {
        queue.sync { isActive = true }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: interval)
        source.setEventHandler { [weak self] in
            guard let self, self.isActive else { return }
            step()
        }
        timerLock.lock()
        timer?.cancel()
        timer = source
        timerLock.unlock()
        source.resume()
    }

    func stop() {
        timerLock.lock()
        let source = timer
        timer = nil
        timerLock.unlock()
        source?.cancel()
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            // Called from a step itself: it finishes on return.
            isActive = false
        } else {
            // Waits for a running step; any step queued behind it sees the flag.
            queue.sync { isActive = false }
        }
    }
}

// MARK: - Ring Buffer & Streaming Pipeline

/// Lock-free single-producer / single-consumer ring buffer for interleaved stereo Float32 frames.
/// Realtime-safe for the Core Audio IO proc producer.
///
/// Positions are 64-bit frame counts that only ever grow, so they never wrap
/// in practice (a 32-bit count overflowed after about 12 hours at 48 kHz).
/// Positions and samples live in manually allocated memory: the IO thread
/// never goes through Swift array or property access.
final class AudioRingBuffer: @unchecked Sendable {
    private let capacityFrames: Int
    private let storage: UnsafeMutablePointer<Float>
    /// [0] = next frame to read (consumer), [1] = next frame to write
    /// (producer), [2] = the bits of the current sample rate.
    private let positions: UnsafeMutablePointer<Int64>

    /// `startingFramePosition` exists for tests that exercise long-running streams.
    init(sampleRate: Double = 44_100, capacityFrames: Int = 1 << 16, startingFramePosition: Int64 = 0) {
        var cap = 1
        while cap < capacityFrames { cap <<= 1 }
        self.capacityFrames = cap
        storage = .allocate(capacity: cap * 2)
        storage.initialize(repeating: 0, count: cap * 2)
        positions = .allocate(capacity: 3)
        positions.initialize(repeating: startingFramePosition, count: 2)
        (positions + 2).initialize(to: Int64(bitPattern: (sampleRate > 0 ? sampleRate : 44_100).bitPattern))
    }

    /// The rate the producer writes at. The device can renegotiate it under a
    /// running tap (a headset switching to a call), so the reader looks it up
    /// on every read instead of keeping the value from build time.
    var sampleRate: Double {
        get { Double(bitPattern: UInt64(bitPattern: OSAtomicAdd64Barrier(0, positions + 2))) }
        set {
            guard newValue > 0, newValue.isFinite else { return }
            let replacement = Int64(bitPattern: newValue.bitPattern)
            while true {
                let current = OSAtomicAdd64Barrier(0, positions + 2)
                if OSAtomicCompareAndSwap64Barrier(current, replacement, positions + 2) { return }
            }
        }
    }

    deinit {
        storage.deallocate()
        positions.deallocate()
    }

    private var head: UnsafeMutablePointer<Int64> { positions }
    private var tail: UnsafeMutablePointer<Int64> { positions + 1 }

    /// Producer only. Start at the requested level, then slide changes across
    /// the next block just as the device callback does.
    private var previousGain: Float?

    func resetGain() { previousGain = nil }

    /// Producer: Called from Core Audio realtime IO thread. Zero allocations, no locks.
    /// `frames` holds `channels` interleaved samples per frame: a mono source
    /// plays on both sides, and only the first two of more channels are kept.
    func write(frames: UnsafePointer<Float>, frameCount: Int, channels: Int = 2, gain: Float) {
        guard channels > 0, frameCount > 0 else { return }
        let start = writePosition
        let occupied = max(0, Int(start - OSAtomicAdd64Barrier(0, head)))
        let accepted = min(capacityFrames - occupied, frameCount)
        guard accepted > 0 else { return }

        let initial = previousGain ?? gain
        let slope = (gain - initial) / Float(accepted)
        let right = channels == 1 ? 0 : 1
        var slot = Int(start) & (capacityFrames - 1)
        var offset = 0
        // At most two contiguous runs. Keep the ramp index absolute
        // across the wrap and publish only once both runs are complete.
        while offset < accepted {
            let limit = offset + min(accepted - offset, capacityFrames - slot)
            var output = storage + slot * 2
            while offset < limit {
                let input = frames + offset * channels
                let scale = initial + Float(offset) * slope
                output[0] = input[0] * scale
                output[1] = input[right] * scale
                output += 2
                offset += 1
            }
            slot = 0
        }
        previousGain = gain
        _ = OSAtomicAdd64Barrier(Int64(accepted), tail)
    }

    /// How far the producer has written. Safe to read from any thread: it
    /// only records a position for the consumer to skip to later.
    var writePosition: Int64 { OSAtomicAdd64Barrier(0, tail) }

    /// Consumer (the feed queue) only: frames written and not yet read.
    var availableFrames: Int {
        let h = OSAtomicAdd64Barrier(0, head)
        let t = OSAtomicAdd64Barrier(0, tail)
        return max(0, Int(t - h))
    }

    /// Consumer (the feed queue) only: moves the read position forward to
    /// `position`, never past what has been written, never backwards.
    func skip(to position: Int64) {
        let h = OSAtomicAdd64Barrier(0, head)
        let target = min(position, OSAtomicAdd64Barrier(0, tail))
        if target > h { _ = OSAtomicAdd64Barrier(target - h, head) }
    }

    /// Consumer: Called from the AirPlay streaming feed queue.
    @discardableResult
    func read(into destination: UnsafeMutablePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        let start = OSAtomicAdd64Barrier(0, head)
        let ready = min(frameCount, max(0, Int(writePosition - start)))
        let slot = Int(start) & (capacityFrames - 1)
        let contiguous = min(ready, capacityFrames - slot)
        destination.update(from: storage + 2 * slot, count: 2 * contiguous)
        if ready > contiguous {
            (destination + 2 * contiguous).update(from: storage, count: 2 * (ready - contiguous))
        }
        if ready < frameCount {
            (destination + ready * 2).update(repeating: 0, count: 2 * (frameCount - ready))
        }
        if ready > 0 { _ = OSAtomicAdd64Barrier(Int64(ready), head) }
        return ready
    }
}

/// Resamples one provider's interleaved stereo Float32 frames to 44.1 kHz using linear interpolation.
final class LinearResampler: @unchecked Sendable {
    private let buffer: AudioRingBuffer
    private var phase: Double = 0
    // The unconsumed suffix stays in scratch between feed calls.
    private var retainedFrames = 0
    private var scratch = [Float](repeating: 0, count: 8192 * 2)

    /// Where this lane starts reading, applied by its first read on the feed
    /// queue. Recorded when the lane is (re)assigned: a buffer that was not
    /// heard kept filling, and that backlog must not play.
    private var startPosition: Int64?

    /// Seconds of unread audio a lane may hold before it catches up. Normal
    /// feeding keeps well under this (about one 2048-frame chunk).
    static let maximumBacklog = 0.2
    /// Seconds kept when it catches up, so the next reads do not run dry.
    static let keptBacklog = 0.05

    init(buffer: AudioRingBuffer, startingAt position: Int64? = nil) {
        self.buffer = buffer
        self.startPosition = position
    }

    func read(into destination: UnsafeMutablePointer<Float>, frameCount: Int) {
        if let position = startPosition {
            startPosition = nil
            buffer.skip(to: position)
        }
        // While the renderer is not taking audio (the speaker connecting,
        // being switched), the tap keeps writing. Played back later at the
        // same rate, that backlog would stay as delay for the rest of the
        // session, so anything past a small margin is skipped.
        let rate = buffer.sampleRate
        if buffer.availableFrames > Int(rate * Self.maximumBacklog) {
            buffer.skip(to: buffer.writePosition - Int64(rate * Self.keptBacklog))
            retainedFrames = 0
            phase = 0
        }
        guard frameCount > 0 else { return }
        let sourceRate = buffer.sampleRate > 0 ? buffer.sampleRate : 44_100
        let ratio = sourceRate / 44_100.0

        if abs(ratio - 1.0) < 0.0001 {
            buffer.read(into: destination, frameCount: frameCount)
            retainedFrames = 0
            phase = 0
            return
        }

        let required = Int(phase + Double(frameCount - 1) * ratio) + 2
        if scratch.count < required * 2 {
            scratch.append(contentsOf: repeatElement(0, count: required * 2 - scratch.count))
        }
        scratch.withUnsafeMutableBufferPointer { samples in
            guard let base = samples.baseAddress else { return }
            if retainedFrames < required {
                buffer.read(into: base + retainedFrames * 2, frameCount: required - retainedFrames)
            }
            for frame in 0..<frameCount {
                let position = phase + Double(frame) * ratio
                let lower = Int(position)
                let weight = Float(position - Double(lower))
                let pair = base + lower * 2
                for side in 0..<2 {
                    let a = pair[side]
                    destination[2 * frame + side] = a + (pair[side + 2] - a) * weight
                }
            }
            let next = phase + Double(frameCount) * ratio
            let drop = min(required, Int(next))
            phase = next - Double(drop)
            retainedFrames = required - drop
            if drop > 0 && retainedFrames > 0 {
                memmove(base, base + drop * 2, retainedFrames * 2 * MemoryLayout<Float>.stride)
            }
        }
    }
}

/// Sums audio from any number of active per-app ring buffers into a single 44.1 kHz Int16 stream.
final class MixingAudioSource: @unchecked Sendable {
    private let lock = NSLock()
    private var resamplers: [String: LinearResampler] = [:]
    private var mixBus = [Float](repeating: 0, count: 4096 * 2)
    private var laneBus = [Float](repeating: 0, count: 4096 * 2)
    /// A boosted app, or several loud ones together, can sum past full scale.
    /// The same limiter the device path uses turns the mix down for just those
    /// peaks instead of clipping them into crackle (issue #326).
    private let limiter = BoostLookaheadLimiter(channels: 2)
    private let limiterRelease = BoostLimiter.release(sampleRate: 44_100)

    /// `startingAt` is where the lane begins reading (see `LinearResampler`).
    /// Only the feed queue reads a ring, so only it may move the read
    /// position; this just hands it the position to move to.
    func setBuffer(_ buffer: AudioRingBuffer, forKey key: String, startingAt position: Int64? = nil) {
        lock.lock()
        resamplers[key] = LinearResampler(buffer: buffer, startingAt: position)
        lock.unlock()
    }

    func removeBuffer(forKey key: String) {
        lock.lock()
        resamplers.removeValue(forKey: key)
        lock.unlock()
    }

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return resamplers.isEmpty
    }

    func readFrames(into buffer: UnsafeMutablePointer<Int16>, frameCount: Int) {
        // Lane ownership can change while the feed queue renders this block.
        let lanes = lock.withLock { Array(resamplers.values) }
        let samples = frameCount * 2
        if samples > mixBus.count {
            mixBus = .init(repeating: 0, count: samples)
        }
        if lanes.count > 1 && samples > laneBus.count {
            laneBus = .init(repeating: 0, count: samples)
        }

        mixBus.withUnsafeMutableBufferPointer { bus in
            guard let mix = bus.baseAddress else { return }
            // Every read fills the whole block, including silence on underrun.
            // A single app therefore needs neither a scratch copy nor a sum.
            if let first = lanes.first {
                first.read(into: mix, frameCount: frameCount)
            } else {
                mix.update(repeating: 0, count: samples)
            }
            if lanes.count > 1 {
                laneBus.withUnsafeMutableBufferPointer { scratch in
                    guard let input = scratch.baseAddress else { return }
                    for lane in lanes.dropFirst() {
                        lane.read(into: input, frameCount: frameCount)
                        for i in 0..<samples { mix[i] += input[i] }
                    }
                }
            }

            // Even with no lanes the limiter may still have delayed audio.
            limiter.process(mix, frames: frameCount, channels: 2, release: limiterRelease)
            for i in 0..<samples {
                buffer[i] = Int16(max(-32_768, min(32_767, mix[i] * 32_767)))
            }
        }
    }
}

/// Tells when a renderer has stopped taking audio for good: it failed, it
/// never started playing, or, once playback got going, it has not been ready
/// for more far longer than a hiccup lasts. A speaker that is slow to connect
/// gets far longer than one that stops mid-stream. Reports once.
struct AirPlayRendererWatch {
    static let stallLimit: TimeInterval = 10
    static let startLimit: TimeInterval = 60
    private var startedAt: TimeInterval?
    private var lastReady: TimeInterval?
    private var hasPlayed = false
    private var reported = false

    mutating func shouldReport(failed: Bool, ready: Bool, playing: Bool, now: TimeInterval) -> Bool {
        guard !reported else { return false }
        if startedAt == nil { startedAt = now }

        // A stopped clock ends a stall, but never restarts the connection timeout.
        if playing {
            hasPlayed = true
            let progress = ready ? now : (lastReady ?? now)
            lastReady = progress
            reported = failed || now - progress > Self.stallLimit
        } else {
            lastReady = now
            reported = failed || (!hasPlayed && now - (startedAt ?? now) > Self.startLimit)
        }
        return reported
    }
}

/// Streams 44.1 kHz Int16 stereo audio to the selected AirPlay device via AVSampleBufferAudioRenderer.
final class AirPlayRenderer: @unchecked Sendable {
    private let source: MixingAudioSource
    private let renderer = AVSampleBufferAudioRenderer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let feed = AirPlayFeedDriver()
    /// Set before `start()`; called on the main thread, once.
    var onFailure: (() -> Void)?
    /// System uptime when it was made, right before it starts: tells the
    /// renderer that played through a pause from one started during it,
    /// which gets the whole silence delay of its own.
    let startedAt = ProcessInfo.processInfo.systemUptime
    /// Feed queue only.
    private var watch = AirPlayRendererWatch()

    private let formatDescription: CMAudioFormatDescription
    private let sampleRate: Double = 44_100
    private let framesPerChunk = 2_048
    private var started = false
    private var nextPTS = CMTime.zero

    init?(source: MixingAudioSource, manager: AirPlayRouteManager) {
        self.source = source

        var asbd = AudioStreamBasicDescription(
            mSampleRate: 44_100,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd,
            layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &format
        ) == noErr, let format else { return nil }
        self.formatDescription = format

        // Unbound, the renderer would play on the local default output while
        // the app is muted by its tap and the UI claims AirPlay.
        guard manager.bindOutputContext(to: renderer) else { return nil }
        synchronizer.addRenderer(renderer)
    }

    func start() {
        guard !started else { return }
        started = true
        nextPTS = CMTime.zero

        synchronizer.setRate(1.0, time: .zero)
        feed.start { [weak self] in
            self?.provide()
        }
    }

    /// Returns only once no feed step is running or can start again, so a
    /// replacement renderer never reads the shared mix at the same time.
    func stop() {
        guard started else { return }
        started = false
        feed.stop()
        renderer.flush()
        synchronizer.rate = 0
    }

    deinit { feed.stop() }

    private let targetLookahead = 0.75

    private func provide() {
        checkRendererHealth()
        let clock = synchronizer.currentTime()
        if CMTimeCompare(nextPTS, clock) < 0 {
            // Skip late chunks and leave a 50 ms cushion for the first new one.
            let lead = CMTime(value: CMTimeValue(sampleRate * 0.05), timescale: CMTimeScale(sampleRate))
            nextPTS = CMTimeAdd(clock, lead)
        }

        // Recheck both clocks after each enqueue. An indeterminate distance
        // doesn't establish that we've exceeded the lookahead.
        while renderer.isReadyForMoreMediaData {
            let distance = CMTimeSubtract(nextPTS, synchronizer.currentTime())
            if CMTimeGetSeconds(distance) > targetLookahead { return }
            guard let chunk = makeSampleBuffer() else { return }
            renderer.enqueue(chunk)
        }
    }

    private func checkRendererHealth() {
        let report = watch.shouldReport(
            failed: renderer.status == .failed,
            ready: renderer.isReadyForMoreMediaData,
            playing: CMTimeGetSeconds(synchronizer.currentTime()) > 0.1,
            now: ProcessInfo.processInfo.systemUptime)
        guard report else { return }
        DispatchQueue.main.async { [onFailure] in onFailure?() }
    }

    private func makeSampleBuffer() -> CMSampleBuffer? {
        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(sampleRate))
        let bytesPerFrame = 2 * MemoryLayout<Int16>.stride
        guard let data = renderStereoBlock(frames: framesPerChunk) else { return nil }
        var timing = CMSampleTimingInfo(duration: frameDuration, presentationTimeStamp: nextPTS,
                                        decodeTimeStamp: .invalid)
        var size = bytesPerFrame
        var sample: CMSampleBuffer?
        let status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: data, formatDescription: formatDescription,
            sampleCount: framesPerChunk, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { return nil }

        nextPTS = CMTimeAdd(nextPTS, CMTimeMultiply(frameDuration, multiplier: Int32(framesPerChunk)))
        return sample
    }

    private func renderStereoBlock(frames: Int) -> CMBlockBuffer? {
        // Consume exactly one chunk even if Core Media rejects the block.
        // The source writes every sample, including silence on underrun.
        withUnsafeTemporaryAllocation(of: Int16.self, capacity: frames * 2) { samples in
            guard let start = samples.baseAddress else { return nil }
            source.readFrames(into: start, frameCount: frames)
            let length = UnsafeRawBufferPointer(samples).count
            var storage: CMBlockBuffer?
            let status = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                dataLength: length, flags: 0, blockBufferOut: &storage)
            guard status == kCMBlockBufferNoErr, let storage else { return nil }
            let copy = CMBlockBufferReplaceDataBytes(with: start, blockBuffer: storage,
                                                     offsetIntoDestination: 0, dataLength: length)
            return copy == kCMBlockBufferNoErr ? storage : nil
        }
    }
}

extension AirPlayRouteManager: AVRoutePickerViewDelegate {
    func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
        // Picking again is a fresh try at streaming.
        streamingFailedFor = nil
        pickerGeneration += 1
        Self.isPresentingPicker = true
    }

    func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
        // Even a replaced picker may have initiated a connection.
        guard routePickerView === fallbackPicker else {
            refreshAfterRouteSelection()
            return
        }

        let generation = pickerGeneration
        // Let AppKit finish dismissal before retiring this particular window.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.fallbackPicker === routePickerView else { return }
            self.fallbackWindow?.orderOut(nil)
            self.fallbackWindow = nil
            self.fallbackPicker = nil
        }
        refreshAfterRouteSelection()

        // Ignore the dismissing click without clearing a newer presentation.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard self?.pickerGeneration == generation else { return }
            Self.isPresentingPicker = false
        }
    }

    private func refreshAfterRouteSelection() {
        refreshActiveDevice()
        // Some connections finish after dismissal without a context notification.
        for delay in [1.0, 2.5, 5.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.refreshActiveDevice()
            }
        }
    }
}
