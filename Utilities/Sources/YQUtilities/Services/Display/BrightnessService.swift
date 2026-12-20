// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Display discovery and writes.

import AppKit
import CoreAudio
import IOKit.graphics
import ObjectiveC.runtime
import os

/// One display the brightness feature can talk to.
struct BrightnessDisplay: Identifiable, Equatable {
    enum Method: Equatable {
        /// The system brightness pipeline: the built-in panel and Apple
        /// external displays.
        case system
        /// DDC/CI over the display's own I2C channel (regular external
        /// monitors).
        case ddc
        /// Gamma-curve dimming for displays whose connection carries no DDC
        /// (HDMI conversions, TVs): the slider darkens the picture itself.
        case software
    }

    /// The speakers built into a monitor, once its channel has answered the
    /// audio controls. Nil for the built-in panel and for every monitor with
    /// no speakers of its own, which is most of them.
    typealias Audio = BrightnessSupport.MonitorSpeakerOutput

    let id: CGDirectDisplayID
    let name: String
    var nameKey: String?
    var customName: String?
    var label: String { customName ?? name }
    let isBuiltIn: Bool
    /// Nil while the display is off, or when it can be switched but does not
    /// expose a brightness route of its own.
    var method: Method?
    var isActive: Bool
    /// 0...1 for the UI slider.
    var brightness: Double
    /// False when the monitor never answered a brightness read: the slider
    /// still works (writes go through), it just starts from the last value
    /// applied here instead of the monitor's own.
    let readable: Bool
    /// Manual dimming choices need a stable display-and-connection key.
    var canChooseDimming = false
    /// The slider must still describe the route when its action reaches the queue.
    var brightnessTarget: UUID?
    /// Captured when an inactive monitor is discovered or before disabling
    /// one. A reused display number must not transfer a power-on request.
    var restorationFingerprint: String? = nil
    /// The monitor's speakers, once its channel has been asked about them.
    var audio: Audio? = nil
}

/// Brightness sliders for every display, built-in and external. The built-in
/// panel and Apple displays go through the system brightness pipeline; other
/// external monitors are driven over DDC/CI, the same protocol their own
/// buttons use, addressed per display through its I2C service.
///
/// Turning display control off removes its screen observer and brightness routes.
/// An accepted speaker unmute finishes verification on its original connection.
/// Pending restores keep wake and lid observation until they succeed.
/// Keyboard light state is read when Quick toggles opens or one of
/// its global shortcuts is pressed.
/// While display control is on, the service observes screen changes, unlock
/// and sleep/wake events, with no standing timers. Everything else
/// happens when a slider moves, a panel opens or the Mac wakes. All I2C work
/// runs on a serial queue with the pacing displays need, and slider drags
/// coalesce to the newest value per display.
final class BrightnessService: ObservableObject {
    static let shared = BrightnessService()
    private static let sharedKeyboardLightBridge = KeyboardLightBridge()
    static var keyboardLightIsSupported: Bool { sharedKeyboardLightBridge != nil }

    /// Field diagnosis channel: external display trouble is invisible from
    /// here (issue #301 kind of reports), so the display pipeline narrates
    /// its decisions to the unified log, where a user can collect them with
    /// one `log show` command after something goes wrong.
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "yqutilities",
                                    category: "display")

    @Published private(set) var displays: [BrightnessDisplay] = [] {
        didSet {
            guard displays.map(SpeakerRoute.init) != oldValue.map(SpeakerRoute.init) else { return }
            AppVolumeMixer.shared.refreshMonitorOutput()
        }
    }

    /// The displays that currently put a picture in front of a person, as the
    /// last rebuild found them. The panel decides from this snapshot instead
    /// of asking the display server itself: `canToggleDisplay` is read from a
    /// SwiftUI body, and a body is laid out again from inside the display
    /// reconfiguration this app drives on the main thread, where a question
    /// for the display server is one the same thread is already busy
    /// answering (issue #969).
    @Published private(set) var drawableDisplays = Set<CGDirectDisplayID>()
    @Published private(set) var pendingDisplayIDs = Set<CGDirectDisplayID>()
    /// Displays a person has told this app to dim in software. A channel that
    /// accepts writes and answers no reads is indistinguishable on the bus
    /// from one that swallows them, so the only witness is someone watching
    /// the panel (issue #1589).
    @Published private(set) var softwareDimmingPreferred = Set<CGDirectDisplayID>()
    @Published private(set) var extendedDimmingPreferred = Set<CGDirectDisplayID>()
    @Published private(set) var displayControlFailure: DisplayControlFailure?
    @Published private(set) var brightnessOSDSupported = false
    @Published private(set) var keyboardLightEnabled: Bool?
    @Published private(set) var displayBrightnessShortcutRegistrationFailed = false
    @Published private(set) var keyboardBrightnessShortcutRegistrationFailed = false
    /// The display the island's brightness level shows: the one the
    /// brightness keys last moved, or the one picked there. Nil shows the
    /// built-in panel.
    @Published var focusedDisplayID: CGDirectDisplayID?

    /// Whether the island's brightness slider is on and shows the focused
    /// display, so a key that moved it moves the slider.
    var islandSliderShowsFocusedDisplay: Bool {
        BrightnessSupport.sliderShowsFocusedDisplay(
            controlEnabled: UserDefaults.standard.bool(forKey: DefaultsKey.brightnessControlEnabled),
            shown: displays.filter { $0.isActive && $0.method != nil }.map(\.id), focused: focusedDisplayID)
    }

    private func focusKeyDisplay(_ id: CGDirectDisplayID) {
        guard BrightnessSupport.keyMovesFocus(islandOpen: NotchService.shared.expanded,
                                              focused: focusedDisplayID, key: id) else { return }
        focusedDisplayID = id
    }

    enum DisplayControlFailure: Equatable {
        case unavailable
        case lastActive
        case failed
        case closedLid
    }

    /// What a monitor's speakers accept, once its channel has been asked.
    private struct AudioRoute {
        let path: String
        let fingerprint: String
        let service: CFTypeRef
        let registryEntryID: UInt64?
        let chipAddress: UInt32
        let hasNativeMute: Bool
        let unmutesLeavingZero: Bool
        var muteVersion: UInt16? = nil

        func stillMatches(_ live: AudioRoute?) -> Bool {
            guard let live else { return false }
            return path == live.path && fingerprint == live.fingerprint && service === live.service
                && registryEntryID == live.registryEntryID && chipAddress == live.chipAddress
        }

        var sliderEndpoint: SpeakerSliderFeedback.Endpoint {
            let id = registryEntryID == 0 ? nil : registryEntryID
            return .init(registryEntryID: id, fallbackService: id == nil ? service : nil, chipAddress: chipAddress)
        }
    }

    private struct Route {
        let fingerprint: String
        /// Valid only while both the connection and its slider scale survive.
        var target = UUID()
        var method: BrightnessDisplay.Method
        var service: CFTypeRef?
        var maximum: UInt16
        var ddcReadable = false
        var ddcPathKey: String?
        var extendedDimming = false
        var lastDDCValue: UInt16?
        var chipAddress: UInt32
    }

    private let deferredRestoration = BrightnessSupport.DeferredDisplayRestoration()
    private var lidNotificationPort: IONotificationPortRef?
    private var lidNotification: io_object_t = 0
    private var screenObserver: NSObjectProtocol?
    private var screenUnlockObserver: NSObjectProtocol?
    private var rebuildDebounce: DispatchWorkItem? {
        didSet { if rebuildDebounce != nil { stateLock.withLock { speakerReads.removeAll() } } }
    }
    private var wakeObservers: [NSObjectProtocol] = []
    private var wakeRebuild: DispatchWorkItem?
    /// Sleep and the wake settle window can temporarily report no displays.
    /// Main thread only; that gap must never be treated as an unplug.
    private var displayPowerIsSuspended = false
    /// How long displays are given to finish coming back before they are
    /// spoken to again. A monitor still bringing its connection up answers
    /// nothing, and taking that silence at face value would move it off the
    /// protocol its own buttons use.
    private static let wakeSettleDelay: TimeInterval = 3
    /// Media-key tap, alive while pointer routing, the optional overlay or a
    /// finer key step is on and Accessibility is granted. Its mask covers
    /// system-defined events only, so ordinary typing never touches it.
    private var keyTap: CFMachPort?
    private var keyTapSource: CFRunLoopSource?
    private var keyOwnership = BrightnessSupport.BrightnessKeyOwnership()
    /// Directions whose media-key down was actually consumed. Modifier
    /// eligibility alone cannot pair events across route or visibility changes.
    private var swallowedMediaKeys = Set<Bool>()
    /// Second tap for keyboards that send brightness as an ordinary key
    /// press instead of a media key. Every keystroke in the session passes
    /// through it, so it runs on its own thread: the window server waits for
    /// a tap to answer, and waiting on the main run loop is what made typing
    /// stutter once already.
    private let keyThreadLock = NSLock()
    private var functionKeyTap: CFMachPort?
    private var functionKeyRunLoop: CFRunLoop?
    private var functionKeyThread: Thread?
    private var shouldStopFunctionKeyThread = false
    private var pendingFunctionKeyRestart = false
    /// Whether F14 and F15 still mean brightness for the system. Sampled when
    /// the tap goes up, never from the tap thread.
    private var functionKeysAdjustBrightness = true
    /// Whether the app's own overlay stands in for the system's, sampled with
    /// the tap so the tap thread never reads published state.
    private var overlayReplacesNativeOSD = false
    /// Where a plain key press lands, sampled the same way: the display under
    /// the pointer, or the one the system's own keys move.
    private var functionKeysFollowPointer = false
    private var functionKeySystemTarget: CGDirectDisplayID?
    /// The chosen key step, sampled the same way, for the presses this app
    /// sends on to the system as its own quarter steps.
    private var functionKeyStep = BrightnessSupport.KeyStep.standard
    /// Codes whose press this app consumed, so the matching release is
    /// consumed as well and the system never sees half a key.
    private var swallowedKeyCodes = Set<Int>()
    /// Serializes every I2C transaction and rebuild; DDC displays drop
    /// commands that interleave.
    private let workQueue = DispatchQueue(label: "com.yqsoftware.utilities.brightness", qos: .userInitiated)
    private let stateLock = NSLock()
    private var routes: [CGDirectDisplayID: Route] = [:]
    private struct PendingWrite {
        let target: UUID
        let value: Double
        let showOSD: Bool
        let sequence: UInt64
        /// A key step, which a system display eases into like the system's
        /// own keys. Slider drags land at once.
        let smooth: Bool
    }
    private var pendingLevels: [CGDirectDisplayID: PendingWrite] = [:]
    private var audioRoutes: [CGDirectDisplayID: AudioRoute] = [:]
    private var audioLifetime: UInt64 = 0
    private var disabledSpeakerLifetime: UInt64?
    private var speakerLevelRevisions: [String: UInt64] = [:]
    private var speakerSliderIntents: [String: SpeakerSliderFeedback.Request] = [:]
    /// Includes real external displays that have no controllable row in the panel.
    private var audioDisplayNames: [(id: UInt32, name: String)] = []
    /// Only the DDC queue touches these records. The path includes the display
    /// fingerprint and I/O location. A new registry endpoint on the same port
    /// must prove its own zero readback.
    private var confirmedZeroUnmutes: [String: (entryID: UInt64, chip: UInt32)] = [:]
    /// The level and unmute are separate DDC writes. A newer slider request
    /// inherits the unfinished unmute only on this physical connection.
    private var pendingSpeakerUnmutes: [String: UInt64] = [:]
    private struct PendingAudio {
        let target: BrightnessSupport.SpeakerTarget
        let change: BrightnessSupport.SpeakerChange
        let requiresKeys: Bool
        let levelRevision: UInt64?
        let sliderFeedback: SpeakerSliderFeedback.Request?
        let completion: (Bool) -> Void
    }
    /// Main-thread queue. One DDC transaction at a time shares workQueue with brightness.
    private var pendingAudio: [PendingAudio] = []
    private var audioWriteInFlight = false
    private let editingSpeakerRows = NSHashTable<SpeakerSliderFeedback>(options: [.weakMemory, .objectPointerPersonality])
    private var endingSpeakerReads = false
    /// Under stateLock. The menu and Settings can share a sample until both rows leave.
    private var speakerReads: [CGDirectDisplayID: (ticket: UUID, owners: NSHashTable<SpeakerSliderFeedback>)] = [:]
    private var lastSpeakerRead: [CGDirectDisplayID: TimeInterval] = [:]
    /// Whether the last completed scan asked the monitors about their
    /// speakers. The routes cannot answer this on their own: a desk where no
    /// monitor has speakers looks exactly like a scan that never asked, and
    /// taking one for the other would rescan on every preference read.
    private var scannedAudio = false
    /// The speaker setting a forced scan has already been queued for, until a
    /// scan completes. Without it every preference sync during that scan
    /// forced another, which superseded the one in flight, so none finished
    /// and the monitors were read over and over at launch. Under stateLock.
    private var audioScanQueued: Bool?
    /// Remembered write-only brightness paths rechecked since the last wake
    /// or display change. A truly write-only path should not delay every scan. Touched only on the work queue.
    private var recheckedWriteOnlyPaths = Set<String>()
    /// Paths whose luminance or speaker control answered since launch. The
    /// speaker prefix gives each control its own retry budget. Touched only on the work queue.
    private var ddcRepliedPaths = Set<String>()
    /// Retries spent per path since the last wake or display change. Touched
    /// only on the work queue.
    private var ddcRetryAttempts: [String: Int] = [:]
    private var serviceDiscoveryRetries = BrightnessSupport.ServiceDiscoveryRetries()
    /// Only published scans change system-route retry state. Main thread only.
    private var systemRouteRechecks = BrightnessSupport.SystemRouteRechecks()
    /// The scan waiting to read a failed monitor again. Main thread only.
    private var ddcRetry: DispatchWorkItem?
    /// Uptime of the last rescan a volume key started. Main thread only.
    private var lastVolumeKeyRescan: TimeInterval?
    /// The key tap uses the observer's snapshot. Its HAL checks run off the main loop.
    private let audioOutputQueue = DispatchQueue(label: "com.yqsoftware.utilities.display-audio")
    private var audioOutputGeneration = 0
    private var selectedAudioOutput: (id: AudioObjectID, monitorName: String?, uid: String?)?
    private var audioOutputListener: AudioObjectPropertyListenerBlock?
    private var writeSequence: UInt64 = 0
    /// Keeps fast system-key repeats based on the newest requested value while
    /// DisplayServices is still applying the previous asynchronous write.
    private var systemWritesInFlight: [CGDirectDisplayID: Double] = [:]
    /// Steps that arrived while the monitor behind a display was being read,
    /// waiting to be added to the step that read commits. An entry existing at
    /// all means a read is in flight for that display. Main thread only, like
    /// the key presses that fill it (issue #370).
    private var ddcPendingSteps: [CGDirectDisplayID: (request: UUID, target: UUID, delta: Double)] = [:] {
        didSet {
            // A brightness key can need the bus before it knows what level to write.
            if oldValue.isEmpty, !ddcPendingSteps.isEmpty { stateLock.withLock { speakerReads.removeAll() } }
        }
    }
    private var drainScheduled = false
    private var backlights = BrightnessSupport.BacklightMemory()
    /// Picture factors belong to the gamma table captured for this connection.
    private var lastApplied: [CGDirectDisplayID: Double] = [:]
    /// When each display's remembered level was last known to match the
    /// monitor, so a step can tell a value it just wrote from one that has
    /// been sitting around while the monitor moved on without it.
    private var levelKnownAt: [CGDirectDisplayID: Date] = [:]
    /// How long a remembered level is taken at face value. Long enough that
    /// holding a key steps smoothly off the running value, short enough that
    /// the first press after a pause asks the monitor where it actually is.
    private static let levelTrustWindow: TimeInterval = 3
    /// When the previous DDC command to each display finished, so the next
    /// one keeps the standard's spacing. Touched only on the work queue.
    private var ddcCommandEnds: [CGDirectDisplayID: UInt64] = [:]
    /// The unmodified gamma curve of each software-dimmed display, captured
    /// before the first change so restoring is exact. Touched only on the
    /// work queue.
    private var gammaBaselines: [CGDirectDisplayID: GammaTable] = [:]
    /// How many untouched curves are worth keeping for displays that are not
    /// attached right now. A curve is a few kilobytes and keeping it is what
    /// makes a reconnection safe, so the cap only exists so a long session
    /// full of different monitors cannot grow without bound.
    private static let rememberedGammaBaselines = 16
    /// Displays whose picture is currently scaled by this app. While a display
    /// is in here its live curve is ours, not its own, so it is never read
    /// back as a baseline. Touched only on the work queue.
    private var dimmedDisplays = Set<CGDirectDisplayID>()

    private struct GammaTable {
        var red: [CGGammaValue]
        var green: [CGGammaValue]
        var blue: [CGGammaValue]
        var count: UInt32
        /// Which monitor the curve was read from. Display numbers are handed
        /// out again after a reconnection, so this is what stops one
        /// monitor's curve from ever being written to another.
        var fingerprint: String
        var needsVerification = false

        func matches(_ original: GammaTable, scaledBy factor: Float) -> Bool {
            // Allow one quantization step on a 10-bit transfer table.
            func matchesChannel(_ live: [Float], _ clean: [Float]) -> Bool {
                zip(live, clean).allSatisfy { abs($0 - $1 * factor) <= 1.0 / 1023 }
            }
            return count == original.count && fingerprint == original.fingerprint
                && matchesChannel(red, original.red) && matchesChannel(green, original.green)
                && matchesChannel(blue, original.blue)
        }
    }

    /// Identifies the physical monitor behind a display number.
    private static func displayFingerprint(_ id: CGDirectDisplayID) -> String {
        "\(CGDisplayVendorNumber(id)):\(CGDisplayModelNumber(id)):\(CGDisplaySerialNumber(id))"
    }

    /// Nil when CoreGraphics names no monitor: zeroes for a connection with
    /// nothing identified on it, all ones for a number no display uses, and
    /// the unknown vendor ('unkn') for a monitor IOKit could not identify.
    private static func restorationDisplayFingerprint(_ id: CGDirectDisplayID) -> String? {
        let fingerprint = displayFingerprint(id)
        guard fingerprint != "0:0:0", !fingerprint.contains(String(UInt32.max)),
              !fingerprint.hasPrefix("\(0x756E6B6E):") else { return nil }
        return fingerprint
    }

    private var knownTopology = Set<CGDirectDisplayID>()
    private var knownActiveTopology = Set<CGDirectDisplayID>()
    private var knownMirrorSources: [CGDirectDisplayID: CGDirectDisplayID] = [:]
    /// Main thread only, like `NSScreen` it is read from.
    private var builtInScreenName: String?
    /// Keep a managed display's latest identified monitor across connection
    /// gaps, when CoreGraphics may answer zeroes or all ones for its display number.
    private var knownDisplayFingerprints: [CGDirectDisplayID: String] = [:]
    /// Only displays disabled by this process are restored when the feature
    /// is switched off. A display another app disabled is never changed
    /// without a direct click from the user.
    private var managedDisabledIDs = Set<CGDirectDisplayID>()
    /// A disabled display leaves even CoreGraphics' online list. Keep its
    /// last row for that monitor until an enable succeeds, so a transient active
    /// reading during sleep or an input change cannot take its button away.
    private var managedDisabledDisplays: [CGDirectDisplayID: BrightnessDisplay] = [:]
    private var running = false
    /// Permission reset removes only the two Accessibility event taps. The
    /// display routes, disabled-display journal and gamma state stay live so
    /// revoking permission cannot undo a user's current brightness setup.
    private var inputTapsSuspended = false
    private func tapsAreSuspended() -> Bool {
        keyThreadLock.withLock { inputTapsSuspended }
    }
    @Published private(set) var keyboardLightLevel: Float?
    private var keyboardNoticeWork: DispatchWorkItem?
    /// A drag folds into one write of its newest value, like the display
    /// sliders. Non-nil means a write is already scheduled.
    private var keyboardLevelWork: DispatchWorkItem?
    /// Set between the slider's begin and end events. Holds the level the
    /// light was at before the drag, which is what the switch brings back
    /// when the drag ends at 0 (nil inside when it started off).
    private var keyboardDragStart: Float??
    private var lastKeyboardLightLevel: Float = BrightnessSupport.defaultKeyboardLightLevel
    private var keyboardLightBridge: KeyboardLightBridge? { Self.sharedKeyboardLightBridge }
    private let displayBrightnessDecreaseHotkey = QuickToolHotkey(id: 59)
    private let displayBrightnessIncreaseHotkey = QuickToolHotkey(id: 60)
    private let keyboardBrightnessDecreaseHotkey = QuickToolHotkey(id: 57)
    private let keyboardBrightnessIncreaseHotkey = QuickToolHotkey(id: 58)
    /// Stale rebuilds (an unplug mid-scan) must not overwrite fresh state.
    private var rebuildGeneration = 0
    /// The topology a queued or running rebuild already covers. Opening the
    /// panel must not put the same slow monitor probe behind itself again.
    private var rebuildingTopology: BrightnessSupport.DisplayTopology?
    private var incompleteScans = 0

    private init() {
        SessionActivity.shared.onChange { [weak self] _ in self?.syncKeyTap() }
        displayBrightnessDecreaseHotkey.onPress = { [weak self] in
            self?.stepDisplayBrightness(delta: -BrightnessSupport.brightnessKeyStep)
        }
        displayBrightnessIncreaseHotkey.onPress = { [weak self] in
            self?.stepDisplayBrightness(delta: BrightnessSupport.brightnessKeyStep)
        }
        keyboardBrightnessDecreaseHotkey.onPress = { [weak self] in
            self?.stepKeyboardLight(direction: -1)
        }
        keyboardBrightnessIncreaseHotkey.onPress = { [weak self] in
            self?.stepKeyboardLight(direction: 1)
        }
    }

    func setKeyboardLightEnabled(_ enabled: Bool) {
        guard keyboardLightEnabled != nil, let keyboardLightBridge else { return }
        finishKeyboardLightDrag()
        if !enabled, let level = keyboardLightLevel, level > 0 {
            lastKeyboardLightLevel = level
        }
        let target = enabled
            ? BrightnessSupport.keyboardLightOnLevel(lastNonzero: lastKeyboardLightLevel)
            : 0
        guard keyboardLightBridge.setBrightness(target) else {
            refreshKeyboardLight()
            return
        }
        keyboardLightLevel = target
        keyboardLightEnabled = target > 0
        showKeyboardLightNotice(target)
    }

    /// Writes an absolute level, for the sliders in the panel and in Settings.
    /// The published value moves on the spot for a responsive slider; the
    /// write is folded so a drag reaches the keyboard once, with its newest
    /// value. The Quick toggles switch keeps to `setKeyboardLightEnabled`,
    /// which restores the last level rather than naming one.
    func setKeyboardLightLevel(_ level: Float) {
        guard keyboardLightEnabled != nil,
              let target = BrightnessSupport.sliderKeyboardLightLevel(level)
        else { return }
        keyboardLightLevel = target
        keyboardLightEnabled = target > 0
        // A step with no drag around it (VoiceOver, arrow keys) settles now.
        if keyboardDragStart == nil, target > 0 { lastKeyboardLightLevel = target }
        guard keyboardLevelWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.keyboardLevelWork = nil
            self.commitKeyboardLightLevel()
        }
        keyboardLevelWork = work
        // One frame of folding; a real throttle if a drag ever outruns the
        // private setter by more than this.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0, execute: work)
    }

    private func commitKeyboardLightLevel() {
        guard let target = keyboardLightLevel, let keyboardLightBridge else { return }
        guard keyboardLightBridge.setBrightness(target) else {
            refreshKeyboardLight()
            return
        }
        showKeyboardLightNotice(target)
    }

    /// The slider's own begin and end events bracket a drag. A pause while
    /// still holding it is not an end.
    func keyboardLightDragChanged(_ editing: Bool) {
        if editing {
            finishKeyboardLightDrag()
            let current = keyboardLightLevel
            keyboardDragStart = .some(current.flatMap { $0 > 0 ? $0 : nil })
        } else {
            finishKeyboardLightDrag()
        }
    }

    /// Settles the level the switch brings back: where the drag left it, or,
    /// if it went all the way off, the level held before the drag rather than
    /// whatever it passed on the way down. Anything else that takes over the
    /// light (the switch, a key step) calls this first.
    private func finishKeyboardLightDrag() {
        guard let start = keyboardDragStart else { return }
        keyboardDragStart = nil
        if let level = keyboardLightLevel, level > 0 {
            lastKeyboardLightLevel = level
        } else if let start {
            lastKeyboardLightLevel = start
        }
    }

    /// Reads this Mac's keyboard light when a surface that shows it opens.
    func refreshKeyboardLight() {
        // A read landing mid-drag would show the level the keyboard is still
        // catching up to, so the slider keeps its own value until the write lands.
        guard keyboardLevelWork == nil else { return }
        guard let level = keyboardLightBridge?.brightness(), level >= 0, level <= 1 else {
            keyboardLightLevel = nil
            keyboardLightEnabled = nil
            return
        }
        keyboardLightLevel = level
        if level > 0 { lastKeyboardLightLevel = level }
        keyboardLightEnabled = level > 0
    }

    func stepKeyboardLight(direction: Int) {
        guard AppFeature.brightness.isAvailable,
              UserDefaults.standard.bool(forKey: DefaultsKey.keyboardBrightnessShortcutsEnabled),
              direction != 0,
              let keyboardLightBridge,
              let current = keyboardLightLevel(using: keyboardLightBridge)
        else { return }
        finishKeyboardLightDrag()
        let target = BrightnessSupport.steppedKeyboardLightLevel(
            current: current, direction: direction)
        guard keyboardLightBridge.setBrightness(target) else {
            refreshKeyboardLight()
            return
        }
        keyboardLightLevel = target
        if target > 0 { lastKeyboardLightLevel = target }
        keyboardLightEnabled = target > 0
        showKeyboardLightNotice(target)
    }

    private func showKeyboardLightNotice(_ level: Float) {
        guard NotchSupport.routes(.keyboardLight), SessionActivity.shared.isActive,
              level.isFinite, (0...1).contains(level) else { return }
        NotchService.shared.showKeyboardLight(Double(level))
    }

    /// Observe native keys without consuming them. A bounded, coalesced read
    /// follows the system's own adjustment and never predicts a percentage.
    private func scheduleKeyboardLightNotice() {
        guard keyboardNoticeWork == nil, NotchSupport.routes(.keyboardLight),
              SessionActivity.shared.isActive, keyboardLightBridge != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.keyboardNoticeWork = nil
            guard NotchSupport.routes(.keyboardLight), SessionActivity.shared.isActive else { return }
            self.refreshKeyboardLight()
            if let level = self.keyboardLightLevel { self.showKeyboardLightNotice(level) }
        }
        keyboardNoticeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    /// Read at the press, not from the last value this app wrote. Control
    /// Center and ambient-light changes can move the backlight between two
    /// shortcut presses.
    private func keyboardLightLevel(using bridge: KeyboardLightBridge) -> Float? {
        let level = bridge.brightness()
        guard level >= 0, level <= 1 else {
            keyboardLightEnabled = nil
            return nil
        }
        return level
    }

    func syncWithPreferences() {
        let enabled = AppFeature.brightness.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.brightnessControlEnabled)
        if enabled {
            start()
        } else if running {
            stop(disablingControls: true)
        }

        // Speaker preference changes need discovery even on an unchanged dock.
        let rescan = stateLock.withLock {
            guard enabled, running else { return false }
            let speakers = wantsMonitorVolume
            guard BrightnessSupport.needsAudioScan(wanted: speakers, scanned: scannedAudio,
                                                   queued: audioScanQueued) else { return false }
            audioScanQueued = speakers
            return true
        }

        if !wantsMonitorVolume {
            stateLock.withLock { invalidateSpeakerRoutes(disablingControls: true) }
            cancelPendingAudio()
            var rows = displays
            var changed = false
            for index in rows.indices where rows[index].audio != nil {
                rows[index].audio = nil
                changed = true
            }
            if changed { displays = rows }
        }
        if rescan { refresh(force: true) }

        // Cancellation callbacks may have changed the service or its settings.
        if running && wantsMonitorVolume {
            installAudioOutputObserver()
        } else {
            removeAudioOutputObserver()
        }
        AppVolumeMixer.shared.refreshMonitorOutput()
        syncKeyTap()
        syncKeyboardBrightnessHotkeys()
        syncDisplayBrightnessHotkeys()
        PreciseVolumeRollerService.shared.syncWithPreferences()
    }

    private func syncDisplayBrightnessHotkeys() {
        let enabled = running && AppFeature.brightness.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.displayBrightnessShortcutsEnabled)
        let decrease = GlobalShortcutRole.displayBrightnessDecrease.savedShortcut
        let increase = GlobalShortcutRole.displayBrightnessIncrease.savedShortcut
        let decreaseConflicts = enabled && decrease.conflictsWithSystemShortcut
            && !SystemShortcutTakeover.isTakenOver(GlobalShortcutRole.displayBrightnessDecrease.storageKey)
        let increaseConflicts = enabled && increase.conflictsWithSystemShortcut
            && !SystemShortcutTakeover.isTakenOver(GlobalShortcutRole.displayBrightnessIncrease.storageKey)
        let decreaseRegistered = displayBrightnessDecreaseHotkey.sync(
            enabled: enabled && !decreaseConflicts, shortcut: decrease,
            storageKey: GlobalShortcutRole.displayBrightnessDecrease.storageKey)
        let increaseRegistered = displayBrightnessIncreaseHotkey.sync(
            enabled: enabled && !increaseConflicts, shortcut: increase,
            storageKey: GlobalShortcutRole.displayBrightnessIncrease.storageKey)
        displayBrightnessShortcutRegistrationFailed = decreaseConflicts || increaseConflicts
            || !(decreaseRegistered && increaseRegistered)
    }

    private func stepDisplayBrightness(delta: Double) {
        guard running, AppFeature.brightness.isAvailable, SessionActivity.shared.isActive else { return }
        let settings = UserDefaults.standard
        guard settings.bool(forKey: DefaultsKey.displayBrightnessShortcutsEnabled) else { return }

        let followsPointer = settings.bool(forKey: DefaultsKey.brightnessKeysEnabled)
        var pointerID: CGDirectDisplayID?
        if followsPointer {
            let point = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }),
                  let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return }
            pointerID = number.uint32Value
        }

        let eligible = Set(displays.compactMap { row in
            row.isActive && row.method != nil && !pendingDisplayIDs.contains(row.id) ? row.id : nil
        })
        guard let id = BrightnessSupport.shortcutDisplay(followsPointer: followsPointer, pointerDisplay: pointerID,
                                                         primaryDisplay: CGMainDisplayID(), eligible: eligible),
              let method = displays.first(where: { $0.id == id })?.method else { return }
        step(id, method: method, delta: keyStep.limited(delta),
             showOSD: settings.bool(forKey: DefaultsKey.brightnessOSDEnabled))
    }

    /// Read at each press, like the other key options.
    private var keyStep: BrightnessSupport.KeyStep {
        .sanitized(UserDefaults.standard.string(forKey: DefaultsKey.brightnessKeyStep))
    }

    private func syncKeyboardBrightnessHotkeys() {
        let enabled = AppFeature.brightness.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.keyboardBrightnessShortcutsEnabled)
            && keyboardLightBridge != nil
        let decreaseShortcut = GlobalShortcutRole.keyboardBrightnessDecrease.savedShortcut
        let increaseShortcut = GlobalShortcutRole.keyboardBrightnessIncrease.savedShortcut
        let decreaseConflicts = enabled && decreaseShortcut.conflictsWithSystemShortcut
            && !SystemShortcutTakeover.isTakenOver(GlobalShortcutRole.keyboardBrightnessDecrease.storageKey)
        let increaseConflicts = enabled && increaseShortcut.conflictsWithSystemShortcut
            && !SystemShortcutTakeover.isTakenOver(GlobalShortcutRole.keyboardBrightnessIncrease.storageKey)
        let decreaseRegistered = keyboardBrightnessDecreaseHotkey.sync(
            enabled: enabled && !decreaseConflicts, shortcut: decreaseShortcut,
            storageKey: GlobalShortcutRole.keyboardBrightnessDecrease.storageKey)
        let increaseRegistered = keyboardBrightnessIncreaseHotkey.sync(
            enabled: enabled && !increaseConflicts, shortcut: increaseShortcut,
            storageKey: GlobalShortcutRole.keyboardBrightnessIncrease.storageKey)
        keyboardBrightnessShortcutRegistrationFailed = decreaseConflicts || increaseConflicts
            || !(decreaseRegistered && increaseRegistered)
    }

    private func start() {
        guard !running else { return }
        running = true
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in
            self?.screensChanged()
        }
        screenUnlockObserver = observeScreenUnlock(in: DistributedNotificationCenter.default())
        installWakeObservers()
        refresh()
    }

    func stop(disablingControls: Bool = false) {
        stateLock.withLock {
            rebuildGeneration += 1
            invalidateSpeakerRoutes(disablingControls: disablingControls)
        }
        tearDownDisplayControls()
    }

    private func tearDownDisplayControls() {
        func cancel(_ item: inout DispatchWorkItem?) {
            item?.cancel()
            item = nil
        }

        // Keyboard work can exist even with display control off. Only the
        // permission reset owner may lift inputTapsSuspended.
        cancel(&keyboardNoticeWork)
        cancel(&keyboardLevelWork)
        keyboardDragStart = nil
        removeKeyTap()
        for hotkey in [displayBrightnessDecreaseHotkey, displayBrightnessIncreaseHotkey] {
            hotkey.unregister()
        }
        displayBrightnessShortcutRegistrationFailed = false
        guard running else { return }

        running = false
        systemRouteRechecks = .init()
        incompleteScans = 0
        removeFunctionKeyTap()
        removeAudioOutputObserver()
        if let token = screenObserver {
            NotificationCenter.default.removeObserver(token)
            screenObserver = nil
        }
        if let token = screenUnlockObserver {
            DistributedNotificationCenter.default().removeObserver(token)
            screenUnlockObserver = nil
        }
        removeWakeObservers()
        cancel(&rebuildDebounce)

        // Retire the scan and all readings as a unit before publishing empty rows.
        stateLock.withLock {
            rebuildingTopology = nil
            knownTopology.removeAll()
            knownActiveTopology.removeAll()
            knownMirrorSources.removeAll()
            routes.removeAll()
            pendingLevels.removeAll()
            systemWritesInFlight.removeAll()
            writeSequence = 0
            backlights = .init()
            lastApplied.removeAll()
            levelKnownAt.removeAll()
            speakerLevelRevisions.removeAll()
            scannedAudio = false
            audioScanQueued = nil
        }
        cancelPendingAudio()
        workQueue.async { [weak self] in
            self?.pendingSpeakerUnmutes.removeAll()
            self?.confirmedZeroUnmutes.removeAll()
        }
        ddcPendingSteps.removeAll()
        pendingDisplayIDs = []
        displayControlFailure = nil
        brightnessOSDSupported = false
        BrightnessOSD.teardown()
        if !displays.isEmpty { displays = [] }
        if !drawableDisplays.isEmpty { drawableDisplays = [] }

        // Wait for prior writes, reconfigure on main, then let the serial
        // queue restore the curves for the reconnected displays.
        let reconnect = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restoreManagedDisplays()
            self.workQueue.async { [weak self] in
                guard let self else { return }
                self.restoreAllGamma()
                self.ddcCommandEnds.removeAll()
                Self.log.log("brightness service stopped; displays and gamma restored")
            }
        }
        workQueue.async { DispatchQueue.main.async(execute: reconnect) }
    }

    private func publishDisplayNames(_ rows: [BrightnessDisplay], keys: [UInt32: String]) {
        let names = UserDefaults.standard.dictionary(forKey: DefaultsKey.brightnessDisplayNames) as? [String: String] ?? [:]
        let updated = rows.map { row in
            var row = row
            row.nameKey = row.isBuiltIn ? nil : keys[row.id]
            row.customName = row.nameKey.flatMap { names[$0] }
            return row
        }
        if displays != updated { displays = updated }
    }

    func renameDisplay(_ display: BrightnessDisplay, to input: String) {
        guard let key = display.nameKey,
              let index = displays.firstIndex(where: { $0.id == display.id && $0.nameKey == key }) else { return }
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var names = UserDefaults.standard.dictionary(forKey: DefaultsKey.brightnessDisplayNames) as? [String: String] ?? [:]
        names[key] = name.isEmpty ? nil : name
        UserDefaults.standard.set(names, forKey: DefaultsKey.brightnessDisplayNames)
        displays[index].customName = names[key]
    }

    /// Re-reads every display. Called when the panel section or the Settings
    /// page appears, so the sliders match changes made elsewhere (brightness
    /// keys, System Settings, the monitor's own buttons).
    func refresh(force: Bool = false) {
        guard running, !displayPowerIsSuspended else { return }
        let topology = Self.currentTopology()
        let previousDisplays = displays
        let generation = stateLock.withLock { () -> Int? in
            guard BrightnessSupport.shouldQueueRebuild(topology: topology, pending: rebuildingTopology,
                                                       force: force) else { return nil }
            rebuildGeneration += 1
            rebuildingTopology = topology
            return rebuildGeneration
        }
        guard let generation else { return }
        ddcRetry?.cancel()
        ddcRetry = nil

        // A mirrored panel can lose its screen. Keep its last localised name
        // in the immutable snapshot passed to the worker.
        func namesForRebuild() -> [CGDirectDisplayID: String] {
            var names = Self.localizedScreenNames()
            if let panel = names.keys.first(where: { CGDisplayIsBuiltin($0) != 0 }) {
                builtInScreenName = names[panel]
                return names
            }
            if let cached = builtInScreenName {
                for id in topology.online where CGDisplayIsBuiltin(id) != 0 { names[id] = cached }
            }
            return names
        }

        let names = namesForRebuild()
        workQueue.async { [weak self] in
            self?.rebuild(generation: generation, previousDisplays: previousDisplays, screenNames: names)
        }
    }

    /// The display names a person sees in System Settings, which is what the
    /// sliders are labelled with. `NSScreen` is main thread only while the
    /// rebuild runs on `workQueue`, so the whole set is read here and carried
    /// into the rebuild rather than looked up from it.
    private static func localizedScreenNames() -> [CGDirectDisplayID: String] {
        var names: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                             as? NSNumber)?.uint32Value else { continue }
            names[id] = screen.localizedName
        }
        return names
    }

    /// Moves one display's brightness. The published value updates on the
    /// spot for a responsive slider; the hardware write happens on the work
    /// queue, and a drag folds into one write of the newest value. A key
    /// step passes `smooth`, so a system display eases into it. A slider
    /// that shows the level itself passes `announces: false`.
    func setBrightness(_ value: Double, for id: CGDirectDisplayID, target: UUID? = nil,
                       showOSD: Bool = false, smooth: Bool = false, announces: Bool = true) {
        guard value.isFinite, !displayPowerIsSuspended,
              let index = displays.firstIndex(where: { $0.id == id }),
              let published = displays[index].brightnessTarget,
              target == nil || target == published else { return }
        let fingerprint = Self.displayFingerprint(id)
        guard stateLock.withLock({
            routes[id]?.target == published && routes[id]?.fingerprint == fingerprint
                && backlights.online[id] == fingerprint
        }) else { return }
        let clamped = min(max(value, 0), 1)
        // Notch presentation may reenter the service. Never hold the lock
        // across UI work, and check the owner again before queuing a write.
        let shownInNotch = announces && NotchService.shared.showBrightness(clamped)
        let schedule: Bool? = stateLock.withLock {
            guard routes[id]?.target == published, backlights.online[id] == fingerprint,
                  displays.indices.contains(index), displays[index].brightnessTarget == published else { return nil }
            writeSequence &+= 1
            pendingLevels[id] = PendingWrite(target: published, value: clamped,
                                             showOSD: showOSD && !shownInNotch,
                                             sequence: writeSequence, smooth: smooth)
            levelKnownAt[id] = Date()
            if drainScheduled { return false }
            drainScheduled = true
            return true
        }
        guard let schedule else { return }
        if displays[index].brightness != clamped { displays[index].brightness = clamped }
        guard schedule else { return }
        workQueue.async { [weak self] in
            self?.drainPendingLevels()
        }
    }

    // MARK: - Display power

    var displaySwitchingAvailable: Bool { DisplayConfigurationBridge.configureEnabled != nil }

    func isDisplayPending(_ id: CGDirectDisplayID) -> Bool {
        pendingDisplayIDs.contains(id)
    }

    func canToggleDisplay(_ display: BrightnessDisplay) -> Bool {
        guard displaySwitchingAvailable, !isDisplayPending(display.id) else { return false }
        guard display.isActive else { return true }
        return BrightnessSupport.canDisableDisplay(drawableDisplayIDs: drawableDisplays,
                                                  target: display.id)
    }

    /// Enables or disables one connected display without changing the saved
    /// system arrangement. The transaction is app-only and never overwrites
    /// the user's saved display configuration.
    func toggleDisplay(_ display: BrightnessDisplay) {
        let id = display.id
        guard !isDisplayPending(id) else { return }
        guard displaySwitchingAvailable else {
            displayControlFailure = .unavailable
            return
        }

        // Use the same safety rule for the snapshot and for the worker's
        // live check. Resolving virtual displays must happen outside the lock.
        @Sendable func canSwitchOff(_ topology: BrightnessSupport.DisplayTopology) -> Bool {
            let usable = Self.drawableDisplayIDs(online: topology.online, active: topology.active)
            return BrightnessSupport.canDisableDisplay(drawableDisplayIDs: usable, target: id)
        }

        if display.isActive {
            let snapshot = stateLock.withLock {
                BrightnessSupport.DisplayTopology(online: knownTopology, active: knownActiveTopology)
            }
            guard canSwitchOff(snapshot) else {
                displayControlFailure = .lastActive
                return
            }
        }

        displayControlFailure = nil
        pendingDisplayIDs.insert(id)
        stateLock.withLock { speakerReads[id] = nil }
        workQueue.async { [weak self] in
            guard let self else { return }
            if display.isActive && !canSwitchOff(Self.currentTopology()) {
                self.finishDisplayToggle(id: id, enabled: false, failure: .lastActive)
                return
            }

            // The worker owns gamma. A reused display number alone cannot
            // identify the panel whose original curve should be restored.
            if display.isActive, let baseline = self.gammaBaselines[id],
               !baseline.needsVerification,
               baseline.fingerprint == Self.displayFingerprint(display.id) {
                CGSetDisplayTransferByTable(id, baseline.count, baseline.red, baseline.green, baseline.blue)
            }

            DispatchQueue.main.async { [weak self] in
                self?.commitDisplayToggle(display, enabled: !display.isActive)
            }
        }
    }

    /// Second half of `toggleDisplay`, on the main thread: the display
    /// reconfiguration and the bookkeeping that follows it.
    private func commitDisplayToggle(_ display: BrightnessDisplay, enabled: Bool) {
        let id = display.id
        if !enabled {
            let live = Self.currentTopology()
            let drawable = Self.drawableDisplayIDs(online: live.online, active: live.active)
            guard BrightnessSupport.canDisableDisplay(drawableDisplayIDs: drawable, target: id) else {
                finishDisplayToggle(id: id, enabled: false, failure: .lastActive)
                return
            }
        }

        let fingerprint = display.isBuiltIn ? nil : Self.restorationDisplayFingerprint(id)
        let externalTap = enabled && !display.isBuiltIn && !stateLock.withLock { managedDisabledIDs.contains(id) }
        let requested = externalTap ? display.restorationFingerprint : nil
        var mayRetry = !externalTap
        func validate() -> BrightnessSupport.DisplayConfigurationResult {
            if !enabled { return .success }
            if !externalTap { return discardReplacedDisplay(id) ? .changedDisplay : .success }
            let connected = Self.currentTopology().online
            guard connected.contains(id) else { return .changedDisplay }
            guard let requested else {
                return Self.restorationDisplayFingerprint(id) == nil ? .success : .changedDisplay
            }
            mayRetry = canRestoreDisplay(id, matching: requested, online: connected)
            return Self.displayFingerprint(id) == requested ? .success : .changedDisplay
        }

        // Journal before requesting power off. Defaults observers can enter
        // the panel synchronously, so all journal changes stay outside the lock.
        if !enabled { Self.rememberDisplaySwitchedOff(id, fingerprint: fingerprint) }
        let outcome = Self.configureDisplay(id, enabled: enabled, validate: validate)
        if outcome == .success {
            stateLock.withLock {
                if let fingerprint { knownDisplayFingerprints[id] = fingerprint }
                pendingLevels[id] = nil
                if enabled {
                    managedDisabledIDs.remove(id)
                    managedDisabledDisplays[id] = nil
                    knownActiveTopology.insert(id)
                } else {
                    var row = display
                    row.isActive = false
                    row.method = nil
                    row.restorationFingerprint = fingerprint
                    managedDisabledDisplays[id] = row
                    managedDisabledIDs.insert(id)
                    knownActiveTopology.remove(id)
                }
            }
            deferredRestoration.record(id, result: .success)
            syncLidObserver()
            if enabled && !externalTap { Self.forgetDisplaySwitchedOff(id) }
            finishDisplayToggle(id: id, enabled: enabled, failure: nil)
            return
        }

        if enabled {
            // An ambiguous external tap grants permission only for this transaction.
            let deferRequest = mayRetry && outcome != .changedDisplay
            if deferRequest { deferredRestoration.keep(id, externalFingerprint: requested) }
            deferredRestoration.record(id, result: deferRequest ? outcome : .changedDisplay)
            if outcome == .changedDisplay { refresh(force: true) }
            syncLidObserver()
        } else {
            Self.forgetDisplaySwitchedOff(id)
        }
        finishDisplayToggle(id: id, enabled: enabled, failure: outcome == .closedLid ? .closedLid : .failed)
    }

    private func finishDisplayToggle(id: CGDirectDisplayID, enabled: Bool,
                                     failure: DisplayControlFailure?) {
        let finish = { [weak self] in
            guard let self else { return }
            self.pendingDisplayIDs.remove(id)
            self.displayControlFailure = failure
            if failure == nil, let index = self.displays.firstIndex(where: { $0.id == id }) {
                self.displays[index].isActive = enabled
                if !enabled { self.displays[index].method = nil }
                // Ownership changed even if macOS briefly reports the same
                // topology. Invalidate probes started before this transaction.
                self.refresh(force: true)
            }
        }
        // Publish a main-thread transaction before queued lid recovery can
        // succeed, otherwise its old failure could overwrite that success.
        if Thread.isMainThread { finish() } else { DispatchQueue.main.async(execute: finish) }
    }

    /// The active list can include virtual devices with no picture a person
    /// can use. Those must not hide a stranded physical display.
    private static func drawableDisplayIDs(online: Set<CGDirectDisplayID>,
                                           active: Set<CGDirectDisplayID>) -> Set<CGDirectDisplayID> {
        let virtual = Set(online.filter {
            displayInfoDictionary($0)?["kCGDisplayIsVirtualDevice"] as? Bool ?? false
        })
        return BrightnessSupport.drawableDisplayIDs(
            onlineDisplayIDs: online, activeDisplayIDs: active, virtualDisplayIDs: virtual)
    }

    /// Switches one display on or off inside a display reconfiguration
    /// transaction. **Main thread only.** CoreGraphics runs a
    /// reconfiguration's callbacks inline on whichever thread drives the
    /// transaction, and in this process those callbacks are AppKit's: they
    /// rebuild `NSScreen` and post the screen-parameters notification, which
    /// is main-thread work. Driven from the work queue they run off the main
    /// thread while the main thread is itself inside CoreGraphics asking for
    /// the display list, and neither side can finish, so the app freezes with
    /// nothing left that can end it (issue #747). A caller on the wrong
    /// thread is refused and logged rather than allowed to hang.
    private static func configureDisplay(
        _ id: CGDirectDisplayID, enabled: Bool,
        validate: () -> BrightnessSupport.DisplayConfigurationResult = { .success }
    ) -> BrightnessSupport.DisplayConfigurationResult {
        guard Thread.isMainThread else {
            log.error("refused to reconfigure display \(id) off the main thread")
            return .failed
        }
        guard let setEnabled = DisplayConfigurationBridge.configureEnabled else { return .failed }
        let builtIn = CGDisplayIsBuiltin(id) != 0
        let lid = enabled ? lidClosed() : nil
        guard BrightnessSupport.canConfigureDisplay(enabled: enabled, isBuiltIn: builtIn, lidClosed: lid)
        else { return .closedLid }

        // Identity can change even during the lid read. A veto owns no transaction.
        switch validate() {
        case .success: break
        case let refusal: return refusal
        }
        var transaction: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&transaction)
        guard begin == .success, let transaction else {
            log.error("display \(id) enabled=\(enabled): transaction did not begin (\(begin.rawValue))")
            return .failed
        }

        // Completion consumes the transaction even on failure. Only a rejected
        // edit still belongs to us and needs cancellation.
        let status = setEnabled(transaction, id, enabled)
        if status == 0 {
            let result = CGCompleteDisplayConfiguration(transaction, .forAppOnly)
            if result == .success { return .success }
            log.error("display \(id) enabled=\(enabled): transaction did not complete (\(result.rawValue))")
        } else {
            CGCancelDisplayConfiguration(transaction)
            log.error("display \(id) enabled=\(enabled): change refused (\(status))")
        }
        return .failed
    }

    static func lidClosed() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                  IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString,
                                              kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool
    }

    /// These requests outlive the brightness feature, but never the app.
    private func restoreDisplay(_ id: CGDirectDisplayID) -> BrightnessSupport.DisplayConfigurationResult {
        func validateOwner() -> BrightnessSupport.DisplayConfigurationResult {
            // A disabled panel may be anonymous. An explicit external request,
            // however, requires positive identification on this connection.
            guard let request = deferredRestoration.externalRequest(for: id) else {
                return discardReplacedDisplay(id) ? .changedDisplay : .success
            }
            let online = Self.currentTopology().online
            switch request {
            case .invalidated:
                return .changedDisplay
            case .waiting(let expected):
                guard canRestoreDisplay(id, matching: expected, online: online) else { return .changedDisplay }
                guard online.contains(id), let live = Self.restorationDisplayFingerprint(id) else { return .failed }
                if BrightnessSupport.DeferredDisplayRestoration.missingSerial(live, for: expected) {
                    return .failed
                }
                return live == expected ? .success : .changedDisplay
            }
        }

        let result = Self.configureDisplay(id, enabled: true, validate: validateOwner)
        deferredRestoration.record(id, result: result)
        syncLidObserver()
        if result == .success { displayControlFailure = nil }
        return result
    }

    private func canRestoreDisplay(_ id: CGDirectDisplayID, matching requested: String,
                                   online: Set<CGDirectDisplayID>) -> Bool {
        // Check both the live connections and conflicts seen by discovery.
        guard !online.contains(where: {
            $0 != id && Self.restorationDisplayFingerprint($0) == requested
        }) else { return false }
        return stateLock.withLock {
            backlights.canReconnect(requested)
                && !BrightnessSupport.DeferredDisplayRestoration.conflicts(
                    id, with: requested, in: knownDisplayFingerprints)
        }
    }

    private func syncLidObserver() {
        // Recovery can outlive normal operation. In that case a wake must
        // still retry failures even when no lid event arrives.
        let recovering = !deferredRestoration.ids.isEmpty
        if running || recovering {
            installWakeObservers()
        } else {
            removeWakeObservers()
        }

        switch (recovering, lidNotificationPort) {
        case (false, let port):
            if lidNotification != 0 {
                IOObjectRelease(lidNotification)
                lidNotification = 0
            }
            if let port {
                IONotificationPortDestroy(port)
                lidNotificationPort = nil
            }
        case (true, .some):
            return
        case (true, .none):
            let match = IOServiceMatching("IOPMrootDomain")
            let domain = IOServiceGetMatchingService(kIOMainPortDefault, match)
            guard domain != 0 else { return }
            defer { IOObjectRelease(domain) }
            guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
            let context = Unmanaged.passUnretained(self).toOpaque()
            let status = IOServiceAddInterestNotification(
                port, domain, kIOGeneralInterest, { pointer, _, _, _ in
                    guard let pointer else { return }
                    let owner = Unmanaged<BrightnessService>.fromOpaque(pointer).takeUnretainedValue()
                    DispatchQueue.main.async { [weak owner] in owner?.restoreDeferredDisplays() }
                }, context, &lidNotification)
            if status == KERN_SUCCESS {
                lidNotificationPort = port
                IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
                // Cover a lid opening between the refused restore and subscription.
                DispatchQueue.main.async { [weak self] in self?.restoreDeferredDisplays() }
            } else {
                IONotificationPortDestroy(port)
                Self.log.error("could not observe deferred display restoration: \(status)")
            }
        }
    }

    private func restoreDeferredDisplays(retryFailures: Bool = false) {
        guard !displayPowerIsSuspended else { return }
        for id in deferredRestoration.candidates(lidClosed: Self.lidClosed(),
                                                 retryFailures: retryFailures) {
            let unmanaged = deferredRestoration.externalRequest(for: id) != nil
            guard restoreDisplay(id) == .success else { continue }
            if !unmanaged {
                stateLock.lock()
                managedDisabledIDs.remove(id)
                managedDisabledDisplays.removeValue(forKey: id)
                stateLock.unlock()
                Self.forgetDisplaySwitchedOff(id)
            }
            refresh(force: true)
        }
    }

    private static func activeDisplayIDs() -> Set<CGDirectDisplayID> {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return Set(ids.prefix(Int(count)))
    }

    /// Active counts the displays mirroring an active one, which the active
    /// list leaves out (see `BrightnessSupport.participatingDisplayIDs`).
    private static func topology(online: Set<CGDirectDisplayID>) -> BrightnessSupport.DisplayTopology {
        let mirrorSources = Dictionary(uniqueKeysWithValues: online.compactMap { id in
            let source = CGDisplayMirrorsDisplay(id)
            return source == kCGNullDirectDisplay ? nil : (id, source)
        })
        return BrightnessSupport.DisplayTopology(
            online: online,
            active: BrightnessSupport.participatingDisplayIDs(
                activeDisplayIDs: activeDisplayIDs(), mirrorSources: mirrorSources),
            mirrorSources: mirrorSources)
    }

    private static func currentTopology() -> BrightnessSupport.DisplayTopology {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &count)
        return topology(online: Set(ids.prefix(Int(count))))
    }

    /// Callers hold the state lock. Discovery is an observation, not a
    /// completed enable: a disabled display can appear active briefly while
    /// macOS rebuilds its connections. An enable or a different physical
    /// monitor retires its saved row.
    private func recordDiscoveredTopology(online: Set<CGDirectDisplayID>,
                                          active: Set<CGDirectDisplayID>,
                                          mirrorSources: [CGDirectDisplayID: CGDirectDisplayID],
                                          fingerprints: [CGDirectDisplayID: String] = [:]) {
        knownTopology = online
        knownActiveTopology = active
        knownMirrorSources = mirrorSources

        // Preserve missing identities only while online or awaiting recovery.
        let retained = online.union(managedDisabledIDs)
        knownDisplayFingerprints = knownDisplayFingerprints.filter { retained.contains($0.key) }
        var replacements: [CGDirectDisplayID] = []
        for (id, fingerprint) in fingerprints {
            knownDisplayFingerprints[id] = fingerprint
            if let saved = managedDisabledDisplays[id]?.restorationFingerprint, saved != fingerprint {
                replacements.append(id)
            }
        }
        deferredRestoration.observe(fingerprints)

        // Recheck ownership on main after leaving the caller's locked section.
        guard !replacements.isEmpty else { return }
        DispatchQueue.main.async { [weak self, replacements] in
            for id in replacements { _ = self?.discardReplacedDisplay(id) }
        }
    }

    /// Main thread only, before any recovery transaction. Recheck the current
    /// owner so queued discovery cannot discard a newer explicit disable.
    private func discardReplacedDisplay(_ id: CGDirectDisplayID) -> Bool {
        let fingerprint = Self.restorationDisplayFingerprint(id)
        stateLock.lock()
        if let fingerprint { knownDisplayFingerprints[id] = fingerprint }
        guard let original = managedDisabledDisplays[id]?.restorationFingerprint,
              let current = knownDisplayFingerprints[id], original != current else {
            stateLock.unlock()
            return false
        }
        managedDisabledIDs.remove(id)
        managedDisabledDisplays.removeValue(forKey: id)
        stateLock.unlock()
        deferredRestoration.record(id, result: .success)
        Self.forgetDisplaySwitchedOff(id)
        syncLidObserver()
        displays.removeAll { $0.id == id && $0.restorationFingerprint == original }
        return true
    }

    /// AppKit gives termination hooks only a brief synchronous window. Put
    /// every dimmed picture back first, queued behind any operation already in
    /// flight: leaving one behind is the difference between quitting the app
    /// and a screen that stays dark with nothing left running to explain it.
    /// The reconfigurations then run here, on the main thread AppKit calls
    /// this from, which is where they have to run anyway (see
    /// `configureDisplay`).
    func restoreDisplaysBeforeTermination() {
        endingSpeakerReads = true
        stateLock.withLock { speakerReads.removeAll() }
        workQueue.sync { restoreAllGamma() }
        restoreManagedDisplays()
    }

    /// Switches every display this process disabled back on. Main thread only,
    /// like every other reconfiguration here.
    private func restoreManagedDisplays() {
        stateLock.lock()
        let ids = managedDisabledIDs
        stateLock.unlock()
        for id in ids {
            deferredRestoration.keep(id)
            guard restoreDisplay(id) == .success else { continue }
            stateLock.lock()
            managedDisabledIDs.remove(id)
            managedDisabledDisplays.removeValue(forKey: id)
            stateLock.unlock()
            Self.forgetDisplaySwitchedOff(id)
        }
    }

    /// Restores only curves this app dimmed, skipping any display number that
    /// now belongs to a different monitor. Runs on the work queue.
    private func restoreAllGamma() {
        for id in dimmedDisplays {
            guard let baseline = gammaBaselines[id], !baseline.needsVerification,
                  Self.displayFingerprint(id) == baseline.fingerprint else { continue }
            CGSetDisplayTransferByTable(id, baseline.count, baseline.red,
                                        baseline.green, baseline.blue)
            Self.log.log("restored gamma baseline for display \(id)")
        }
        gammaBaselines = [:]
        dimmedDisplays = []
    }

    // MARK: - Displays switched off by this app

    /// A display switched off here disappears from the system entirely, and
    /// the row offering to switch it back on lived only in memory. If the app
    /// went away without putting it back, whether by a crash or by being
    /// forced to quit, the only way left was to unplug the screen. The
    /// intention is written down instead, and honoured on the next start.
    private static func rememberDisplaySwitchedOff(_ id: CGDirectDisplayID, fingerprint: String?) {
        let defaults = UserDefaults.standard
        var fingerprints = defaults.dictionary(forKey: DefaultsKey.displaysSwitchedOffFingerprints)
            as? [String: String] ?? [:]
        fingerprints[String(id)] = fingerprint
        // Save identity first, before the display transaction can make it
        // unavailable. A crash before writing the id cannot disable a display.
        if fingerprints.isEmpty {
            defaults.removeObject(forKey: DefaultsKey.displaysSwitchedOffFingerprints)
        } else {
            defaults.set(fingerprints, forKey: DefaultsKey.displaysSwitchedOffFingerprints)
        }
        var stored = defaults.array(forKey: DefaultsKey.displaysSwitchedOff) as? [Int] ?? []
        if !stored.contains(Int(id)) { stored.append(Int(id)) }
        defaults.set(stored, forKey: DefaultsKey.displaysSwitchedOff)
    }

    private static func forgetDisplaySwitchedOff(_ id: CGDirectDisplayID) {
        let defaults = UserDefaults.standard
        let stored = defaults.array(forKey: DefaultsKey.displaysSwitchedOff) as? [Int] ?? []
        let remaining = stored.filter { $0 != Int(id) }
        if remaining.isEmpty {
            defaults.removeObject(forKey: DefaultsKey.displaysSwitchedOff)
            defaults.removeObject(forKey: DefaultsKey.displaysSwitchedOffFingerprints)
        } else {
            defaults.set(remaining, forKey: DefaultsKey.displaysSwitchedOff)
            var fingerprints = defaults.dictionary(forKey: DefaultsKey.displaysSwitchedOffFingerprints)
                as? [String: String] ?? [:]
            fingerprints.removeValue(forKey: String(id))
            if fingerprints.isEmpty {
                defaults.removeObject(forKey: DefaultsKey.displaysSwitchedOffFingerprints)
            } else {
                defaults.set(fingerprints, forKey: DefaultsKey.displaysSwitchedOffFingerprints)
            }
        }
    }

    /// Launch creates the service for recovery only when the saved list contains
    /// a valid display ID, even if display controls are no longer installed.
    static var hasDisplaysToRestore: Bool {
        BrightnessSupport.hasDisplaysToRestore(
            stored: UserDefaults.standard.array(forKey: DefaultsKey.displaysSwitchedOff) as? [Int])
    }

    /// Recovers displays a previous run left off, using the identity saved
    /// before the connection disappeared. Called at startup on main, before
    /// display work. A display that cannot be switched back on yet keeps its
    /// power-on control and is tried again when the screens wake.
    func restoreDisplaysLeftOff() {
        let defaults = UserDefaults.standard
        let stored = defaults.array(forKey: DefaultsKey.displaysSwitchedOff) as? [Int] ?? []
        let ids = stored.compactMap(BrightnessSupport.restorableDisplayID)
        guard !ids.isEmpty, DisplayConfigurationBridge.configureEnabled != nil else { return }
        let saved = defaults.dictionary(forKey: DefaultsKey.displaysSwitchedOffFingerprints)
            as? [String: String] ?? [:]

        func prepareRecovery(_ id: CGDirectDisplayID) {
            // Capture live identity separately from the saved owner. On a retry
            // preserve the original row even if the monitor now reports less.
            let current = Self.restorationDisplayFingerprint(id)
            let info = Self.displayInfoDictionary(id)
            let row = BrightnessDisplay(
                id: id, name: Self.displayName(id, info: info, screenNames: [:]),
                isBuiltIn: CGDisplayIsBuiltin(id) != 0, method: nil, isActive: false,
                brightness: 1, readable: false, restorationFingerprint: saved[String(id)])
            stateLock.withLock {
                if let current { knownDisplayFingerprints[id] = current }
                managedDisabledIDs.insert(id)
                if managedDisabledDisplays[id] == nil { managedDisabledDisplays[id] = row }
            }
            deferredRestoration.keep(id)
        }

        for id in ids {
            prepareRecovery(id)
            guard restoreDisplay(id) == .success else { continue }
            stateLock.withLock {
                managedDisabledIDs.remove(id)
                managedDisabledDisplays.removeValue(forKey: id)
            }
            Self.forgetDisplaySwitchedOff(id)
        }
    }

    // MARK: - Brightness keys (follow the pointer)

    private func syncKeyTap() {
        guard !tapsAreSuspended() else { return }
        let defaults = UserDefaults.standard
        let wantsKeyRouting = defaults.bool(forKey: DefaultsKey.brightnessKeysEnabled)
        // An island away in full screen, or set to stay hidden until hover
        // without showing activity, shows no notices while closed, so its
        // keys keep the system's own feedback. The plain key tap runs on its
        // own thread and keeps this sample; the island asks for a new one
        // when full screen hides it.
        let wantsBrightnessOSD = BrightnessSupport.overlayReplacesNative(
            overlayEnabled: defaults.bool(forKey: DefaultsKey.brightnessOSDEnabled),
            islandRoutes: NotchSupport.routes(.brightness),
            islandShowsNotices: NotchService.shared.acceptsSystemFeedback
                && !NotchSupport.hidesNoticesUntilHover(in: defaults)) && brightnessOSDSupported
        let wantsKeyboardLight = NotchSupport.routes(.keyboardLight) && keyboardLightBridge != nil
        if !wantsKeyboardLight || !SessionActivity.shared.isActive {
            keyboardNoticeWork?.cancel(); keyboardNoticeWork = nil
        }
        let keyStep = self.keyStep
        let wantsFinerSteps = keyStep != .standard
        let wanted = SessionActivitySupport.tapShouldRun(
            featureWanted: (running && (wantsKeyRouting || wantsBrightnessOSD || wantsFinerSteps))
                || wantsKeyboardLight,
            accessibilityGranted: AXIsProcessTrusted(),
            sessionIsActive: SessionActivity.shared.isActive)
        if wanted { installKeyTap() } else { removeKeyTap() }
        // Other keyboards send brightness as plain key presses. Their
        // keystroke tap is only earned when this app answers a brightness key
        // instead of the system: the pointer decides the target, an overlay
        // or the island stands in for the system's own, or a finer step.
        if wanted, running, BrightnessSupport.answersPlainBrightnessKeys(followsPointer: wantsKeyRouting,
                                                                          overlayReplacesNative: wantsBrightnessOSD,
                                                                          finerSteps: wantsFinerSteps) {
            let hotKeys = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
                .dictionary(forKey: "AppleSymbolicHotKeys")
            let adjusts = BrightnessSupport.functionKeysAdjustBrightness(symbolicHotKeys: hotKeys)
            let overlayReplaces = wantsBrightnessOSD
            let systemTarget = systemKeyTarget?.id
            keyThreadLock.withLock {
                functionKeysAdjustBrightness = adjusts
                overlayReplacesNativeOSD = overlayReplaces
                functionKeysFollowPointer = wantsKeyRouting
                functionKeySystemTarget = systemTarget
                functionKeyStep = keyStep
            }
            installFunctionKeyTap()
        } else {
            removeFunctionKeyTap()
        }
    }

    /// The display the system's own brightness keys move: the built-in panel,
    /// or in clamshell mode a display on the same system pipeline.
    private var systemKeyTarget: BrightnessDisplay? {
        displays.first(where: { $0.isBuiltIn && $0.isActive && $0.method == .system })
            ?? displays.first(where: { $0.isActive && $0.method == .system })
    }

    private func installKeyTap() {
        guard !tapsAreSuspended(), keyTap == nil else { return }
        let systemDefined = CGEventType(rawValue: CleaningSystemKeyEvent.systemDefinedEventTypeRawValue)!
        let callback: MainHandledTap.Callback = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<BrightnessService>.fromOpaque(userInfo).takeUnretainedValue()
            return service.handleKeyEvent(type: type, event: event)
        }
        guard let tap = MainHandledTap.create(tap: .cgSessionEventTap,
                                              place: .headInsertEventTap,
                                              options: .defaultTap,
                                              eventsOfInterest: CGEventMask(1 << systemDefined.rawValue),
                                              callback: callback,
                                              userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return }
        keyTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        keyTapSource = source
        MainHandledTap.serve(source)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func removeKeyTap() {
        guard let tap = keyTap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        MainHandledTap.retire(tap, source: keyTapSource)
        keyTapSource = nil
        keyTap = nil
        keyOwnership = BrightnessSupport.BrightnessKeyOwnership()
        swallowedMediaKeys.removeAll()
    }

    // MARK: - Brightness keys on other keyboards

    /// Stops only the media-key and ordinary-function-key event taps before a
    /// permission reset. This intentionally leaves display routes, observers,
    /// OSD state, disabled displays and gamma curves untouched. The guard
    /// keeps session/rebuild callbacks from bringing either tap back while
    /// the reset is in progress. MUST run on the main thread.
    func suspendInputTaps() {
        keyThreadLock.withLock { inputTapsSuspended = true }
        removeKeyTap()
        removeFunctionKeyTap()
    }

    /// Ends the reset-only guard after TCC work has completed (or an
    /// uninstall aborts before TCC is touched), then lets the normal
    /// preference and permission checks decide whether to reinstall the taps.
    /// MUST run on the main thread.
    func resumeInputTaps() {
        keyThreadLock.withLock { inputTapsSuspended = false }
        syncKeyTap()
    }

    private func installFunctionKeyTap() {
        let thread = keyThreadLock.withLock { () -> Thread? in
            guard !inputTapsSuspended else { return nil }
            if functionKeyThread != nil {
                if shouldStopFunctionKeyThread { pendingFunctionKeyRestart = true }
                return nil
            }
            shouldStopFunctionKeyThread = false
            pendingFunctionKeyRestart = false
            let thread = Thread { [weak self] in self?.runFunctionKeyTap() }
            thread.name = "YQUtilities Brightness Keys"
            thread.qualityOfService = .userInteractive
            functionKeyThread = thread
            return thread
        }
        thread?.start()
    }

    private func removeFunctionKeyTap() {
        let snapshot = keyThreadLock.withLock {
            () -> (runLoop: CFRunLoop?, tap: CFMachPort?, threadExists: Bool) in
            shouldStopFunctionKeyThread = true
            pendingFunctionKeyRestart = false
            swallowedKeyCodes.removeAll()
            return (functionKeyRunLoop, functionKeyTap, functionKeyThread != nil)
        }
        if let tap = snapshot.tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoop = snapshot.runLoop {
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                CFRunLoopStop(runLoop)
            }
            CFRunLoopWakeUp(runLoop)
        } else if !snapshot.threadExists {
            keyThreadLock.withLock {
                shouldStopFunctionKeyThread = false
                functionKeyThread = nil
            }
        }
    }

    private func runFunctionKeyTap() {
        autoreleasepool {
            let loop = CFRunLoopGetCurrent()
            let stopped = keyThreadLock.withLock {
                functionKeyRunLoop = loop
                return shouldStopFunctionKeyThread || inputTapsSuspended
            }
            // A failed creation clears the slot but must not spin up another attempt.
            var allowRestart = true
            defer {
                if clearFunctionKeyThread(), allowRestart { installFunctionKeyTap() }
            }
            guard !stopped else { return }

            let callback: CGEventTapCallBack = { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<BrightnessService>.fromOpaque(context).takeUnretainedValue()
                return owner.routeFunctionKey(type: type, event: event)
            }
            let keys: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                              options: .defaultTap, eventsOfInterest: keys,
                                              callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque())
            else {
                allowRestart = false
                return
            }

            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(loop, source, .commonModes)
            defer {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFRunLoopRemoveSource(loop, source, .commonModes)
                CFMachPortInvalidate(tap)
            }
            // Publish and enable together so a stop during creation wins.
            let started = keyThreadLock.withLock {
                guard !shouldStopFunctionKeyThread, !inputTapsSuspended else { return false }
                functionKeyTap = tap
                CGEvent.tapEnable(tap: tap, enable: true)
                return true
            }
            if started { CFRunLoopRun() }
        }
    }

    private func clearFunctionKeyThread() -> Bool {
        keyThreadLock.withLock {
            let restart = pendingFunctionKeyRestart
            functionKeyTap = nil
            functionKeyRunLoop = nil
            functionKeyThread = nil
            shouldStopFunctionKeyThread = false
            pendingFunctionKeyRestart = false
            swallowedKeyCodes.removeAll()
            return restart
        }
    }

    /// Runs on the tap thread. The window server holds every keystroke in the
    /// session until this returns, so anything that is not one of the four
    /// brightness codes leaves immediately, and nothing here reads state that
    /// belongs to the main thread: the target display comes from the display
    /// server and the route from behind the state lock.
    private func routeFunctionKey(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let shouldSync = keyThreadLock.withLock { () -> Bool in
                guard SessionActivity.shared.isActive, AXIsProcessTrusted(),
                      !shouldStopFunctionKeyThread, let tap = functionKeyTap else {
                    return true
                }
                guard !inputTapsSuspended else { return false }
                // Keep the lock through the enable so a main-thread suspend
                // cannot disable the tap and then lose a race to re-enable it.
                CGEvent.tapEnable(tap: tap, enable: true)
                return false
            }
            if shouldSync {
                DispatchQueue.main.async { [weak self] in self?.syncKeyTap() }
            }
            return Unmanaged.passUnretained(event)
        }
        let original = Unmanaged.passUnretained(event)
        guard !tapsAreSuspended(), type == .keyDown || type == .keyUp else { return original }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        guard BrightnessSupport.isBrightnessKeyCode(keyCode) else { return original }
        let isRepeat = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let (action, adjusts, keyStep) = keyThreadLock.withLock {
            let action = BrightnessSupport.keyDisposition(for: keyCode, down: type == .keyDown,
                                                          repeated: isRepeat, captured: &swallowedKeyCodes)
            return (action, functionKeysAdjustBrightness, functionKeyStep)
        }
        switch action {
        case .consume: return nil
        case .forward: return original
        case .decide: break
        }
        let modifiers = event.flags.intersection([.maskCommand, .maskControl,
                                                  .maskAlternate, .maskShift])
        guard let press = BrightnessSupport.brightnessFunctionKeyEvent(
            keyCode: keyCode,
            isKeyDown: true,
            isRepeat: isRepeat,
            hasModifiers: !modifiers.isEmpty,
            functionKeysAdjustBrightness: adjusts)
        else { return isRepeat ? nil : original }

        func destination() -> (CGDirectDisplayID, Route)? {
            let (pointing, native, overlay) = keyThreadLock.withLock {
                (functionKeysFollowPointer, functionKeySystemTarget, overlayReplacesNativeOSD)
            }
            var pointer: CGDirectDisplayID = 0
            var count: UInt32 = 0
            if pointing {
                guard CGGetDisplaysWithPoint(event.location, 1, &pointer, &count) == .success, count > 0 else { return nil }
            }
            guard let id = BrightnessSupport.plainKeyTarget(followsPointer: pointing, pointerDisplay: pointer,
                                                            systemTarget: native),
                  let route = stateLock.withLock({ routes[id] }) else { return nil }
            if route.method != .system { return pointing ? (id, route) : nil }
            guard BrightnessSupport.stepsSystemRoutedDisplay(followsPointer: pointing,
                                                            displayIsBuiltIn: CGDisplayIsBuiltin(id) != 0,
                                                            overlayReplacesNative: overlay),
                  BrightnessBridge.setBrightness != nil else { return nil }
            return (id, route)
        }

        let deliver: () -> Void
        if let (id, route) = destination() {
            deliver = { [weak self] in self?.applyKeyStep(press, to: id, method: route.method) }
        } else if let count = keyStep.systemQuarterSteps {
            deliver = { Self.postSystemQuarterSteps(increase: press.delta > 0, count: count) }
        } else {
            return isRepeat ? nil : original
        }
        keyThreadLock.withLock { _ = swallowedKeyCodes.insert(keyCode) }
        DispatchQueue.main.async { deliver() }
        return nil
    }

    /// The actual step, always on the main thread, shared by both key paths.
    private func applyKeyStep(_ press: BrightnessSupport.BrightnessKeyEvent,
                              to displayID: CGDirectDisplayID,
                              method: BrightnessDisplay.Method) {
        // The island shows the step on its own; the overlay needs its option.
        let showOSD = UserDefaults.standard.bool(forKey: DefaultsKey.brightnessOSDEnabled)
        step(displayID, method: method, delta: keyStep.limited(press.delta), showOSD: showOSD)
    }

    /// One brightness key press sent on as the system's own Option-Shift
    /// quarter steps: the system moves its display and shows its usual
    /// feedback, only in finer steps. Main thread only.
    private static func postSystemQuarterSteps(increase: Bool, count: Int) {
        for event in BrightnessSupport.systemQuarterStepEvents(increase: increase, count: count) {
            event.post(tap: .cgSessionEventTap)
        }
    }

    /// Moves a display one step from where it actually is.
    ///
    /// A step is only as good as the value it starts from, and a remembered
    /// one goes out of date on its own: the monitor has buttons of its own,
    /// and its level is read once when the routes are built, which can be a
    /// moment when the panel answers badly. Starting from a stale value and
    /// writing the result is what threw a monitor sitting at 80% down to one
    /// step above nothing (issue #370). So a step that follows a pause asks
    /// the monitor where it is first, exactly as the system-routed path
    /// already did; steps in a burst keep using the running value, so holding
    /// a key stays smooth and does not put a read between every press.
    private func step(_ displayID: CGDirectDisplayID,
                      method: BrightnessDisplay.Method,
                      delta: Double,
                      showOSD: Bool) {
        focusKeyDisplay(displayID)
        let row = displays.first { $0.id == displayID }
        let cached = row?.brightness
        if method == .system {
            if let level = currentSystemBrightness(for: displayID, fallback: cached) {
                commitStep(from: level, delta: delta, to: displayID, method: method, showOSD: showOSD)
            }
            return
        }

        let (candidate, known, generation) = stateLock.withLock {
            (routes[displayID], levelKnownAt[displayID], rebuildGeneration)
        }
        guard let route = candidate, route.method == method, row?.method == method,
              route.fingerprint == Self.displayFingerprint(displayID),
              row?.brightnessTarget == nil || row?.brightnessTarget == route.target else { return }
        if method == .ddc, let key = route.ddcPathKey, forcedSoftwarePaths().contains(key) { return }

        // Only stale readings on the hardware part of the slider need a round trip.
        let hardwareScale = !route.extendedDimming || (cached ?? 1) >= BrightnessSupport.extendedDimmingRange
        guard method == .ddc, route.ddcReadable, hardwareScale,
              !BrightnessSupport.trustsRememberedLevel(lastKnownAt: known, now: Date(),
                                                       window: Self.levelTrustWindow),
              let service = route.service else {
            if let cached {
                commitStep(from: cached, delta: delta, to: displayID, method: method, showOSD: showOSD)
            }
            return
        }
        if ddcPendingSteps[displayID]?.target == route.target {
            ddcPendingSteps[displayID]?.delta += delta
            return
        }
        let request = UUID()
        ddcPendingSteps[displayID] = (request, route.target, 0)
        workQueue.async { [weak self] in
            guard let self else { return }
            let probe = self.ddcProbe(BrightnessSupport.luminanceCode, for: displayID,
                                      service: service, chip: route.chipAddress) {
                self.stateLock.withLock { self.routes[displayID]?.target == route.target }
                    && Self.displayFingerprint(displayID) == route.fingerprint
            }
            let reading: (raw: UInt16, maximum: UInt16)?
            switch probe {
            case let .replied(raw, maximum): reading = (raw, maximum)
            default: reading = nil
            }
            // Later extended writes on this queue may suppress a duplicate only
            // when the device value is known, even before main accepts the read.
            self.stateLock.withLock {
                if let live = self.routes[displayID], live.target == route.target,
                   live.ddcPathKey == route.ddcPathKey, Self.displayFingerprint(displayID) == route.fingerprint {
                    self.routes[displayID]?.lastDDCValue = reading?.raw
                }
            }
            DispatchQueue.main.async {
                guard let pending = self.ddcPendingSteps[displayID], pending.request == request else { return }
                self.ddcPendingSteps[displayID] = nil
                let (live, newer) = self.stateLock.withLock {
                    (self.routes[displayID], self.levelKnownAt[displayID] != known)
                }
                guard let live, live.target == route.target, live.method == route.method,
                      live.ddcPathKey == route.ddcPathKey, live.extendedDimming == route.extendedDimming,
                      Self.displayFingerprint(displayID) == route.fingerprint else { return }

                // A user write wins over the probe, including its capability report.
                let base: Double?
                if newer {
                    base = self.displays.first { $0.id == displayID }?.brightness ?? cached
                } else if let reading {
                    if generation == self.rebuildGeneration { self.forgetWriteOnlyDDCPath(route.ddcPathKey) }
                    let hardware = BrightnessSupport.normalized(current: reading.raw, maximum: reading.maximum)
                    let level = route.extendedDimming
                        ? BrightnessSupport.extendedDimmingLevel(hardware: hardware, remembered: nil, pictureDimmed: false)
                        : hardware
                    Self.log.log("display \(displayID) reads \(level) before stepping")
                    if let index = self.displays.firstIndex(where: { $0.id == displayID }) {
                        self.displays[index].brightness = level
                    }
                    base = level
                } else {
                    if generation == self.rebuildGeneration {
                        if probe == .writeOnly { self.rememberWriteOnlyDDCPath(route.ddcPathKey) }
                        self.stateLock.withLock {
                            if self.routes[displayID]?.target == route.target {
                                self.routes[displayID]?.ddcReadable = false
                            }
                        }
                    }
                    base = cached
                }
                if let base {
                    self.commitStep(from: base, delta: delta + pending.delta, to: displayID,
                                    method: method, showOSD: showOSD)
                }
            }
        }
    }

    private func commitStep(from current: Double,
                            delta: Double,
                            to displayID: CGDirectDisplayID,
                            method: BrightnessDisplay.Method,
                            showOSD: Bool) {
        let stepped = BrightnessSupport.steppedBrightness(current, delta: delta)
        Self.log.log("key step display \(displayID) route \(String(describing: method), privacy: .public) \(current) to \(stepped)")
        setBrightness(stepped, for: displayID, showOSD: showOSD, smooth: true)
    }

    /// Routes a handled brightness key press to the pointer display when that
    /// option is on, otherwise replacing only the system target's overlay.
    /// Both halves are swallowed so the system never performs the same step.
    /// With a finer step, a press left to the system becomes its own quarter
    /// steps instead.
    private func handleKeyEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        guard !tapsAreSuspended() else { return Unmanaged.passUnretained(event) }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if SessionActivity.shared.isActive, AXIsProcessTrusted(), let keyTap {
                CGEvent.tapEnable(tap: keyTap, enable: true)
            } else {
                DispatchQueue.main.async { [weak self] in self?.syncKeyTap() }
            }
            return Unmanaged.passUnretained(event)
        }
        guard type.rawValue == CleaningSystemKeyEvent.systemDefinedEventTypeRawValue,
              let nsEvent = NSEvent(cgEvent: event) else { return Unmanaged.passUnretained(event) }
        if BrightnessSupport.isKeyboardLightPress(subtype: Int(nsEvent.subtype.rawValue), data1: nsEvent.data1) {
            let modifiers = nsEvent.modifierFlags
            if modifiers.intersection([.command, .control]).isEmpty,
               !modifiers.contains(.option) || modifiers.contains(.shift) {
                scheduleKeyboardLightNotice()
            }
            return Unmanaged.passUnretained(event)
        }
        // The quarter steps this app sends on below belong to the system.
        guard event.getIntegerValueField(.eventSourceUserData) != BrightnessSupport.systemQuarterStepMarker else {
            return Unmanaged.passUnretained(event)
        }
        guard running, let press = BrightnessSupport.brightnessKeyEvent(subtype: Int(nsEvent.subtype.rawValue),
                                                               data1: nsEvent.data1)
        else { return Unmanaged.passUnretained(event) }
        let owner = keyOwnership.owner(
            of: press,
            option: event.flags.contains(.maskAlternate),
            shift: event.flags.contains(.maskShift),
            commandOrControl: !event.flags.isDisjoint(with: [.maskCommand, .maskControl]))
        let increases = press.delta > 0
        let original = Unmanaged.passUnretained(event)
        switch BrightnessSupport.keyDisposition(for: increases, down: press.isKeyDown,
                                                 repeated: press.isRepeat, captured: &swallowedMediaKeys) {
        case .forward: return original
        case .consume: return nil
        case .decide: break
        }
        guard case .app(let movement) = owner else { return original }

        let defaults = UserDefaults.standard
        let pointing = defaults.bool(forKey: DefaultsKey.brightnessKeysEnabled)
        let overlay = defaults.bool(forKey: DefaultsKey.brightnessOSDEnabled)
        let size = keyStep
        let replaces = BrightnessSupport.overlayReplacesNative(
            overlayEnabled: overlay, islandRoutes: NotchSupport.routes(.brightness),
            islandShowsNotices: NotchService.shared.showsSystemFeedback)

        func destination() -> CGDirectDisplayID? {
            guard pointing else { return replaces ? systemKeyTarget?.id : nil }
            let point = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
            let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return number?.uint32Value
        }
        func handleLocally(_ id: CGDirectDisplayID) -> Bool {
            guard let route = stateLock.withLock({ routes[id] }) else { return false }
            let delta = size.limited(movement)
            if route.method != .system {
                guard pointing else { return false }
                swallowedMediaKeys.insert(increases)
                step(id, method: route.method, delta: delta, showOSD: overlay)
                return true
            }
            let panel = displays.first { $0.id == id }?.isBuiltIn ?? (CGDisplayIsBuiltin(id) != 0)
            guard BrightnessSupport.stepsSystemRoutedDisplay(followsPointer: pointing, displayIsBuiltIn: panel,
                                                            overlayReplacesNative: replaces && brightnessOSDSupported),
                  BrightnessBridge.setBrightness != nil else { return false }
            swallowedMediaKeys.insert(increases)
            focusKeyDisplay(id)
            let fallback = displays.first { $0.id == id }?.brightness
            if let current = currentSystemBrightness(for: id, fallback: fallback) {
                let stepped = BrightnessSupport.steppedBrightness(current, delta: delta)
                Self.log.log("key step display \(id) route system \(current) to \(stepped)")
                setBrightness(stepped, for: id, showOSD: overlay, smooth: true)
            }
            return true
        }

        if let id = destination(), handleLocally(id) { return nil }
        // The system can also handle a finer step, but only for a plain key.
        guard let count = BrightnessSupport.systemQuarterSteps(
            for: size, command: event.flags.contains(.maskCommand), control: event.flags.contains(.maskControl),
            option: event.flags.contains(.maskAlternate)) else { return press.isRepeat ? nil : original }
        swallowedMediaKeys.insert(increases)
        Self.postSystemQuarterSteps(increase: increases, count: count)
        return nil
    }

    private func currentSystemBrightness(for id: CGDirectDisplayID,
                                         fallback: Double?) -> Double? {
        stateLock.lock()
        let queued = pendingLevels[id]?.value
        let requested = systemWritesInFlight[id]
        stateLock.unlock()
        if let queued { return queued }
        if let requested { return requested }
        // Same reason as the rebuild: a sleeping panel answers a number it
        // cannot honour, so the last value known good is the better base.
        var live: Float = -1
        if CGDisplayIsAsleep(id) == 0, let read = BrightnessBridge.getBrightness,
           read(id, &live) == 0, live >= 0, live <= 1 {
            return Double(live)
        }
        return fallback
    }

    // MARK: - Screen changes

    private func observeScreenUnlock(in center: NotificationCenter) -> NSObjectProtocol {
        center.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"),
                           object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let hasDisabledPanel = self.stateLock.withLock {
                self.managedDisabledDisplays.values.contains(where: \.isBuiltIn)
            }
            // Unlock can leave the display list unchanged. Retry the saved
            // choice through the same checks as a screen change.
            if hasDisabledPanel { self.screensChanged() }
        }
    }

    /// EDR ramps fire this notification in storms with no topology change
    /// (over a hundred times in two seconds, measured). Use one fixed settle
    /// window from the first event: resetting it for every notification made
    /// a newly connected display wait behind the whole storm.
    private func screensChanged() {
        guard rebuildDebounce == nil, running, !displayPowerIsSuspended else { return }
        let settle = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.rebuildDebounce = nil
            guard self.running, !self.displayPowerIsSuspended else { return }

            // Reapply first. A scan may already have recorded a panel that came back on.
            let reapplied = self.reapplyManagedDisplayDisables()
            let live = Self.currentTopology()
            let needsScan = self.stateLock.withLock {
                let known = BrightnessSupport.DisplayTopology(online: self.knownTopology,
                                                             active: self.knownActiveTopology,
                                                             mirrorSources: self.knownMirrorSources)
                if reapplied || live != known { return true }
                // A replacement can inherit the old monitor's number.
                for id in live.online {
                    if let old = self.backlights.online[id], old != Self.displayFingerprint(id) {
                        return true
                    }
                }
                return false
            }
            guard needsScan else { return }

            Self.log.log("topology changed to \(live.online.sorted().map(String.init).joined(separator: ","), privacy: .public); rebuilding")
            let drawable = Self.drawableDisplayIDs(online: live.online, active: live.active)
            // Closing the lid can intentionally leave the Mac without a screen.
            if Self.lidClosed() != true,
               self.restoreManagedDisplayIfHeadless(drawableDisplayIDs: drawable) { return }
            self.refresh()
        }
        rebuildDebounce = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: settle)
    }

    /// A user can intentionally turn off the built-in panel while an external
    /// display remains. If that last active display is then unplugged, there
    /// is no UI left to reverse the choice, so restore one display that this
    /// process disabled and leave every unrelated display configuration alone.
    private func restoreManagedDisplayIfHeadless(drawableDisplayIDs: Set<CGDirectDisplayID>) -> Bool {
        guard running, !displayPowerIsSuspended, Self.lidClosed() != true else { return false }
        let candidates = stateLock.withLock {
            let panels = managedDisabledDisplays.values.lazy.filter(\.isBuiltIn).map(\.id)
            return BrightnessSupport.headlessRecoveryCandidates(drawableDisplayIDs: drawableDisplayIDs,
                                                                 managedDisabledIDs: managedDisabledIDs,
                                                                 builtInDisabledIDs: Set(panels))
        }
        guard !candidates.isEmpty else { return false }

        // Publish pending rows before blocking main on the display server.
        // A dock, lid or sleep change can invalidate the plan during this hop.
        pendingDisplayIDs.formUnion(candidates)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.running, !self.displayPowerIsSuspended, Self.lidClosed() != true else {
                self.pendingDisplayIDs.subtract(candidates)
                return
            }
            let live = Self.currentTopology()
            if !Self.drawableDisplayIDs(online: live.online, active: live.active).isEmpty {
                self.pendingDisplayIDs.subtract(candidates)
                self.refresh(force: true)
                return
            }
            defer { self.pendingDisplayIDs.subtract(candidates) }
            let remaining = self.stateLock.withLock { candidates.filter(self.managedDisabledIDs.contains) }
            if !remaining.isEmpty { self.performHeadlessDisplayRestoration(candidates: remaining) }
        }
        return true
    }

    /// Main-thread transactions after the automatic recovery policy has
    /// checked the current power state and topology. Explicit restoration
    /// still shares the closed-lid/deferred bookkeeping with this path.
    private func performHeadlessDisplayRestoration(candidates: [CGDirectDisplayID]) {
        defer {
            refresh(force: true)
            pendingDisplayIDs.subtract(candidates)
        }
        var failure = DisplayControlFailure.closedLid
        for id in candidates {
            guard stateLock.withLock({ managedDisabledIDs.contains(id) }) else { continue }
            let outcome = Self.configureDisplay(id, enabled: true) {
                discardReplacedDisplay(id) ? .changedDisplay : .success
            }
            if outcome != .changedDisplay {
                deferredRestoration.recordHeadless(id, result: outcome)
                syncLidObserver()
            }
            switch outcome {
            case .closedLid: continue
            case .changedDisplay, .failed: failure = .failed
            case .success:
                displayControlFailure = nil
                deferredRestoration.cancelHeadless()
                syncLidObserver()
                stateLock.withLock {
                    managedDisabledIDs.remove(id)
                    managedDisabledDisplays[id] = nil
                }
                Self.forgetDisplaySwitchedOff(id)
                Self.log.log("restored display \(id) after the active display set became empty")
                displayControlFailure = nil
                return
            }
        }
        Self.log.error("could not restore a display after the active display set became empty")
        displayControlFailure = failure
    }

    // MARK: - Waking up

    /// Sleep takes the connection to every external monitor down with it, and
    /// the channel this app speaks to each one through is a new one once the
    /// connection returns. The channels held from before the sleep then lead
    /// nowhere: the sliders and the brightness keys go through the motions
    /// and the monitor never hears any of it, until opening the panel looks
    /// everything up again. Nothing else can catch this, because the list of
    /// displays is exactly the same on both sides of the sleep and the check
    /// above has nothing to compare. Waking is the signal (issue #366).
    private func installWakeObservers() {
        guard wakeObservers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        wakeObservers = [NSWorkspace.didWakeNotification,
                         NSWorkspace.screensDidWakeNotification].map { name in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.displaysWokeUp()
            }
        }
        wakeObservers += [NSWorkspace.willSleepNotification,
                          NSWorkspace.screensDidSleepNotification].map { name in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.displaysWillSleep()
            }
        }
    }

    private func removeWakeObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        for observer in wakeObservers { workspace.removeObserver(observer) }
        wakeObservers = []
        wakeRebuild?.cancel()
        wakeRebuild = nil
        displayPowerIsSuspended = false
    }

    private func displaysWillSleep() {
        displayPowerIsSuspended = true
        ddcPendingSteps = [:]
        suspendSpeakerRoutes()
        wakeRebuild?.cancel()
        wakeRebuild = nil
        rebuildDebounce?.cancel()
        rebuildDebounce = nil
        stateLock.lock()
        rebuildGeneration += 1
        rebuildingTopology = nil
        pendingLevels = [:]
        let panel = backlights.online.filter { CGDisplayIsBuiltin($0.key) != 0 }
        _ = backlights.discover(panel)
        stateLock.unlock()
    }

    /// One wake arrives as both notifications, and the screens usually wake a
    /// moment before the monitors have finished negotiating, so the two fold
    /// into a single pass that waits for the connections to settle.
    private func displaysWokeUp() {
        guard running || !deferredRestoration.ids.isEmpty else { return }
        displayPowerIsSuspended = true
        suspendSpeakerRoutes()
        rebuildDebounce?.cancel()
        rebuildDebounce = nil
        wakeRebuild?.cancel()
        ddcRetry?.cancel()
        ddcRetry = nil
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.running || !self.deferredRestoration.ids.isEmpty else { return }
            self.wakeRebuild = nil
            self.displayPowerIsSuspended = false
            self.restoreDeferredDisplays(retryFailures: true)
            guard self.running else { return }
            _ = self.reapplyManagedDisplayDisables()
            Self.log.log("woke from sleep; rebuilding display routes")
            self.forgetWriteOnlyRechecks()
            self.readSelectedAudioOutput()
            let topology = Self.currentTopology()
            let drawable = Self.drawableDisplayIDs(online: topology.online, active: topology.active)
            if self.restoreManagedDisplayIfHeadless(drawableDisplayIDs: drawable) { return }
            self.refresh(force: true)
        }
        wakeRebuild = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.wakeSettleDelay, execute: work)
    }

    /// A wake can bring a monitor back able to answer, so a path remembered as
    /// write-only is read once more on the scans that follow, with a fresh
    /// retry budget.
    private func forgetWriteOnlyRechecks() {
        systemRouteRechecks.resetDeadlines()
        workQueue.async { [weak self] in
            self?.recheckedWriteOnlyPaths = []
            self?.ddcRetryAttempts = [:]
            self?.serviceDiscoveryRetries = .init()
        }
    }

    private func scheduleDDCRetry(after delay: TimeInterval) {
        ddcRetry?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh(force: true) }
        ddcRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// macOS may re-enable an app-only disabled display after sleep or a
    /// connection change. Keep the person's choice until an explicit enable
    /// or safety recovery retires it. Unknown identities are safe to enable
    /// during recovery, but must never be automatically switched off.
    private func reapplyManagedDisplayDisables() -> Bool {
        guard running, !displayPowerIsSuspended else { return false }

        func canReapply(_ id: CGDirectDisplayID, to display: BrightnessDisplay) -> Bool {
            if deferredRestoration.ids.contains(id) || pendingDisplayIDs.contains(id) { return false }
            if !display.isBuiltIn {
                guard let expected = display.restorationFingerprint,
                      Self.restorationDisplayFingerprint(id) == expected else { return false }
            }

            // Re-evaluate after every transaction, including failures. Another
            // cable may have come out while the configuration was in flight.
            let live = Self.currentTopology()
            let usable = Self.drawableDisplayIDs(online: live.online, active: live.active)
            guard BrightnessSupport.canDisableDisplay(drawableDisplayIDs: usable, target: id) else {
                return false
            }
            guard display.isBuiltIn else { return true }
            // The login screen can still be on the panel while HDMI settles.
            guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
            return !KeepAwakeAutomationSupport.isScreenLocked(sessionDictionary: session)
        }

        let choices = stateLock.withLock { managedDisabledDisplays }
        var changed = false
        for (id, display) in choices.sorted(by: { $0.key < $1.key }) where canReapply(id, to: display) {
            if Self.configureDisplay(id, enabled: false) == .success {
                stateLock.withLock {
                    knownActiveTopology.remove(id)
                    pendingLevels[id] = nil
                }
                changed = true
                Self.log.log("reapplied disabled state for display \(id) after a connection change")
            } else {
                Self.log.error("could not reapply disabled state for display \(id); keeping the saved choice")
            }
        }
        return changed
    }

    // MARK: - Rebuild (work queue)

    private func retryIncompleteScan(_ generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.running, generation == self.rebuildGeneration else { return }
            self.stateLock.withLock { self.rebuildingTopology = nil }
            let delays = BrightnessSupport.ddcRetryDelays
            guard delays.indices.contains(self.incompleteScans) else { return }
            self.scheduleDDCRetry(after: delays[self.incompleteScans])
            self.incompleteScans += 1
        }
    }

    private func rebuild(generation: Int, previousDisplays: [BrightnessDisplay],
                         screenNames: [CGDirectDisplayID: String]) {
        confirmedZeroUnmutes = confirmedZeroUnmutes.filter { Self.speakerEndpointIsConnected($0.value.entryID) }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else {
            retryIncompleteScan(generation)
            return
        }
        let onlineIDs = Array(ids.prefix(Int(count)))
        let identities = Dictionary(uniqueKeysWithValues: onlineIDs.map { ($0, Self.displayFingerprint($0)) })
        // Discovery can precede the DDC answers by seconds. Only commit this
        // snapshot and the values it observed if both are still current.
        var memory = stateLock.withLock { backlights }
        let continuing = memory.discover(identities).subtracting(
            gammaBaselines.filter { $0.value.needsVerification }.keys)
        var readings: [UInt32: Double] = [:]
        var pathChanges: [UInt32: (path: String, writeOnly: Bool)] = [:]
        let fingerprints = Dictionary(uniqueKeysWithValues: onlineIDs.compactMap { id in
            Self.restorationDisplayFingerprint(id).map { (id, $0) }
        })

        let seenTopology = Set(onlineIDs)
        let topology = Self.topology(online: seenTopology)
        let activeTopology = topology.active
        var built: [BrightnessDisplay] = []
        var newRoutes: [CGDirectDisplayID: Route] = [:]
        typealias Candidate = (index: Int, identity: BrightnessSupport.DisplayIdentity)
        var ddcCandidates: [Candidate] = []
        var externalDisplays: [Candidate] = []
        let probesAudio = wantsMonitorVolume
        var newAudioRoutes: [CGDirectDisplayID: AudioRoute] = [:]
        var externalNames: [(id: UInt32, name: String)] = []
        var virtualIDs = Set<CGDirectDisplayID>()
        var systemResponses: [CGDirectDisplayID: Bool] = [:]

        // Reserve external endpoints even for disabled and system-driven
        // displays. Only an active external without a system route needs DDC.
        func discover(_ id: CGDirectDisplayID, fingerprint: String) {
            let info = Self.displayInfoDictionary(id)
            if info?["kCGDisplayIsVirtualDevice"] as? Bool == true {
                virtualIDs.insert(id)
                return
            }
            guard info?["kCGDisplayIsAirPlay"] as? Bool != true else { return }

            let panel = CGDisplayIsBuiltin(id) != 0
            let name = Self.displayName(id, info: info, screenNames: screenNames)
            let index = built.count
            if !panel {
                externalDisplays.append((index, Self.displayIdentity(id, info: info)))
                if probesAudio { externalNames.append((id, name)) }
            }

            let active = activeTopology.contains(id)
            var level = 1.0
            var method: BrightnessDisplay.Method?
            var readable = false
            if active {
                // Sleep can return a valid-looking zero. Keep the last awake
                // reading until the panel can report its actual level again.
                let awake = CGDisplayIsAsleep(id) == 0
                var sample: Float = -1
                if let read = BrightnessBridge.getBrightness, read(id, &sample) == 0, (0...1).contains(sample) {
                    method = .system
                    readable = awake
                    level = Double(sample)
                    if awake { readings[id] = level }
                    else { level = memory.level(for: id, fingerprint: fingerprint) ?? level }
                    newRoutes[id] = Route(fingerprint: fingerprint, method: .system, service: nil,
                                          maximum: 100, chipAddress: BrightnessSupport.chipAddress)
                } else {
                    guard !panel, let candidate = externalDisplays.last else { return }
                    ddcCandidates.append(candidate)
                    method = .ddc
                    level = 0.5
                }
                if !panel { systemResponses[id] = method == .system }
            } else {
                level = memory.level(for: id, fingerprint: fingerprint) ?? 1
            }
            built.append(BrightnessDisplay(id: id, name: name, isBuiltIn: panel, method: method,
                                           isActive: active, brightness: level, readable: readable,
                                           restorationFingerprint: active || panel ? nil : fingerprint))
        }
        for id in onlineIDs {
            if let fingerprint = identities[id] { discover(id, fingerprint: fingerprint) }
        }

        let drawableIDs = BrightnessSupport.drawableDisplayIDs(
            onlineDisplayIDs: seenTopology, activeDisplayIDs: activeTopology,
            virtualDisplayIDs: virtualIDs)

        let discovery = stateLock.withLock { () -> (disabled: [UInt32: BrightnessDisplay], publish: Bool)? in
            guard generation == rebuildGeneration else { return nil }
            let disabled = managedDisabledDisplays
            let changed = knownTopology != seenTopology || knownActiveTopology != activeTopology
                || knownMirrorSources != topology.mirrorSources || backlights.online != identities
            if changed {
                invalidateSpeakerRoutes()
                recheckedWriteOnlyPaths.removeAll()
                ddcRetryAttempts.removeAll()
                serviceDiscoveryRetries = .init()
            }
            recordDiscoveredTopology(online: seenTopology, active: activeTopology,
                                     mirrorSources: topology.mirrorSources, fingerprints: fingerprints)
            return (disabled, changed)
        }
        guard let discovery else { return }

        // During a dock reset an unknown serial needs a live comparison.
        // If the read fails, keep the service reserved but withhold its slider.
        var withheld = Set<UInt32>()
        for (id, baseline) in gammaBaselines where !continuing.contains(id) {
            guard let identity = identities[id] else { continue }
            let same = baseline.fingerprint == identity
            if same && memory.canReconnect(identity) { continue }
            if same, dimmedDisplays.contains(id), let factor = stateLock.withLock({ lastApplied[id] }) {
                if let live = readGammaTable(id) {
                    if live.matches(baseline, scaledBy: Float(factor)) {
                        gammaBaselines[id]?.needsVerification = false
                        continue
                    }
                } else {
                    gammaBaselines[id]?.needsVerification = true
                    newRoutes[id] = nil
                    withheld.insert(id)
                    continue
                }
            }
            dimmedDisplays.remove(id)
            gammaBaselines[id] = nil
            stateLock.withLock { lastApplied[id] = nil }
        }
        let needsGammaRetry = !withheld.isEmpty
        if needsGammaRetry { ddcCandidates.removeAll { withheld.contains(built[$0.index].id) } }

        let offline = discovery.disabled.filter { !seenTopology.contains($0.key) }
        built.append(contentsOf: offline.values)
        let nameKeys = BrightnessSupport.renameableDisplays(
            fingerprints, offline: offline.compactMapValues(\.restorationFingerprint))

        if discovery.publish {
            let previousByID = Dictionary(uniqueKeysWithValues: previousDisplays.map { ($0.id, $0) })
            let discovered = built.map { display -> BrightnessDisplay in
                guard display.isActive, continuing.contains(display.id),
                      let previous = previousByID[display.id], previous.isActive else {
                    var pending = display
                    if pending.isActive { pending.method = nil }
                    return pending
                }
                return BrightnessDisplay(id: display.id, name: display.name,
                                         isBuiltIn: display.isBuiltIn,
                                         method: previous.method, isActive: true,
                                         brightness: previous.brightness,
                                         readable: previous.readable,
                                         canChooseDimming: previous.canChooseDimming,
                                         brightnessTarget: previous.brightnessTarget)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.running, generation == self.rebuildGeneration else { return }
                self.publishDisplayNames(discovered, keys: nameKeys)
                if self.drawableDisplays != drawableIDs { self.drawableDisplays = drawableIDs }
            }
        }

        let speakerCandidates = probesAudio ? externalDisplays : []
        let needsServices = !ddcCandidates.isEmpty || !speakerCandidates.isEmpty
        let services = needsServices && BrightnessBridge.ddcAvailable ? Self.externalServices() : []
        let byOrdinal = Dictionary(services.map { ($0.identity.ordinal, $0) }, uniquingKeysWith: { first, _ in first })
        var forcedSoftwareIDs = Set<CGDirectDisplayID>()
        var extendedDimmingIDs = Set<CGDirectDisplayID>()
        var softwarePathKeys: [CGDirectDisplayID: String] = [:]
        var retryDelay: TimeInterval?

        func answered(_ key: String) {
            ddcRepliedPaths.insert(key)
            ddcRetryAttempts[key] = nil
        }

        // Audio and brightness retry independently but share the earliest wakeup.
        func retry(_ key: String, luminance: UInt32? = nil) {
            let number = (ddcRetryAttempts[key] ?? 0) + 1
            guard let delay = BrightnessSupport.ddcRetryDelay(
                attempt: number, probesAudio: probesAudio, repliedThisSession: ddcRepliedPaths.contains(key)
            ) else { return }
            ddcRetryAttempts[key] = number
            retryDelay = min(delay, retryDelay ?? delay)
            if let id = luminance {
                recheckedWriteOnlyPaths.remove(key)
                Self.log.log("ddc retry display \(id) attempt \(number) in \(delay)s")
            }
        }

        func extendedLevel(_ id: UInt32, hardware: Double) -> Double {
            let remembered = stateLock.withLock { lastApplied[id].map { $0 * BrightnessSupport.extendedDimmingRange } }
            let previous = BrightnessSupport.extendedDimmingLevel(
                hardware: hardware, remembered: remembered, pictureDimmed: dimmedDisplays.contains(id))
            let level = continuing.contains(id) ? previous : BrightnessSupport.reconnectedDimLevel(previous)
            let picture = BrightnessSupport.extendedDimmingComponents(for: level).picture
            if picture < 0.999 || dimmedDisplays.contains(id) { _ = applySoftwareDim(id, value: picture) }
            return level
        }

        func installDDC(_ index: Int, _ endpoint: ExternalService, fingerprint: String,
                        key: String?, probe: DDCProbe, cached: Bool) {
            let row = built[index]
            let id = row.id
            if let key { pathChanges[id] = (key, probe == .writeOnly) }
            guard probe != .dead else { return }

            var route = Route(fingerprint: fingerprint, method: .ddc, service: endpoint.service,
                              maximum: 100, ddcPathKey: key, chipAddress: endpoint.chipAddress)
            let level: Double
            if case let .replied(raw, maximum) = probe {
                if let key { answered(key) }
                route.ddcReadable = true
                route.maximum = BrightnessSupport.sanitizedMaximum(maximum)
                route.lastDDCValue = raw
                let hardware = BrightnessSupport.normalized(current: raw, maximum: route.maximum)
                readings[id] = hardware
                if let key, extendedDimmingPaths().contains(key) {
                    extendedDimmingIDs.insert(id)
                    captureGammaBaselineIfNeeded(id)
                    route.extendedDimming = gammaBaselines[id]?.fingerprint == Self.displayFingerprint(id)
                }
                level = route.extendedDimming ? extendedLevel(id, hardware: hardware) : hardware
            } else {
                if let key {
                    if extendedDimmingPaths().contains(key) { extendedDimmingIDs.insert(id) }
                    if !cached { retry(key, luminance: id) }
                }
                level = memory.level(for: id, fingerprint: fingerprint) ?? 0.5
            }
            newRoutes[id] = route
            built[index] = BrightnessDisplay(id: id, name: row.name, isBuiltIn: false, method: .ddc,
                                             isActive: true, brightness: level, readable: route.ddcReadable,
                                             canChooseDimming: key != nil)
        }

        let assignment = services.isEmpty || ddcCandidates.isEmpty ? [:] : BrightnessSupport.brightnessServices(
            displays: externalDisplays, candidates: Set(ddcCandidates.map(\.index)), services: services.map(\.identity))
        var unserved: [Candidate] = []
        for candidate in ddcCandidates {
            let index = candidate.index
            guard let endpoint = assignment[index].flatMap({ byOrdinal[$0] }) else {
                unserved.append(candidate)
                continue
            }
            let id = built[index].id
            guard let fingerprint = identities[id], Self.displayFingerprint(id) == fingerprint else { continue }
            serviceDiscoveryRetries.found(id)
            let location = candidate.identity.ioDisplayLocation.flatMap { $0.isEmpty ? nil : $0 }
            let key = BrightnessSupport.ddcPathKey(displayFingerprint: fingerprint,
                                                   ioDisplayLocation: location ?? endpoint.identity.ioDisplayLocation)
            if let key, forcedSoftwarePaths().contains(key) {
                forcedSoftwareIDs.insert(id)
                softwarePathKeys[id] = key
                continue
            }

            let known = writeOnlyDDCPaths()
            let cached = !BrightnessSupport.shouldProbeLuminance(pathKey: key, writeOnlyPaths: known,
                                                                probesAudio: probesAudio, recheckedPaths: recheckedWriteOnlyPaths)
            let probe: DDCProbe
            if cached {
                Self.log.log("ddc cached display \(id): writeOnly")
                probe = .writeOnly
            } else {
                if let key, known.contains(key) { recheckedWriteOnlyPaths.insert(key) }
                probe = ddcProbe(BrightnessSupport.luminanceCode, for: id, service: endpoint.service,
                                 chip: endpoint.chipAddress, classifyingChannel: true) {
                    self.stateLock.withLock { self.rebuildGeneration == generation }
                        && Self.displayFingerprint(id) == fingerprint
                }
                Self.log.log("ddc probe display \(id): \(String(describing: probe), privacy: .public)")
            }
            guard stateLock.withLock({ rebuildGeneration == generation }) else { return }
            guard Self.displayFingerprint(id) == fingerprint else { continue }
            let keep = continuing.contains(id) && stateLock.withLock {
                BrightnessSupport.keepsSoftwareDimOnDiscovery(
                    previouslySoftware: routes[id]?.method == .software,
                    dimmed: dimmedDisplays.contains(id) && gammaBaselines[id]?.fingerprint == Self.displayFingerprint(id),
                    pending: pendingLevels[id]?.value)
            }
            if keep && probe != .dead {
                forcedSoftwareIDs.insert(id)
                softwarePathKeys[id] = key
            } else {
                installDDC(index, endpoint, fingerprint: fingerprint, key: key, probe: probe, cached: cached)
            }
        }
        if BrightnessBridge.ddcAvailable, !unserved.isEmpty {
            let ordinals = services.map { String($0.identity.ordinal) }.joined(separator: ",")
            for candidate in unserved {
                let id = built[candidate.index].id
                let delay = serviceDiscoveryRetries.missing(id, now: ProcessInfo.processInfo.systemUptime)
                if let delay { retryDelay = min(retryDelay ?? delay, delay) }
                let retry = delay.map { "retry in \($0)s" } ?? "no retry left"
                Self.log.log("ddc no service for display \(id): \(services.count) external service(s) [\(ordinals, privacy: .public)], \(ddcCandidates.count) candidate(s); \(retry, privacy: .public)")
            }
        }

        // Software route for everything left over: capture the display's
        // clean gamma curve and put back a dim this app applied itself
        // (reconfigurations and wake reset gamma behind our back).
        // A display that drops off for a moment, which is what a hub
        // renegotiating or a cable settling looks like, comes back needing
        // the same untouched curve it had before. Forgetting it here is what
        // would force a fresh reading from a screen that is still dimmed, so
        // curves are kept across the gap and only trimmed once far more have
        // piled up than any desk has monitors.
        for (index, _) in ddcCandidates where newRoutes[built[index].id] == nil {
            let id = built[index].id
            guard let fingerprint = identities[id], fingerprint == Self.displayFingerprint(id) else { continue }
            let softwareLevel = stateLock.withLock { lastApplied[id] }
            var value = BrightnessSupport.softwareDimToRestore(
                remembered: softwareLevel, appliedByApp: dimmedDisplays.contains(id))
            captureGammaBaselineIfNeeded(id)
            guard gammaBaselines[id]?.fingerprint == fingerprint else { continue }
            // A display that was not here a moment ago may have been
            // replugged precisely to recover a black picture, so the saved
            // dim returns floored to a visible level (issue #301).
            if !continuing.contains(id) {
                let floored = BrightnessSupport.reconnectedDimLevel(value)
                if floored != value {
                    Self.log.log("display \(id) returned dimmed to \(value); raising to \(floored)")
                    value = floored
                }
            }
            built[index] = BrightnessDisplay(
                id: id, name: built[index].name, isBuiltIn: false,
                method: .software, isActive: true, brightness: value, readable: true,
                canChooseDimming: softwarePathKeys[id] != nil)
            newRoutes[id] = Route(fingerprint: fingerprint, method: .software, service: nil, maximum: 100,
                                  ddcPathKey: softwarePathKeys[id],
                                  chipAddress: BrightnessSupport.chipAddress)
            if value < 0.999 || dimmedDisplays.contains(id) {
                _ = applySoftwareDim(id, value: value)
            }
        }
        // Speaker and luminance controls are independent VCP codes. Use the
        // same registry snapshot and paced queue for every brightness route.
        let speakerScores = speakerCandidates.flatMap { candidate in
            services.map { service in
                (displayIndex: candidate.index, serviceOrdinal: service.identity.ordinal,
                 score: BrightnessSupport.matchScore(service: service.identity, display: candidate.identity,
                                                     requireIdentity: true))
            }
        }
        for candidate in speakerCandidates {
            let id = built[candidate.index].id
            guard built[candidate.index].isActive, CGDisplayIsAsleep(id) == 0,
                  let ordinal = BrightnessSupport.speakerService(for: candidate.index, scores: speakerScores),
                  let matched = byOrdinal[ordinal],
                  let fingerprint = fingerprints[id],
                  let path = BrightnessSupport.ddcPathKey(displayFingerprint: fingerprint,
                                                          ioDisplayLocation: matched.identity.ioDisplayLocation) else { continue }
            let speakerKey = "audio:" + path
            guard let probed = probeAudio(for: id, service: matched.service, chip: matched.chipAddress,
                                          path: path, registryEntryID: matched.registryEntryID) else {
                retry(speakerKey)
                continue
            }
            answered(speakerKey)
            built[candidate.index].audio = probed.state
            newAudioRoutes[id] = AudioRoute(path: path, fingerprint: fingerprint, service: matched.service,
                                           registryEntryID: matched.registryEntryID, chipAddress: matched.chipAddress,
                                           hasNativeMute: probed.hasNativeMute,
                                           unmutesLeavingZero: probed.unmutesLeavingZero, muteVersion: probed.muteVersion)
        }

        if gammaBaselines.count > Self.rememberedGammaBaselines {
            gammaBaselines = gammaBaselines.filter { seenTopology.contains($0.key) }
            dimmedDisplays.formIntersection(gammaBaselines.keys)
            stateLock.withLock { lastApplied = lastApplied.filter { dimmedDisplays.contains($0.key) } }
        }
        guard Self.currentTopology() == topology,
              identities.allSatisfy({ Self.displayFingerprint($0.key) == $0.value }) else {
            retryIncompleteScan(generation)
            return
        }
        // A DDC or system route owns the picture again. A gamma curve left
        // from an earlier extended route would otherwise keep it dark.
        for id in Array(dimmedDisplays) where newRoutes[id]?.method != .software
            && newRoutes[id]?.extendedDimming != true && seenTopology.contains(id) {
            _ = applySoftwareDim(id, value: 1)
        }
        // Commit all route-dependent state together. A target survives only
        // when both the connection and the meaning of a slider unit survived.
        func commit() -> (rows: [BrightnessDisplay], supportsOSD: Bool)? {
            stateLock.withLock {
                guard generation == rebuildGeneration else { return nil }
                for (id, route) in newRoutes where continuing.contains(id) {
                    guard let old = routes[id], old.fingerprint == route.fingerprint,
                          old.method == route.method, old.ddcPathKey == route.ddcPathKey,
                          old.extendedDimming == route.extendedDimming else { continue }
                    newRoutes[id]?.target = old.target
                }
                pendingLevels = pendingLevels.filter { newRoutes[$0.key]?.target == $0.value.target }
                levelKnownAt = levelKnownAt.filter { continuing.contains($0.key) }
                for (id, sample) in readings {
                    guard let route = newRoutes[id] else { continue }
                    memory.record(sample, for: id, fingerprint: route.fingerprint)
                    levelKnownAt[id] = Date()
                }
                backlights = memory

                var rows: [BrightnessDisplay] = []
                var supportsOSD = false
                for var row in built {
                    let id = row.id
                    let route = newRoutes[id]
                    if row.isActive {
                        if route == nil {
                            guard row.audio != nil || DisplayConfigurationBridge.configureEnabled != nil else { continue }
                            row.method = nil
                        } else if !supportsOSD, let method = row.method {
                            supportsOSD = method != .system || BrightnessBridge.setBrightness != nil
                        }
                    }
                    row.brightnessTarget = route?.target
                    row.brightness = BrightnessSupport.brightnessAfterRebuild(
                        probed: row.brightness, pending: pendingLevels[id]?.value)
                    rows.append(row)
                }
                routes = newRoutes
                audioRoutes = newAudioRoutes
                audioDisplayNames = externalNames
                let connected = Set(newAudioRoutes.values.map(\.path))
                speakerLevelRevisions = speakerLevelRevisions.filter { connected.contains($0.key) }
                pendingSpeakerUnmutes = pendingSpeakerUnmutes.filter { connected.contains($0.key) }
                scannedAudio = probesAudio
                audioScanQueued = nil
                recordDiscoveredTopology(online: seenTopology, active: activeTopology,
                                         mirrorSources: topology.mirrorSources, fingerprints: fingerprints)
                rebuildingTopology = nil
                return (rows, supportsOSD)
            }
        }

        guard let (resolved, supportsBrightnessOSD) = commit() else { return }
        for display in resolved where display.isActive {
            let route = display.method.map { String(describing: $0) } ?? "none"
            Self.log.log("display \(display.id) route \(route, privacy: .public) level \(display.brightness)")
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.acceptRebuildForPublication(
                generation: generation, online: seenTopology, fingerprints: fingerprints,
                systemResponses: systemResponses, ddcRetryDelay: retryDelay) else { return }
            if needsGammaRetry { self.retryIncompleteScan(generation) }
            else { self.incompleteScans = 0 }
            for (id, change) in pathChanges where identities[id] == Self.displayFingerprint(id) {
                if change.writeOnly { self.rememberWriteOnlyDDCPath(change.path) }
                else { self.forgetWriteOnlyDDCPath(change.path) }
            }
            var rows = resolved
            if !self.wantsMonitorVolume {
                for index in rows.indices { rows[index].audio = nil }
            }
            self.publishDisplayNames(rows, keys: nameKeys)
            if self.softwareDimmingPreferred != forcedSoftwareIDs {
                self.softwareDimmingPreferred = forcedSoftwareIDs
            }
            if self.extendedDimmingPreferred != extendedDimmingIDs {
                self.extendedDimmingPreferred = extendedDimmingIDs
            }
            if self.drawableDisplays != drawableIDs { self.drawableDisplays = drawableIDs }
            if self.brightnessOSDSupported != supportsBrightnessOSD {
                self.brightnessOSDSupported = supportsBrightnessOSD
            }
            self.refreshKeyboardLight()
            AppVolumeMixer.shared.refreshMonitorOutput()
            self.syncKeyTap()
        }
    }

    /// Commit retry state with the same generation that publishes the routes, on main.
    private func acceptRebuildForPublication(generation: Int, online: Set<CGDirectDisplayID>,
                                             fingerprints: [CGDirectDisplayID: String],
                                             systemResponses: [CGDirectDisplayID: Bool],
                                             ddcRetryDelay: TimeInterval?,
                                             now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard running, generation == rebuildGeneration else { return false }
        let systemDelay = systemRouteRechecks.record(online: online, fingerprints: fingerprints,
                                                     responses: systemResponses, now: now)
        if let delay = [ddcRetryDelay, systemDelay].compactMap({ $0 }).min() {
            scheduleDDCRetry(after: delay)
        }
        return true
    }

    // MARK: - Writes (work queue)

    private func drainPendingLevels() {
        // Discard superseded targets under the same lock used to retire the
        // worker. A concurrent enqueue will either see this worker or start one.
        func dequeue() -> (CGDirectDisplayID, PendingWrite, Route, Int)? {
            stateLock.withLock {
                while let item = pendingLevels.first {
                    let (id, write) = item
                    pendingLevels[id] = nil
                    guard let route = routes[id], write.target == route.target,
                          Self.displayFingerprint(id) == route.fingerprint,
                          backlights.online[id] == route.fingerprint else { continue }
                    if route.method == .system { systemWritesInFlight[id] = write.value }
                    return (id, write, route, rebuildGeneration)
                }
                drainScheduled = false
                return nil
            }
        }

        while let (id, pending, route, writeGeneration) = dequeue() {
            let value = pending.value
            let writeSucceeded: Bool
            switch route.method {
            case .software: writeSucceeded = applySoftwareDim(id, value: value)
            case .system: writeSucceeded = Self.writeSystemBrightness(value, to: id, smooth: pending.smooth)
            case .ddc:
                guard let service = route.service else { continue }
                if route.extendedDimming {
                    writeSucceeded = writeExtendedBrightness(value, to: id, route: route, service: service)
                } else {
                    let raw = BrightnessSupport.deviceValue(for: value, maximum: route.maximum)
                    writeSucceeded = writeDDCLuminance(raw, to: id, route: route, service: service)
                }
            }
            Self.log.log("wrote display \(id) route \(String(describing: route.method), privacy: .public) level \(value) ok \(writeSucceeded)")
            if route.method == .ddc, !writeSucceeded, !route.ddcReadable, let pathKey = route.ddcPathKey {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.running, writeGeneration == self.rebuildGeneration,
                          self.stateLock.withLock({ self.routes[id]?.target == pending.target }),
                          route.fingerprint == Self.displayFingerprint(id),
                          !self.forcedSoftwarePaths().contains(pathKey) else { return }
                    self.forgetWriteOnlyDDCPath(pathKey)
                    self.refresh(force: true)
                }
            }
            stateLock.withLock {
                if route.method == .system { systemWritesInFlight[id] = nil }
                if writeSucceeded, route.method != .software, routes[id]?.target == pending.target,
                   route.fingerprint == Self.displayFingerprint(id) {
                    let hardware = route.extendedDimming
                        ? BrightnessSupport.extendedDimmingComponents(for: value).hardware : value
                    backlights.record(hardware, for: id, fingerprint: route.fingerprint)
                }
            }
            guard writeSucceeded, pending.showOSD else { continue }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.running,
                      UserDefaults.standard.bool(forKey: DefaultsKey.brightnessOSDEnabled) else { return }
                let latest = self.stateLock.withLock {
                    self.rebuildGeneration == writeGeneration && self.routes[id]?.target == pending.target
                        && self.writeSequence == pending.sequence
                }
                if latest, route.fingerprint == Self.displayFingerprint(id) {
                    BrightnessOSD.show(displayID: id, level: value)
                }
            }
        }
    }

    /// A key step reaches a system display the way the system's own keys do:
    /// the level moves at once and the backlight eases after it, instead of
    /// jumping (issue #2149). The easing call takes a change, measured from
    /// the level the system reports, which is already the end of any ramp
    /// still running. A display that is asleep, refuses the change or does
    /// not land on the level gets the level directly.
    private static func writeSystemBrightness(_ value: Double, to id: CGDirectDisplayID,
                                              smooth: Bool) -> Bool {
        var current: Float = -1
        if smooth, CGDisplayIsAsleep(id) == 0,
           let ease = BrightnessBridge.setBrightnessSmooth, let read = BrightnessBridge.getBrightness,
           read(id, &current) == 0,
           let change = BrightnessSupport.easedBrightnessChange(to: value, from: current),
           ease(id, change) == 0, read(id, &current) == 0,
           BrightnessSupport.easedBrightnessLanded(on: value, reported: current) {
            return true
        }
        return BrightnessBridge.setBrightness?(id, Float(value)) == 0
    }

    /// The monitor stays at its hardware minimum while the lower part of the
    /// slider scales its picture. Restoring the picture before a brighter DDC
    /// write keeps a failed gamma restore from leaving a black screen at high
    /// backlight power.
    private func writeExtendedBrightness(_ value: Double, to id: CGDirectDisplayID,
                                         route: Route, service: CFTypeRef) -> Bool {
        let (hardware, picture) = BrightnessSupport.extendedDimmingComponents(for: value)
        func setBacklight() -> Bool {
            let level = BrightnessSupport.deviceValue(for: hardware, maximum: route.maximum)
            guard level != route.lastDDCValue else { return true }
            guard writeDDCLuminance(level, to: id, route: route, service: service) else { return false }
            // The transport may have been replaced during the write.
            stateLock.withLock {
                guard let live = routes[id], live.extendedDimming, live.ddcPathKey == route.ddcPathKey else { return }
                routes[id]?.lastDDCValue = level
            }
            return true
        }

        if picture >= 0.999 {
            if dimmedDisplays.contains(id), !applySoftwareDim(id, value: 1) { return false }
            return setBacklight()
        }
        return setBacklight() && applySoftwareDim(id, value: picture)
    }

    private func writeDDCLuminance(_ value: UInt16, to id: CGDirectDisplayID,
                                   route: Route, service: CFTypeRef) -> Bool {
        let packet = BrightnessSupport.writePacket(code: BrightnessSupport.luminanceCode, value: value)
        return ddcSend(to: id, service: service, chip: route.chipAddress, packet: packet) {
            // A dequeued write can still be waiting for the bus when the user
            // switches to software dimming. Recheck before every physical send.
            guard route.fingerprint == Self.displayFingerprint(id),
                  self.stateLock.withLock({ self.backlights.online[id] == route.fingerprint }) else { return false }
            guard let path = route.ddcPathKey else { return true }
            return !self.forcedSoftwarePaths().contains(path)
        }
    }

    // MARK: - Software dimming (work queue)

    /// Remembers the display's untouched curve, once. While a dim is applied
    /// the live table is a scaled copy of it, and after a reconnection there
    /// is no way to tell a scaled copy from the real thing.
    private func captureGammaBaselineIfNeeded(_ id: CGDirectDisplayID) {
        let fingerprint = Self.displayFingerprint(id)
        // A curve is only read while the screen is still showing its own. Once
        // a dim is applied the live curve is a scaled copy, and reading that
        // back would take the dim as the new normal and darken the screen
        // again on every reconnection until it is black. A display this app is
        // not dimming is read again, so a colour profile the user changes, or
        // a warm evening tint, becomes what everything else scales from.
        if gammaBaselines[id]?.fingerprint == fingerprint, dimmedDisplays.contains(id) { return }
        if let table = readGammaTable(id) { gammaBaselines[id] = table }
    }

    private func readGammaTable(_ id: CGDirectDisplayID) -> GammaTable? {
        let fingerprint = Self.displayFingerprint(id)
        let capacity = 256
        var red = [CGGammaValue](repeating: 0, count: capacity)
        var green = [CGGammaValue](repeating: 0, count: capacity)
        var blue = [CGGammaValue](repeating: 0, count: capacity)
        var sampleCount: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, UInt32(capacity), &red, &green, &blue,
                                          &sampleCount) == .success,
              sampleCount > 0, fingerprint == Self.displayFingerprint(id) else { return nil }
        let count = Int(min(sampleCount, UInt32(capacity)))
        return GammaTable(red: Array(red.prefix(count)), green: Array(green.prefix(count)),
                          blue: Array(blue.prefix(count)), count: UInt32(count), fingerprint: fingerprint)
    }

    @discardableResult
    private func applySoftwareDim(_ id: CGDirectDisplayID, value: Double) -> Bool {
        guard let baseline = gammaBaselines[id], !baseline.needsVerification,
              baseline.fingerprint == Self.displayFingerprint(id) else { return false }
        let restoring = value >= 0.999
        let factor = restoring ? 1 : BrightnessSupport.softwareDimFactor(for: value)
        func channel(_ samples: [Float]) -> [Float] {
            BrightnessSupport.scaledGammaTable(samples, factor: factor)
        }
        guard CGSetDisplayTransferByTable(id, baseline.count, channel(baseline.red),
                                          channel(baseline.green), channel(baseline.blue)) == .success else { return false }
        if restoring { dimmedDisplays.remove(id) }
        else { dimmedDisplays.insert(id) }
        stateLock.withLock { lastApplied[id] = restoring ? nil : value }
        return true
    }

    // MARK: - DDC transactions (work queue)

    /// Holds the standard's 50ms gap between whole commands to one display.
    /// The pauses inside a command are not enough on their own: without this
    /// gap a slider drag chains commands at the write pause, and monitors
    /// exist that answer a stream that fast by dropping their signal until
    /// they are power cycled (issue #301).
    private func paceDDCCommand(for id: CGDirectDisplayID) {
        let now = DispatchTime.now().uptimeNanoseconds / 1_000
        let delay = BrightnessSupport.ddcCommandDelay(
            nowMicroseconds: now,
            lastCommandEndMicroseconds: ddcCommandEnds[id])
        if delay > 0 { usleep(delay) }
    }

    private func recordDDCCommandEnd(for id: CGDirectDisplayID) {
        ddcCommandEnds[id] = DispatchTime.now().uptimeNanoseconds / 1_000
    }

    private func ddcSend(to id: CGDirectDisplayID, service: CFTypeRef, chip: UInt32, packet: @autoclosure () -> [UInt8]?,
                         acceptPartialWrite: Bool = false, once: Bool = false,
                         whileCurrent: () -> Bool = { true }) -> Bool {
        guard let write = BrightnessBridge.writeI2C else { return false }
        paceDDCCommand(for: id)
        defer { recordDDCCommandEnd(for: id) }
        let cycles = once ? 1 : BrightnessSupport.writeCycles
        var remaining = once ? 0 : BrightnessSupport.retryAttempts
        repeat {
            var accepted = false
            for _ in 0..<cycles {
                usleep(BrightnessSupport.writePauseMicroseconds)
                // Evaluate the packet after the guard, including on retries:
                // the user may have lowered the volume limit during pacing.
                guard whileCurrent(), var payload = packet() else { return accepted && acceptPartialWrite }
                if write(service, chip, BrightnessSupport.dataAddress, &payload, UInt32(payload.count)) == KERN_SUCCESS {
                    accepted = true
                }
            }
            if accepted || remaining == 0 { return accepted }
            remaining -= 1
            usleep(BrightnessSupport.retryPauseMicroseconds)
        } while true
    }

    private enum DDCProbe: Equatable {
        case replied(current: UInt16, maximum: UInt16)
        case writeOnly
        case dead
    }

    private func forcedSoftwarePaths() -> Set<String> {
        Set(UserDefaults.standard.stringArray(
            forKey: DefaultsKey.brightnessForcedSoftwarePaths
        ) ?? [])
    }

    private func extendedDimmingPaths() -> Set<String> {
        Set(UserDefaults.standard.stringArray(
            forKey: DefaultsKey.brightnessExtendedDimmingPaths
        ) ?? [])
    }

    /// Keeps the ordinary DDC route above the monitor's minimum and adds a
    /// software range below it only for this monitor on this connection.
    func setExtendedDimmingPreferred(_ preferred: Bool, for id: CGDirectDisplayID) {
        // A request without a stable connection key must leave even queued writes alone.
        let connection = stateLock.withLock { () -> String? in
            guard let path = routes[id]?.ddcPathKey else { return nil }
            pendingLevels[id] = nil
            if !preferred {
                // The extended scale is no longer a valid hardware reading.
                lastApplied[id] = nil
                levelKnownAt[id] = nil
            }
            return path
        }
        guard let connection else { return }
        ddcPendingSteps[id] = nil

        let key = DefaultsKey.brightnessExtendedDimmingPaths
        let store = UserDefaults.standard
        let paths = store.stringArray(forKey: key) ?? []
        let selection = BrightnessSupport.updatedRememberedPaths(paths, path: connection, remembered: preferred)
        if selection != paths { store.set(selection, forKey: key) }
        Self.log.log("display \(id) extended dimming preferred \(preferred)")

        if preferred {
            refresh(force: true)
        } else {
            // Check on the serial queue, after the last write on the old scale.
            workQueue.async { [weak self] in
                guard let self else { return }
                if self.dimmedDisplays.contains(id) {
                    _ = self.applySoftwareDim(id, value: 1)
                }
                DispatchQueue.main.async { [weak self] in self?.refresh(force: true) }
            }
        }
    }

    /// Moves one display between the DDC and the gamma route by hand. Clearing
    /// the cached write-only verdict matters as much as the preference itself:
    /// turning the choice back off has to let the channel be probed again
    /// rather than reuse the answer that pinned the display here.
    func setSoftwareDimmingPreferred(_ preferred: Bool, for id: CGDirectDisplayID) {
        stateLock.lock()
        let pathKey = routes[id]?.ddcPathKey
        if pathKey != nil {
            pendingLevels.removeValue(forKey: id)
        }
        stateLock.unlock()
        guard let pathKey else { return }
        ddcPendingSteps.removeValue(forKey: id)
        let defaults = UserDefaults.standard
        let stored = defaults.stringArray(forKey: DefaultsKey.brightnessForcedSoftwarePaths) ?? []
        let updated = BrightnessSupport.updatedRememberedPaths(
            stored, path: pathKey, remembered: preferred)
        if updated != stored {
            defaults.set(updated, forKey: DefaultsKey.brightnessForcedSoftwarePaths)
        }
        forgetWriteOnlyDDCPath(pathKey)
        Self.log.log("display \(id) software dimming preferred \(preferred)")
        guard !preferred else {
            refresh(force: true)
            return
        }
        // Handing the display back to DDC has to hand the picture back with
        // it. The scaled curve belongs to this app, and the level behind it
        // describes the gamma route, not the monitor: left in place they show
        // a dark screen the monitor's own controls cannot explain, and the
        // first write to the panel then dims what is already dimmed. The
        // curve goes back before the rebuild, so the probe reads a display
        // showing its own picture.
        stateLock.lock()
        lastApplied[id] = nil
        levelKnownAt[id] = nil
        stateLock.unlock()
        workQueue.async { [weak self] in
            guard let self else { return }
            self.applySoftwareDim(id, value: 1)
            DispatchQueue.main.async { [weak self] in self?.refresh(force: true) }
        }
    }

    private func rememberedPaths(_ key: String) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    private func writeOnlyDDCPaths() -> Set<String> {
        rememberedPaths(DefaultsKey.brightnessDDCWriteOnlyPaths)
    }

    private func rememberPath(_ path: String?, key: String, remembered: Bool) {
        guard let path, !path.isEmpty else { return }
        let defaults = UserDefaults.standard
        let stored = defaults.stringArray(forKey: key) ?? []
        let updated = BrightnessSupport.updatedRememberedPaths(
            stored, path: path, remembered: remembered)
        if updated != stored {
            defaults.set(updated, forKey: key)
        }
    }

    private func rememberWriteOnlyDDCPath(_ path: String?) {
        rememberPath(path, key: DefaultsKey.brightnessDDCWriteOnlyPaths, remembered: true)
    }

    private func forgetWriteOnlyDDCPath(_ path: String?) {
        rememberPath(path, key: DefaultsKey.brightnessDDCWriteOnlyPaths, remembered: false)
    }

    /// Reads one VCP control while also judging the channel itself: the
    /// request write's own return value is the only reliable signal of a path
    /// that cannot carry DDC at all (HDMI conversions reject every write,
    /// while their reads "succeed" with cached EDID bytes).
    private func ddcProbe(_ code: UInt8,
                          for id: CGDirectDisplayID,
                          service: CFTypeRef,
                          chip: UInt32,
                          classifyingChannel: Bool = false,
                          attempts: Int = BrightnessSupport.ddcProbeAttempts(),
                          whileCurrent: () -> Bool = { true }) -> DDCProbe {
        guard let write = BrightnessBridge.writeI2C,
              let read = BrightnessBridge.readI2C else { return .dead }
        paceDDCCommand(for: id)
        defer { recordDDCCommandEnd(for: id) }
        var request = BrightnessSupport.readRequestPacket(code: code)
        // The channel can accept a request even if a later attempt fails.
        // Only read after an accepted write in this particular round.
        var fallback = DDCProbe.dead
        for round in 0..<attempts {
            if round > 0 { usleep(BrightnessSupport.retryPauseMicroseconds) }
            let count = BrightnessSupport.ddcProbeWriteCycles(
                classifyingChannel: classifyingChannel, isFinalAttempt: round == attempts - 1)
            var sent = false
            for _ in 0..<count {
                usleep(BrightnessSupport.writePauseMicroseconds)
                guard whileCurrent() else { return .dead }
                let status = write(service, chip, BrightnessSupport.dataAddress, &request, UInt32(request.count))
                if status == KERN_SUCCESS { sent = true }
            }
            usleep(BrightnessSupport.readPauseMicroseconds)
            guard whileCurrent() else { return .dead }
            guard sent else { continue }
            fallback = .writeOnly
            var frame = [UInt8](repeating: 0, count: BrightnessSupport.replyLength)
            guard read(service, chip, 0, &frame, UInt32(frame.count)) == KERN_SUCCESS,
                  let reply = BrightnessSupport.parseReply(frame, code: code) else { continue }
            return .replied(current: reply.current, maximum: reply.maximum)
        }
        return fallback
    }

    // MARK: - Monitor speakers

    /// Whether the speakers built into monitors are wanted at all. Read on the
    /// work queue during a scan, so it stays a plain defaults lookup.
    private var wantsMonitorVolume: Bool {
        UserDefaults.standard.bool(forKey: DefaultsKey.displayVolumeEnabled)
    }

    /// Whether the volume keys may reach a monitor's speakers. The volume tap
    /// asks this to decide whether it listens at all.
    var wantsMonitorVolumeKeys: Bool {
        running && wantsMonitorVolume
            && UserDefaults.standard.bool(forKey: DefaultsKey.displayVolumeKeysEnabled)
    }

    var monitorVolumeKeySettings: MonitorVolumeKeySettings { MonitorVolumeKeySettings(in: .standard) }

    /// A row can outlive its window. Only a visible return or a pointer entry
    /// requests a sample. A drag in either surface takes precedence.
    func speakerRowEditing(_ row: SpeakerSliderFeedback, editing: Bool) {
        if editing {
            autoreleasepool { editingSpeakerRows.add(row) }
            stateLock.withLock { speakerReads.removeAll() }
        } else {
            editingSpeakerRows.remove(row)
        }
    }

    func hideSpeakerRow(_ row: SpeakerSliderFeedback, endingEdit: Bool = true) {
        if endingEdit { editingSpeakerRows.remove(row) }
        stateLock.withLock {
            for read in speakerReads.values { read.owners.remove(row) }
        }
    }

    func refreshSpeakerVolume(_ audio: BrightnessDisplay.Audio, row: SpeakerSliderFeedback) {
        // A weak-table lookup must not retain the last slider until the queue drains.
        func hasRows(_ rows: NSHashTable<SpeakerSliderFeedback>) -> Bool {
            autoreleasepool { rows.anyObject != nil }
        }
        let target = audio.target
        let id = target.displayID
        guard !endingSpeakerReads, target.deviceID == nil, audio.muted != true, !hasRows(editingSpeakerRows),
              audioOutputListener == nil || selectedAudioOutput != nil,
              !audioWriteInFlight, pendingAudio.isEmpty, !isDisplayPending(id),
              rebuildDebounce == nil, ddcPendingSteps.isEmpty,
              displays.contains(where: { $0.id == id && $0.audio == audio }),
              acceptsSpeakerTarget(target, requiresKeys: false) else { return }
        let selected = monitorSpeakerOutput()?.target.displayID == id ? selectedAudioOutput : nil
        if let selected, selected.uid?.isEmpty != false { return }
        let start = ProcessInfo.processInfo.systemUptime
        let ticket = UUID()
        // Coalesce visible rows onto one read without reviving an abandoned
        // ticket. A sample is useful only until the first competing write.
        func reserve() -> (route: AudioRoute, scan: Int, output: Int, writes: UInt64)? {
            stateLock.withLock {
                if let existing = speakerReads[id] {
                    // Inserting a duplicate performs its own autoreleased lookup.
                    autoreleasepool {
                        if existing.owners.anyObject != nil { existing.owners.add(row) }
                    }
                    return nil
                }
                guard rebuildingTopology == nil, !drainScheduled,
                      start - (lastSpeakerRead[id] ?? -.infinity) >= 1,
                      let route = audioRoutes[id], route.path == target.path, !route.unmutesLeavingZero,
                      let endpoint = route.registryEntryID, endpoint != 0 else { return nil }
                let owners = NSHashTable<SpeakerSliderFeedback>(options: [.weakMemory, .objectPointerPersonality])
                owners.add(row)
                lastSpeakerRead[id] = start
                speakerReads[id] = (ticket, owners)
                return (route, rebuildGeneration, audioOutputGeneration, writeSequence)
            }
        }
        guard let reservation = reserve() else { return }
        let route = reservation.route
        func valid(finishing: Bool = false) -> Bool {
            stateLock.withLock {
                guard let entry = speakerReads[id], entry.ticket == ticket else { return false }
                if finishing { speakerReads.removeValue(forKey: id) }
                return hasRows(entry.owners) && reservation.scan == rebuildGeneration
                    && reservation.output == audioOutputGeneration && target.connectionGeneration == audioLifetime
                    && reservation.writes == writeSequence && route.stillMatches(audioRoutes[id])
            }
        }
        func finish(_ volume: Double?) {
            guard valid(finishing: true), let volume, acceptsSpeakerTarget(target, requiresKeys: false),
                  rebuildDebounce == nil, !isDisplayPending(id), ddcPendingSteps.isEmpty,
                  ProcessInfo.processInfo.systemUptime - start < 1,
                  let index = displays.firstIndex(where: { $0.id == id && $0.audio == audio }) else { return }
            displays[index].audio = .init(target: target, volume: volume, muted: audio.muted,
                                          canToggleMute: audio.canToggleMute)
        }
        workQueue.async {
            func current() -> Bool {
                valid() && self.wantsMonitorVolume
                    && ProcessInfo.processInfo.systemUptime - start < 1
                    && Self.speakerEndpointIsConnected(route.registryEntryID)
                    && Self.restorationDisplayFingerprint(id) == route.fingerprint
                    && CGDisplayIsActive(id) != 0 && CGDisplayIsAsleep(id) == 0
            }
            func read(_ code: UInt8) -> BrightnessSupport.VCPReading? {
                guard current(), case let .replied(value, maximum) = self.ddcProbe(
                    code, for: id, service: route.service, chip: route.chipAddress,
                    attempts: 1, whileCurrent: current) else { return nil }
                return (value, maximum)
            }
            // Sample twice, bracketing the mute query. A zero could indicate
            // a mute latch, which only a full discovery can interpret.
            func sample() -> Double? {
                guard self.pendingSpeakerUnmutes[target.path] == nil else { return nil }
                let code = BrightnessSupport.audioVolumeCode
                guard let first = BrightnessSupport.SpeakerLevel(read(code)),
                      first.raw != 0, first.volume != audio.volume else { return nil }
                if route.hasNativeMute {
                    guard let status = read(BrightnessSupport.audioMuteCode),
                          BrightnessSupport.muteReply(current: status.current, maximum: status.maximum,
                                                      mccsVersion: route.muteVersion) == false else { return nil }
                }
                return BrightnessSupport.SpeakerLevel(read(code)) == first ? first.volume : nil
            }

            func outputMatches() -> Bool {
                guard let selected else { return true }
                guard let live = Self.defaultOutputDevice(), selected.id == live.id,
                      selected.monitorName == live.monitorName else { return false }
                return selected.uid == AppVolumeMixer.outputDeviceUID(for: live.id)
            }
            func verify(_ volume: Double) {
                // HAL and registry checks stay off main. If main subsequently
                // stalls, discard the answer in case an unplug is queued.
                let confirmed = valid() && outputMatches() && current()
                let checked = ProcessInfo.processInfo.systemUptime
                DispatchQueue.main.async {
                    let age = ProcessInfo.processInfo.systemUptime - checked
                    finish(confirmed && age < 0.05 ? volume : nil)
                }
            }
            let value = sample()
            DispatchQueue.main.async {
                guard let value, valid() else {
                    finish(nil)
                    return
                }
                self.audioOutputQueue.async { verify(value) }
            }
        }
    }

    func requestSpeakers(_ change: BrightnessSupport.SpeakerChange,
                         target: BrightnessSupport.SpeakerTarget, requiresKeys: Bool = false,
                         sliderFeedback: SpeakerSliderFeedback.Request? = nil,
                         completion: @escaping (Bool) -> Void = { _ in }) {
        func permitsChange() -> Bool {
            guard acceptsSpeakerTarget(target, requiresKeys: requiresKeys) else { return false }
            switch change {
            case .set(_, .some), .toggleMute:
                let row = displays.first { $0.id == target.displayID }
                return row?.audio?.canToggleMute == true
            case .set(_, nil), .step:
                return true
            }
        }

        // Register the intent before editing the queue. A new absolute level
        // must cancel any older unmute still waiting for a readback.
        func registerIntent() -> UInt64? {
            let path = target.path
            return stateLock.withLock {
                speakerReads.removeAll()
                if let sliderFeedback, let previous = sliderFeedback.previous,
                   speakerSliderIntents[path] === previous {
                    sliderFeedback.writes = previous.writes
                }
                speakerSliderIntents[path] = sliderFeedback
                switch change {
                case .set(.some, nil):
                    speakerLevelRevisions[path, default: 0] &+= 1
                    return speakerLevelRevisions[path]
                case .step:
                    return speakerLevelRevisions[path, default: 0]
                default:
                    return nil
                }
            }
        }

        guard permitsChange() else { completion(false); return }
        let revision = registerIntent()
        func request(_ action: BrightnessSupport.SpeakerChange) -> PendingAudio {
            PendingAudio(target: target, change: action, requiresKeys: requiresKeys,
                         levelRevision: revision, sliderFeedback: sliderFeedback, completion: completion)
        }

        if let tail = pendingAudio.last, tail.target == target, tail.requiresKeys == requiresKeys,
           let combined = change.replacing(tail.change) {
            // Publish the replacement before a reentrant completion can enqueue more work.
            pendingAudio[pendingAudio.count - 1] = request(combined)
            tail.completion(false)
        } else {
            pendingAudio.append(request(change))
        }
        drainPendingAudio()
    }

    private func acceptsSpeakerTarget(_ target: BrightnessSupport.SpeakerTarget, requiresKeys: Bool) -> Bool {
        guard running, !displayPowerIsSuspended, wantsMonitorVolume,
              !requiresKeys || wantsMonitorVolumeKeys,
              stateLock.withLock({ audioLifetime == target.connectionGeneration }),
              displays.contains(where: { $0.id == target.displayID && $0.isActive && $0.audio?.target.path == target.path })
        else { return false }
        return target.deviceID == nil || monitorSpeakerOutput()?.target == target
    }

    /// A confirmed drag can still be held when the monitor disconnects or another control moves it.
    private func confirmSliderWrite(_ request: SpeakerSliderFeedback.Request, target: BrightnessSupport.SpeakerTarget,
                                    requiresKeys: Bool, confirmation: SpeakerSliderFeedback.Confirmation) {
        request.confirmed { [weak self] in
            guard let self, let output = request.output, PreciseVolumeRollerService.volumeFeedbackEnabled else { return }
            self.confirmOutputUID(output.uid, for: output.id, requiresDefault: false) { uid in
                let id = target.displayID
                guard let uid, request.isCurrent, self.acceptsSpeakerTarget(target, requiresKeys: requiresKeys),
                      let route = self.stateLock.withLock({
                          self.speakerSliderIntents[target.path] === request ? self.audioRoutes[id] : nil
                      }), route.path == target.path,
                      confirmation.endpoint.matches(route.sliderEndpoint, confirmedOwnWrite: confirmation.wrote),
                      Self.restorationDisplayFingerprint(id) == route.fingerprint,
                      CGDisplayIsActive(id) != 0, CGDisplayIsAsleep(id) == 0 else { return }
                if let entryID = route.sliderEndpoint.registryEntryID ?? confirmation.endpoint.registryEntryID,
                   !Self.speakerEndpointIsConnected(entryID) { return }
                PreciseVolumeRollerService.playVolumeFeedback(on: uid)
            }
        }
    }

    /// Called under stateLock. Only turning the controls off can leave an
    /// accepted unmute to verify. A physical invalidation or an explicit stop revokes it.
    private func invalidateSpeakerRoutes(disablingControls: Bool = false) {
        if disablingControls && audioRoutes.isEmpty { return }
        disabledSpeakerLifetime = disablingControls ? audioLifetime : nil
        audioLifetime &+= 1
        speakerReads.removeAll()
        lastSpeakerRead.removeAll()
        audioRoutes.removeAll()
        speakerSliderIntents.removeAll()
    }

    private func suspendSpeakerRoutes() {
        stateLock.withLock { invalidateSpeakerRoutes() }
        cancelPendingAudio()
        AppVolumeMixer.shared.refreshMonitorOutput()
    }

    private func cancelPendingAudio() {
        let cancelled = pendingAudio
        pendingAudio.removeAll()
        for change in cancelled { change.completion(false) }
    }

    private func drainPendingAudio() {
        guard !audioWriteInFlight, !pendingAudio.isEmpty else { return }
        let request = pendingAudio.removeFirst()
        let target = request.target
        audioWriteInFlight = true
        workQueue.async {
            let result = self.writeSpeakers(request)
            DispatchQueue.main.async {
                // Completion may enqueue another request. Keep ownership of
                // the queue until that callback has returned, even on failure.
                defer {
                    self.audioWriteInFlight = false
                    self.drainPendingAudio()
                }
                guard self.isCurrentSpeakerChange(request),
                      self.acceptsSpeakerTarget(target, requiresKeys: request.requiresKeys) else {
                    request.completion(false)
                    return
                }

                if let index = self.displays.firstIndex(where: { $0.id == target.displayID }) {
                    let reported = result?.audio
                    if self.displays[index].audio != reported { self.displays[index].audio = reported }
                    if result == nil { self.refresh(force: true) }
                }
                if let feedback = request.sliderFeedback, let confirmation = result?.sliderConfirmation {
                    self.confirmSliderWrite(feedback, target: target, requiresKeys: request.requiresKeys,
                                            confirmation: confirmation)
                }
                request.completion(result?.accepted ?? false)
            }
        }
    }

    private func isCurrentSpeakerChange(_ pending: PendingAudio) -> Bool {
        let target = pending.target
        return stateLock.withLock {
            audioLifetime == target.connectionGeneration && audioRoutes[target.displayID]?.path == target.path
                && (target.deviceID == nil || target.outputGeneration == audioOutputGeneration)
                && (pending.levelRevision == nil || pending.levelRevision == speakerLevelRevisions[target.path, default: 0])
        }
    }

    /// Capture the physical service for the whole transaction. A route
    /// change while the paced read/write is waiting must not transfer it.
    private func writeSpeakers(_ pending: PendingAudio)
        -> (audio: BrightnessDisplay.Audio, accepted: Bool, sliderConfirmation: SpeakerSliderFeedback.Confirmation?)? {
        let target = pending.target
        let id = target.displayID
        guard let route = stateLock.withLock({ audioRoutes[id] }), route.path == target.path else { return nil }
        let sliderWrites = pending.sliderFeedback?.writes
        var wrote = false
        var volumeMaximum: UInt16 = 0
        var sentUnmute = false
        let knownZeroUnmute = confirmsZeroUnmute(path: target.path, registryEntryID: route.registryEntryID,
                                                 chip: route.chipAddress)
        func endpointIsConnected() -> Bool { Self.speakerEndpointIsConnected(route.registryEntryID) }
        let scalarEndpoint = BrightnessSupport.usesScalarMute(mccsVersion: route.muteVersion)
            && (route.registryEntryID ?? 0) != 0
        func originalMonitorIsConnected() -> Bool {
            if sentUnmute || knownZeroUnmute || scalarEndpoint {
                guard endpointIsConnected() else { return false }
            }
            let retained = stateLock.withLock {
                if let live = audioRoutes[id] {
                    return audioLifetime == target.connectionGeneration && route.stillMatches(live)
                }
                // Disabling controls may remove the route mid-unmute. Only
                // recovery on that same connection can continue.
                return sentUnmute && disabledSpeakerLifetime == target.connectionGeneration
            }
            return retained && Self.restorationDisplayFingerprint(id) == route.fingerprint
                && CGDisplayIsActive(id) != 0 && CGDisplayIsAsleep(id) == 0
        }
        func current() -> Bool {
            guard wantsMonitorVolume else { return false }
            if pending.requiresKeys && !UserDefaults.standard.bool(forKey: DefaultsKey.displayVolumeKeysEnabled) {
                return false
            }
            guard isCurrentSpeakerChange(pending), originalMonitorIsConnected() else { return false }
            guard let device = target.deviceID else { return true }
            guard let output = Self.defaultOutputDevice(), device == output.id,
                  let name = output.monitorName else { return false }
            return stateLock.withLock {
                BrightnessSupport.displayForAudioOutput(deviceName: name, candidates: audioDisplayNames) == id
            }
        }
        guard current() else { return nil }
        sliderWrites?.begin(on: route.sliderEndpoint)
        var needsUnmute = pendingSpeakerUnmutes[target.path] == target.connectionGeneration
        var confirmedZeroUnmute = knownZeroUnmute
        let keySettings = pending.requiresKeys ? monitorVolumeKeySettings : MonitorVolumeKeySettings()
        func unmuteCeiling(_ maximum: UInt16) -> UInt16 {
            let original = keySettings.ceiling(for: maximum)
            guard pending.requiresKeys else { return original }
            return min(original, monitorVolumeKeySettings.ceiling(for: maximum))
        }
        func read(_ code: UInt8) -> BrightnessSupport.VCPReading? {
            guard sentUnmute || current() else { return nil }
            let response = ddcProbe(code, for: id, service: route.service, chip: route.chipAddress,
                                    whileCurrent: originalMonitorIsConnected)
            guard case let .replied(raw, limit) = response else { return nil }
            if code == BrightnessSupport.audioVolumeCode { volumeMaximum = limit }
            return (raw, limit)
        }

        func send(_ code: UInt8, _ value: UInt16) -> UInt16? {
            let volume = code == BrightnessSupport.audioVolumeCode
            let mute = code == BrightnessSupport.audioMuteCode
            let releasing = mute && value == BrightnessSupport.audioUnmutedValue
            let silencing = mute && value == BrightnessSupport.audioMutedValue
            let latching = volume && value == 0 && (route.hasNativeMute || route.unmutesLeavingZero)
            let recovery = sentUnmute && volume
            var transmitted = value
            func permitted() -> Bool {
                if sentUnmute && (silencing || recovery) { return originalMonitorIsConnected() }
                if (releasing || silencing || latching) && !endpointIsConnected() { return false }
                guard current() else { return false }
                return !pending.requiresKeys || silencing || monitorVolumeKeySettings == keySettings
            }
            func payload() -> [UInt8]? {
                if recovery {
                    transmitted = min(value, unmuteCeiling(volumeMaximum))
                    guard transmitted != 0 else { return nil }
                }
                return BrightnessSupport.writePacket(code: code, value: transmitted)
            }
            guard ddcSend(to: id, service: route.service, chip: route.chipAddress, packet: payload(),
                          acceptPartialWrite: releasing || sliderWrites != nil,
                          once: recovery, whileCurrent: permitted) else { return nil }
            wrote = true
            if volume { sliderWrites?.volume = BrightnessSupport.SpeakerLevel((transmitted, volumeMaximum)) }
            if mute { sliderWrites?.muted = silencing }
            if releasing { sentUnmute = true }
            return transmitted
        }
        let result = BrightnessSupport.applySpeakerChange(
            pending.change, hasNativeMute: route.hasNativeMute, unmutesLeavingZero: route.unmutesLeavingZero,
            muteVersion: route.muteVersion, hasEndpointID: (route.registryEntryID ?? 0) != 0,
            keySettings: keySettings, unmuteCeiling: unmuteCeiling, canVerifyUnmute: endpointIsConnected,
            needsUnmute: &needsUnmute, confirmedZeroUnmute: &confirmedZeroUnmute, read: read, write: send)
        pendingSpeakerUnmutes[target.path] = needsUnmute ? target.connectionGeneration : nil
        if !knownZeroUnmute, confirmedZeroUnmute, let entryID = route.registryEntryID, entryID != 0 {
            confirmedZeroUnmutes[target.path] = (entryID, route.chipAddress)
        }
        // Only a newer slider request can finish confirming an interrupted write.
        // A failed transaction or its safety mute cannot authorize a later click.
        if let sliderWrites, result?.accepted != true, sentUnmute || isCurrentSpeakerChange(pending) {
            sliderWrites.volume = nil
            sliderWrites.muted = nil
        }
        guard let result, current() else { return nil }
        let panel = BrightnessSupport.SpeakerTarget(displayID: id, path: target.path,
                                                   connectionGeneration: target.connectionGeneration)
        let confirmed = sliderWrites?.volume == result.level
            || (sliderWrites?.muted != nil && sliderWrites?.muted == result.muted)
        return (BrightnessDisplay.Audio(target: panel, volume: result.level.volume, muted: result.muted,
                                        canToggleMute: result.muted != nil && endpointIsConnected()), result.accepted,
                confirmed ? (route.sliderEndpoint, wrote) : nil)
    }

    func rescanForUnclaimedVolumeKey() {
        guard wantsMonitorVolumeKeys, !displayPowerIsSuspended else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard BrightnessSupport.rescansForVolumeKey(
            hasTarget: monitorSpeakerOutput() != nil, displayOwnsOutput: selectedAudioOutput?.monitorName != nil,
            now: now, lastRescan: lastVolumeKeyRescan) else { return }
        lastVolumeKeyRescan = now
        workQueue.async { [weak self] in self?.recheckedWriteOnlyPaths = [] }
        refresh(force: true)
    }

    /// Sample once at the start of a panel edit. The default can change before
    /// its notification arrives or before a queued read gets to run.
    var sliderFeedbackOutput: SpeakerSliderFeedback.Output? {
        guard let device = AppVolumeMixer.defaultOutputDeviceID(),
              let uid = AppVolumeMixer.outputDeviceUID(for: device), !uid.isEmpty else { return nil }
        return (device, uid)
    }

    /// Main-thread snapshot used to route volume keys without querying HAL.
    func monitorSpeakerOutput() -> BrightnessSupport.MonitorSpeakerOutput? {
        guard running, !displayPowerIsSuspended, wantsMonitorVolume,
              let output = selectedAudioOutput, let name = output.monitorName else { return nil }
        guard let id = stateLock.withLock({ BrightnessSupport.displayForAudioOutput(
            deviceName: name, candidates: audioDisplayNames) }),
              var audio = displays.first(where: { $0.id == id && $0.isActive })?.audio else { return nil }
        audio.target.deviceID = output.id
        audio.target.outputGeneration = audioOutputGeneration
        return audio
    }

    /// The fields of a display that decide where the volume keys go and what
    /// the monitor's levels read. Brightness is left out on purpose, so a
    /// brightness drag does not ask CoreAudio again.
    private struct SpeakerRoute: Equatable {
        let id: CGDirectDisplayID
        let name: String
        let isActive: Bool
        let audio: BrightnessDisplay.Audio?

        init(_ display: BrightnessDisplay) {
            id = display.id
            name = display.name
            isActive = display.isActive
            audio = display.audio
        }
    }

    // MARK: - Which monitor the sound leaves through

    /// The default output's address, shared by the listener and its removal.
    private static let defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    /// Watches which device the Mac plays through, so the volume keys know
    /// whether they are aimed at a monitor before one is pressed.
    private func installAudioOutputObserver() {
        guard audioOutputListener == nil else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.readSelectedAudioOutput() }
        var address = Self.defaultOutputAddress
        guard AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address,
                                                  DispatchQueue.main, listener) == noErr else { return }
        audioOutputListener = listener
        readSelectedAudioOutput()
    }

    private func removeAudioOutputObserver() {
        guard let listener = audioOutputListener else { return }
        var address = Self.defaultOutputAddress
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address,
                                               DispatchQueue.main, listener)
        audioOutputListener = nil
        invalidateSelectedAudioOutput()
    }

    private func invalidateSelectedAudioOutput() {
        stateLock.withLock { audioOutputGeneration &+= 1 }
        selectedAudioOutput = nil
        AppVolumeMixer.shared.refreshMonitorOutput()
    }

    private func readSelectedAudioOutput() {
        guard audioOutputListener != nil else { return }
        invalidateSelectedAudioOutput()

        // Keep the device and its UID from the same lookup. Only the most
        // recent listener notification may publish a result, including nil.
        @Sendable func resolve() -> (id: AudioObjectID, monitorName: String?, uid: String?)? {
            guard let device = Self.defaultOutputDevice() else { return nil }
            return (device.id, device.monitorName, AppVolumeMixer.outputDeviceUID(for: device.id))
        }

        audioOutputQueue.async { [generation = audioOutputGeneration] in
            let selection = resolve()
            DispatchQueue.main.async {
                guard self.audioOutputGeneration == generation, self.audioOutputListener != nil else { return }
                self.selectedAudioOutput = selection
                AppVolumeMixer.shared.refreshMonitorOutput()
            }
        }
    }

    /// A key release can precede the default-output notification on the main queue.
    func confirmDefaultOutputUID(for device: AudioObjectID, completion: @escaping (String?) -> Void) {
        guard let selected = selectedAudioOutput, selected.monitorName != nil, selected.id == device,
              let expectedUID = selected.uid, !expectedUID.isEmpty else { completion(nil); return }
        confirmOutputUID(expectedUID, for: device, requiresDefault: true, completion: completion)
    }

    /// Keys follow the default. A panel drag keeps its original playback device while it is available.
    private func confirmOutputUID(_ expectedUID: String, for device: AudioObjectID, requiresDefault: Bool,
                                  completion: @escaping (String?) -> Void) {
        audioOutputQueue.async {
            let uid = AppVolumeMixer.outputDeviceUID(for: device)
            let available = requiresDefault ? AppVolumeMixer.defaultOutputDeviceID() == device
                                            : AppVolumeMixer.isOutputDeviceAlive(device)
            let confirmedUID = available && uid == expectedUID ? uid : nil
            DispatchQueue.main.async { completion(confirmedUID) }
        }
    }

    /// Only a display output controlled through DDC needs a name. An empty
    /// name keeps it eligible for a rescan without identifying a monitor.
    private static func defaultOutputDevice() -> (id: AudioObjectID, monitorName: String?)? {
        guard let deviceID = AppVolumeMixer.defaultOutputDeviceID() else { return nil }
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr,
              BrightnessSupport.isDisplayAudioTransport(transport),
              !AppVolumeMixer.hasSettableOutputVolume(for: deviceID) else {
            return (deviceID, nil)
        }
        // CoreAudio hands the name over already retained, so it is taken as
        // such rather than read into a bridged CFString and leaked.
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        address.mSelector = kAudioObjectPropertyName
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &name) == noErr,
              let name else { return (deviceID, "") }
        return (deviceID, name.takeRetainedValue() as String)
    }

    // MARK: - Speaker probing (work queue)

    private func confirmsZeroUnmute(path: String, registryEntryID: UInt64?, chip: UInt32) -> Bool {
        guard let known = confirmedZeroUnmutes[path] else { return false }
        return known.entryID == registryEntryID && known.chip == chip
    }

    private func probeAudio(for id: CGDirectDisplayID, service: CFTypeRef, chip: UInt32, path: String,
                            registryEntryID: UInt64? = nil)
        -> (hasNativeMute: Bool, unmutesLeavingZero: Bool, muteVersion: UInt16?, state: BrightnessDisplay.Audio)? {
        let knownZeroUnmute = confirmsZeroUnmute(path: path, registryEntryID: registryEntryID, chip: chip)
        if !knownZeroUnmute { confirmedZeroUnmutes[path] = nil }
        guard wantsMonitorVolume, BrightnessSupport.shouldProbe(
            pathKey: path, rememberedPaths: rememberedPaths(DefaultsKey.displayAudioSilentPaths)),
              case let .replied(current, maximum) = ddcProbe(BrightnessSupport.audioVolumeCode,
                                                             for: id, service: service, chip: chip) else { return nil }
        guard let level = BrightnessSupport.SpeakerLevel((current, maximum)) else {
            if current == 0 && maximum == 0 {
                rememberPath(path, key: DefaultsKey.displayAudioSilentPaths, remembered: true)
            }
            return nil
        }
        func versionEndpointIsCurrent() -> Bool {
            guard wantsMonitorVolume else { return false }
            return (registryEntryID ?? 0) == 0 || Self.speakerEndpointIsConnected(registryEntryID)
        }
        var muteVersion = stateLock.withLock { () -> UInt16? in
            guard let previous = audioRoutes[id], previous.path == path, previous.chipAddress == chip,
                  previous.registryEntryID == registryEntryID else { return nil }
            if (registryEntryID ?? 0) == 0 && previous.service !== service { return nil }
            return previous.muteVersion
        }
        var nativeMute: Bool?
        var unmutesLeavingZero = false
        let mute = ddcProbe(BrightnessSupport.audioMuteCode, for: id, service: service, chip: chip)
        if case let .replied(raw, limit) = mute {
            // Only the ambiguous scalar replies justify an additional version read.
            let scalar = raw == BrightnessSupport.audioMutedValue || raw == BrightnessSupport.audioUnmutedValue
            let ambiguous = scalar && BrightnessSupport.muteReply(current: raw, maximum: limit) == nil
            if ambiguous && muteVersion == nil {
                let reply = ddcProbe(BrightnessSupport.mccsVersionCode, for: id, service: service, chip: chip,
                                     attempts: 1, whileCurrent: versionEndpointIsCurrent)
                if case let .replied(version, _) = reply { muteVersion = version }
            }
            if ambiguous || muteVersion != nil {
                guard versionEndpointIsCurrent() else { return nil }
            }
            unmutesLeavingZero = BrightnessSupport.unmutesLeavingZero(muteReply: raw, maximum: limit,
                                                                       mccsVersion: muteVersion)
            if unmutesLeavingZero && knownZeroUnmute && Self.speakerEndpointIsConnected(registryEntryID) {
                nativeMute = false
            } else {
                nativeMute = BrightnessSupport.muteReply(current: raw, maximum: limit, mccsVersion: muteVersion)
            }
        }
        guard wantsMonitorVolume else { return nil }
        let target = BrightnessSupport.SpeakerTarget(displayID: id, path: path,
                                                     connectionGeneration: stateLock.withLock { audioLifetime })
        let canToggleMute = nativeMute != nil && Self.speakerEndpointIsConnected(registryEntryID)
        return (nativeMute != nil, unmutesLeavingZero, muteVersion,
                BrightnessDisplay.Audio(target: target, volume: level.volume, muted: nativeMute, canToggleMute: canToggleMute))
    }

    // MARK: - Display identity

    private static func displayInfoDictionary(_ id: CGDirectDisplayID) -> NSDictionary? {
        guard let create = BrightnessBridge.createInfoDictionary else { return nil }
        return create(id)?.takeRetainedValue() as NSDictionary?
    }

    private static func displayName(_ id: CGDirectDisplayID, info: NSDictionary?,
                                    screenNames: [CGDirectDisplayID: String]) -> String {
        if let name = screenNames[id] { return name }
        if let names = info?["DisplayProductName"] as? [String: String],
           let name = names["en_US"] ?? names.first?.value {
            return name
        }
        return "Display"
    }

    private static func displayIdentity(_ id: CGDirectDisplayID,
                                        info: NSDictionary?) -> BrightnessSupport.DisplayIdentity {
        var identity = BrightnessSupport.DisplayIdentity()
        guard let info else { return identity }
        identity.vendorID = (info[kDisplayVendorID] as? NSNumber)?.int64Value
        identity.productID = (info[kDisplayProductID] as? NSNumber)?.int64Value
        identity.weekOfManufacture = (info[kDisplayWeekOfManufacture] as? NSNumber)?.int64Value
        identity.yearOfManufacture = (info[kDisplayYearOfManufacture] as? NSNumber)?.int64Value
        identity.horizontalImageSize = (info[kDisplayHorizontalImageSize] as? NSNumber)?.int64Value
        identity.verticalImageSize = (info[kDisplayVerticalImageSize] as? NSNumber)?.int64Value
        identity.ioDisplayLocation = info[kIODisplayLocationKey] as? String
        if let names = info["DisplayProductName"] as? [String: String] {
            identity.productName = names["en_US"] ?? names.first?.value
        }
        identity.serialNumber = (info[kDisplaySerialNumber] as? NSNumber)?.int64Value
        return identity
    }

    // MARK: - IORegistry walk

    private struct ExternalService {
        var identity: BrightnessSupport.ServiceIdentity
        var service: CFTypeRef
        var registryEntryID: UInt64?
        var chipAddress: UInt32
    }

    private static func speakerEndpointIsConnected(_ entryID: UInt64?) -> Bool {
        guard let entryID, entryID != 0, let matching = IORegistryEntryIDMatching(entryID) else { return false }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else { return false }
        IOObjectRelease(service)
        return true
    }

    /// External displays hang off the IORegistry as a framebuffer entry
    /// (identity: EDID UUID, product attributes) followed by its AV service
    /// proxy (the I2C endpoint, tagged with its location). Only proxies
    /// marked External accept DDC; the built-in panel's proxy is Embedded.
    private static func externalServices() -> [ExternalService] {
        guard let open = BrightnessBridge.createWithService else { return [] }

        func framebuffer(_ entry: io_service_t, ordinal: Int) -> BrightnessSupport.ServiceIdentity {
            var identity = BrightnessSupport.ServiceIdentity()
            identity.ordinal = ordinal
            identity.edidUUID = Self.property(entry, "EDID UUID") as? String ?? ""
            var path = [CChar](repeating: 0, count: 512)
            if IORegistryEntryGetPath(entry, kIOServicePlane, &path) == KERN_SUCCESS {
                identity.ioDisplayLocation = String(cString: path)
            }
            let attributes = Self.property(entry, "DisplayAttributes") as? NSDictionary
            let product = attributes?["ProductAttributes"] as? NSDictionary
            identity.productName = product?["ProductName"] as? String ?? ""
            identity.serialNumber = (product?["SerialNumber"] as? NSNumber)?.int64Value ?? 0
            return identity
        }

        func endpoint(_ entry: io_service_t, for identity: BrightnessSupport.ServiceIdentity) -> ExternalService? {
            guard Self.property(entry, "Location") as? String == "External",
                  let handle = open(kCFAllocatorDefault, entry)?.takeRetainedValue() else { return nil }
            var identifier: UInt64 = 0
            let status = IORegistryEntryGetRegistryEntryID(entry, &identifier)
            let provider = Self.ancestorProperty(entry, "EPICProviderClass") as? String
            return ExternalService(identity: identity, service: handle,
                                   registryEntryID: status == KERN_SUCCESS ? identifier : nil,
                                   chipAddress: BrightnessSupport.ddcChipAddress(epicProviderClass: provider))
        }

        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        var iterator = io_iterator_t()
        let flags = IOOptionBits(kIORegistryIterateRecursively)
        guard IORegistryEntryCreateIterator(root, kIOServicePlane, flags, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        // Several proxies can follow one framebuffer. Only the next
        // framebuffer advances the ordinal and replaces the identity.
        var current = BrightnessSupport.ServiceIdentity()
        var services: [ExternalService] = []
        while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL {
            defer { IOObjectRelease(entry) }
            var buffer = [CChar](repeating: 0, count: 128)
            guard IORegistryEntryGetName(entry, &buffer) == KERN_SUCCESS else { continue }
            let name = String(cString: buffer)
            if name == "DCPAVServiceProxy" {
                if let service = endpoint(entry, for: current) { services.append(service) }
            } else if name.contains("AppleCLCD2") || name.contains("IOMobileFramebufferShim") {
                current = framebuffer(entry, ordinal: current.ordinal + 1)
            }
        }
        return services
    }

    /// The EPIC endpoint a proxy hangs from names the hardware behind it,
    /// which tells a service behind the HDMI converter apart from the rest.
    /// Search upward rather than trust one exact registry shape.
    private static func ancestorProperty(_ entry: io_service_t, _ key: String) -> AnyObject? {
        IORegistryEntrySearchCFProperty(entry, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                                        IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
    }

    private static func property(_ entry: io_service_t, _ key: String) -> AnyObject? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault,
                                        IOOptionBits(kIORegistryIterateRecursively))?
            .takeRetainedValue()
    }
}

// MARK: - Private symbol bridge

/// The brightness pipelines have no public API. Every symbol resolves once
/// through dlopen/dlsym and the feature degrades gracefully wherever one is
/// missing: no system brightness symbol means no built-in slider, no I2C
/// symbols mean no external sliders, never a crash.
/// Also used by `LidDisplayDimmer` to write the built-in panel directly by
/// ID while the lid is closed, when it is off `CGGetOnlineDisplayList`'s
/// active subset and this class's own display rows do not cover it.
enum BrightnessBridge {
    typealias GetBrightnessFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    typealias SetBrightnessFn = @convention(c) (UInt32, Float) -> Int32
    typealias CreateInfoDictionaryFn = @convention(c) (UInt32) -> Unmanaged<CFDictionary>?
    typealias CreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias WriteI2CFn = @convention(c)
        (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    typealias ReadI2CFn = @convention(c)
        (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private static let displayServicesHandle = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let coreDisplayHandle = dlopen(
        "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY)

    static let getBrightness: GetBrightnessFn? =
        symbol(displayServicesHandle, "DisplayServicesGetBrightness")
    static let setBrightness: SetBrightnessFn? =
        symbol(displayServicesHandle, "DisplayServicesSetBrightness")
    /// What the system's own brightness keys call. It takes a change, not a
    /// level: the reported level moves by that much at once and the
    /// backlight eases after it.
    static let setBrightnessSmooth: SetBrightnessFn? =
        symbol(displayServicesHandle, "DisplayServicesSetBrightnessSmooth")
    static let createInfoDictionary: CreateInfoDictionaryFn? =
        symbol(coreDisplayHandle, "CoreDisplay_DisplayCreateInfoDictionary")
    static let createWithService: CreateWithServiceFn? =
        symbol(coreDisplayHandle, "IOAVServiceCreateWithService")
    static let writeI2C: WriteI2CFn? =
        symbol(coreDisplayHandle, "IOAVServiceWriteI2C")
    static let readI2C: ReadI2CFn? =
        symbol(coreDisplayHandle, "IOAVServiceReadI2C")

    static var ddcAvailable: Bool {
        createWithService != nil && writeI2C != nil && readI2C != nil
    }

    private static func symbol<T>(_ handle: UnsafeMutableRawPointer?, _ name: String) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
}

/// Keyboard backlighting has no public setter. Resolve the system client and
/// its methods at runtime so unsupported hardware or a future removal simply
/// hides the control instead of affecting launch.
private final class KeyboardLightBridge {
    private typealias CopyIDsFn = @convention(c) (NSObject, Selector) -> Unmanaged<AnyObject>?
    private typealias IsBuiltInFn = @convention(c) (NSObject, Selector, UInt64) -> ObjCBool
    private typealias GetBrightnessFn = @convention(c) (NSObject, Selector, UInt64) -> Float
    private typealias SetBrightnessFn = @convention(c)
        (NSObject, Selector, Float, Int32, Bool, UInt64) -> ObjCBool
    private typealias SuspendIdleDimmingFn = @convention(c)
        (NSObject, Selector, Bool, UInt64) -> ObjCBool

    private let client: NSObject
    private let keyboardID: UInt64
    private let getBrightness: GetBrightnessFn
    private let setBrightnessValue: SetBrightnessFn
    private let suspendIdleDimming: SuspendIdleDimmingFn
    private let getSelector = NSSelectorFromString("brightnessForKeyboard:")
    private let setSelector = NSSelectorFromString(
        "setBrightness:fadeSpeed:commit:forKeyboard:")
    private let suspendSelector = NSSelectorFromString("suspendIdleDimming:forKeyboard:")

    init?() {
        guard let framework = Bundle(
            path: "/System/Library/PrivateFrameworks/CoreBrightness.framework"),
              framework.load(),
              let clientClass = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type
        else { return nil }

        let client = clientClass.init()
        let copySelector = NSSelectorFromString("copyKeyboardBacklightIDs")
        let builtInSelector = NSSelectorFromString("isKeyboardBuiltIn:")
        guard let copyIDs: CopyIDsFn = Self.implementation(
            client, selector: copySelector, as: CopyIDsFn.self),
              let isBuiltIn: IsBuiltInFn = Self.implementation(
                client, selector: builtInSelector, as: IsBuiltInFn.self),
              let getBrightness: GetBrightnessFn = Self.implementation(
                client, selector: getSelector, as: GetBrightnessFn.self),
              let setBrightness: SetBrightnessFn = Self.implementation(
                client, selector: setSelector, as: SetBrightnessFn.self),
              let suspendIdleDimming: SuspendIdleDimmingFn = Self.implementation(
                client, selector: suspendSelector, as: SuspendIdleDimmingFn.self),
              let ids = copyIDs(client, copySelector)?.takeRetainedValue() as? [NSNumber],
              let keyboardID = ids.map(\.uint64Value).first(where: {
                  isBuiltIn(client, builtInSelector, $0).boolValue
              })
        else { return nil }

        self.client = client
        self.keyboardID = keyboardID
        self.getBrightness = getBrightness
        self.setBrightnessValue = setBrightness
        self.suspendIdleDimming = suspendIdleDimming
    }

    func brightness() -> Float {
        getBrightness(client, getSelector, keyboardID)
    }

    func setBrightness(_ value: Float) -> Bool {
        _ = suspendIdleDimming(client, suspendSelector, true, keyboardID)
        defer { _ = suspendIdleDimming(client, suspendSelector, false, keyboardID) }
        return setBrightnessValue(client, setSelector, min(max(value, 0), 1), 350,
                                  true, keyboardID).boolValue
    }

    private static func implementation<Function>(
        _ object: NSObject,
        selector: Selector,
        as type: Function.Type
    ) -> Function? {
        guard let cls = object_getClass(object),
              let method = class_getInstanceMethod(cls, selector) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: type)
    }
}

/// CoreGraphics exposes display reconfiguration publicly but keeps the one
/// operation that marks a connected display enabled or disabled private. The
/// symbol is resolved dynamically so an OS that removes it simply disables
/// the button instead of preventing the app from launching.
private enum DisplayConfigurationBridge {
    typealias ConfigureEnabledFn = @convention(c) (CGDisplayConfigRef, UInt32, Bool) -> Int32

    private static let coreGraphicsHandle = dlopen(
        "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)

    static let configureEnabled: ConfigureEnabledFn? = {
        guard let coreGraphicsHandle,
              let pointer = dlsym(coreGraphicsHandle, "CGSConfigureDisplayEnabled") else { return nil }
        return unsafeBitCast(pointer, to: ConfigureEnabledFn.self)
    }()
}
