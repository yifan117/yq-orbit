// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import AppKit
import Metal
import QuartzCore

/// Pushes the built-in XDR display past its regular maximum brightness by
/// using the panel's HDR headroom for everything on screen.
///
/// Mechanism: click-through overlay windows covering the screen (its two
/// halves, see `ExtraBrightnessSupport.overlayFrames`) each hold a Metal layer
/// whose compositing filter is "multiply". The layer renders a solid gray
/// above 1.0 in extended linear sRGB, so the window server multiplies every
/// pixel beneath it into the extended range the panel reserves for HDR:
/// whites get brighter, blacks stay black, contrast is preserved. Showing
/// extended range content is also exactly what makes macOS engage the
/// panel's headroom, so the overlay bootstraps itself: it starts with a
/// small boost and ramps up as the reported headroom rises.
///
/// Rendering uses public APIs; window placement uses the island's runtime-
/// resolved private Space helper, with the previous placement as a fallback.
/// macOS controls the panel: thermal or power pressure can shrink the
/// headroom at any time and the poll adapts.
/// The overlay dies with the app, so no display state can outlive a crash.
/// No windows, timers or observers exist while the feature is off.
final class ExtraBrightnessService: ObservableObject {
    static let shared = ExtraBrightnessService()

    /// A built-in display with EDR headroom exists (feature can work here).
    @Published private(set) var supported = false
    /// The boost is currently visible on the panel.
    @Published private(set) var boosting = false

    // Keep each window paired with the drawable source it presents.
    private struct Surface {
        let window: NSWindow
        let layer: CAMetalLayer
    }

    private var halves: [Surface] = []
    private var overlayWindows: [NSWindow] { halves.map(\.window) }
    private var trigger: Surface?
    private var triggerWindow: NSWindow? { trigger?.window }
    /// A Space of the overlay's own (the island's helper), holding every
    /// window above. On macOS 27 Mission Control drops each window of the
    /// current desktop that a larger window above covers, see-through or
    /// not, so any screen-sized overlay on the desktop emptied that desktop's
    /// thumbnail down to the wallpaper (#3292). Here the overlay belongs to
    /// no desktop and is never counted. Rebuilt with the windows, which must
    /// join before they first show. Nil when the symbols are missing: the
    /// windows then stay on every desktop as before.
    private var overlaySpace: NotchOverlaySpace?
    private var metalDevice: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var pollTimer: Timer?
    private var nativeCaptureActive = false
    private var nativeCaptureCheckPending = false
    private var nativeCaptureGeneration = 0
    private var screenObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    /// While the screens sleep the compositor stops recycling drawables and
    /// nextDrawable would stall the main thread, so presents pause and a
    /// fresh render happens on wake.
    private var screensAsleep = false
    private var history = ExtraBrightnessSupport.BoostHistory()
    /// The display the overlay was built for. Fullscreen video makes the
    /// same panel re-announce itself (refresh rate and EDR mode changes);
    /// those must reuse the live windows, not rebuild them.
    private var overlayDisplayID: UInt32?

    private init() {}

    func syncWithPreferences() {
        refreshSupported()
        let enabled = AppFeature.extraBrightness.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.extraBrightnessEnabled)
        if enabled, supported {
            start()
        } else if enabled {
            installObserver()
            stop(preservingObservers: true)
        } else {
            stop()
        }
    }

    /// Re-applies a level change immediately instead of waiting for the poll.
    /// The slider is user feedback, so it bypasses the smoothing ramp.
    func levelDidChange() {
        guard pollTimer != nil else { return }
        renderIfNeeded(immediate: true)
    }

    // MARK: - Detection

    /// The Mac's model identifier (for example Mac16,1), the primary signal
    /// for a real XDR panel: names and headroom values from NSScreen proved
    /// unreliable across machines and macOS versions.
    private static let modelIdentifier: String? = {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }()

    /// Which sustainable boost curve this panel generation takes.
    private static let panelReference = ExtraBrightnessSupport.panelReference(model: modelIdentifier)

    private static func builtInXDRScreen() -> NSScreen? {
        NSScreen.screens.first { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return false }
            return CGDisplayIsBuiltin(number.uint32Value) != 0
                && ExtraBrightnessSupport.isSupportedPanel(
                    model: modelIdentifier,
                    localizedName: screen.localizedName,
                    potentialEDR: Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue))
        }
    }

    /// The screen the overlay was built for. Which panel qualifies moves only
    /// with the display topology, and `didChangeScreenParametersNotification`
    /// already tracks that into `overlayDisplayID`, so the poll looks the
    /// display up instead of re-deriving it with `builtInXDRScreen()` four
    /// times a second. Both walk `NSScreen.screens` reading
    /// `deviceDescription`; what this drops is the per-screen
    /// `CGDisplayIsBuiltin` call and, on the built-in panel, `localizedName`
    /// and `maximumPotentialExtendedDynamicRangeColorComponentValue` through
    /// `isSupportedPanel` — a small saving on the main thread, and an answer
    /// that could not have changed since the last screen-change notification.
    private var overlayScreen: NSScreen? {
        guard let overlayDisplayID else { return nil }
        return NSScreen.screens.first { Self.displayID(of: $0) == overlayDisplayID }
    }

    private func refreshSupported() {
        let now = Self.builtInXDRScreen() != nil
        if supported != now { supported = now }
    }

    // MARK: - Lifecycle

    private func start() {
        guard pollTimer == nil else { return }
        guard let screen = Self.builtInXDRScreen() else { return }
        showOverlay(on: screen)
        installObserver()
        // Four presents a second: the headroom grant follows recent extended
        // range presents and macOS revokes it about a second after they stop,
        // so this heartbeat keeps a comfortable margin while costing nothing.
        // The common modes keep it beating while one of the app's menus,
        // sliders or alerts tracks the mouse; the default mode alone pauses
        // there, long enough for the grant to lapse.
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.checkNativeCapture()
            self?.renderIfNeeded()
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        checkNativeCapture()
        renderIfNeeded()
    }

    func stop() {
        stop(preservingObservers: false)
    }

    private func stop(preservingObservers: Bool) {
        guard pollTimer != nil || !overlayWindows.isEmpty || screenObserver != nil else { return }
        pollTimer?.invalidate()
        pollTimer = nil
        nativeCaptureGeneration &+= 1
        nativeCaptureCheckPending = false
        nativeCaptureActive = false
        if !preservingObservers { removeObserver() }
        removeSurfaces()
        history = .init()
        if boosting { boosting = false }
    }

    private func installObserver() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in
            self?.handleScreenChange()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification,
                                  object: nil, queue: .main) { [weak self] _ in
                self?.screensAsleep = true
            },
            workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification,
                                  object: nil, queue: .main) { [weak self] _ in
                self?.screensAsleep = false
                self?.renderIfNeeded()
            },
            workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                  object: nil, queue: .main) { [weak self] _ in
                self?.handleActiveSpaceChange()
            },
        ]
    }

    private func removeObserver() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        let workspace = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { workspace.removeObserver(observer) }
        workspaceObservers = []
        screensAsleep = false
    }

    /// The windows sit in their own Space (or, without it, on every Space), so
    /// a desktop or fullscreen change normally needs nothing beyond a fresh
    /// present. Rebuilding stays as the fallback for what can still move the
    /// ground under it: a different built-in display, or AppKit reporting
    /// that a desktop-resident window is not there. AppKit never reports
    /// windows of the own Space as on the active Space, so that check would
    /// rebuild, and blink the boost, on every switch.
    private func handleActiveSpaceChange() {
        guard pollTimer != nil else { return }
        guard let screen = Self.builtInXDRScreen() else {
            handleScreenChange()
            return
        }
        if !overlayWindows.isEmpty, let triggerWindow,
           ExtraBrightnessSupport.canReuseSpaceWindows(
               sameDisplay: overlayDisplayID == Self.displayID(of: screen),
               inOwnSpace: overlaySpace != nil,
               overlayOnActiveSpace: overlayWindows.allSatisfy(\.isOnActiveSpace),
               triggerOnActiveSpace: triggerWindow.isOnActiveSpace) {
            renderIfNeeded()
            return
        }
        showOverlay(on: screen)
        renderIfNeeded()
    }

    private func handleScreenChange() {
        refreshSupported()
        let enabled = AppFeature.extraBrightness.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.extraBrightnessEnabled)
        guard enabled else {
            stop()
            return
        }
        guard let screen = Self.builtInXDRScreen() else {
            // Built-in display gone (clamshell): release everything; the
            // preference stays on and a later screen change brings it back.
            stop(preservingObservers: true)
            return
        }
        guard pollTimer != nil else {
            start()
            return
        }
        // The same panel re-announces itself in storms: an EDR headroom ramp
        // alone fires this notification over a hundred times in two seconds
        // (measured), and HDR video starting or going fullscreen ramps the
        // headroom every time. Rebuilding the overlay for each one blinked
        // the boost off and on; with the panel and frame unchanged nothing
        // happens here at all and the poll keeps its own pace.
        if !overlayWindows.isEmpty, overlayDisplayID == Self.displayID(of: screen) {
            let frames = ExtraBrightnessSupport.overlayFrames(for: screen.frame)
            if overlayWindows.map(\.frame) != frames {
                for (window, frame) in zip(overlayWindows, frames) {
                    window.setFrame(frame, display: false)
                }
                triggerWindow?.setFrame(Self.triggerFrame(on: screen), display: false)
                renderIfNeeded()
            }
        } else {
            showOverlay(on: screen)
            renderIfNeeded()
        }
    }

    private static func displayID(of screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func triggerFrame(on screen: NSScreen) -> NSRect {
        NSRect(x: screen.frame.maxX - 1, y: screen.frame.minY, width: 1, height: 1)
    }

    /// Neither window list option works for finding the blocked sheet
    /// directly: `.optionOnScreenOnly` never lists it, because failing to
    /// reach the screen while this overlay is up is the bug itself, and
    /// `.optionAll` carries dozens of stale windows AMSUIPaymentViewService
    /// leaves registered from earlier purchase attempts long after they are
    /// dismissed (confirmed live: over 60 on a machine used for nothing but
    /// this repro), so owner name alone over-matches indefinitely.
    ///
    /// SecurityAgent owns the Touch ID / password panel for admin prompts
    /// and is a real running application for as long as its panel is up, so
    /// it can be checked directly. The Mac App Store's purchase sheet has no
    /// equally clean signal, so this falls back to the one thing already
    /// confirmed to fix that case: the Store itself being frontmost.
    private static func systemAuthorizationUIIsActive() -> Bool {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.SecurityAgent").isEmpty {
            return true
        }
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.AppStore"
    }

    private func checkNativeCapture() {
        guard !screensAsleep, !nativeCaptureCheckPending else { return }
        nativeCaptureCheckPending = true
        let generation = nativeCaptureGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let captureWindows = ExtraBrightnessSupport.nativeCaptureWindowNumbers()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.nativeCaptureGeneration == generation else { return }
                self.nativeCaptureCheckPending = false
                let active = ExtraBrightnessSupport.nativeCaptureSelectorReceivesInput(captureWindows)
                guard self.nativeCaptureActive != active else { return }
                self.nativeCaptureActive = active
                self.renderIfNeeded()
            }
        }
    }

    /// The windows belong to every Space and sit out Exposé. Bound to a single
    /// Space it travelled with that Space: swiping to another desktop slid the
    /// overlay off screen for the whole animation, taking the boost with it
    /// until the transition ended and a rebuild brought it back (measured).
    /// Resident everywhere there is no handoff at all, and the presents that
    /// hold the panel's headroom never pause. `.canJoinAllApplications` keeps
    /// the boost from dropping as video enters or leaves full screen; removing
    /// it was tried against the purchase-sheet bug below and did not help, so
    /// it stays.
    private static let overlayCollectionBehavior: NSWindow.CollectionBehavior = [
        .ignoresCycle, .fullScreenAuxiliary, .canJoinAllApplications,
        .canJoinAllSpaces, .stationary,
    ]

    /// Desktop and window-overview transitions composite above ordinary
    /// screen-saver windows, so the multiplier and its headroom trigger stay
    /// at the display-shield level to remain in the final picture.
    private static let overlayWindowLevel = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))

    // MARK: - Overlay

    private func removeSurfaces() {
        for surface in halves { surface.window.orderOut(nil) }
        trigger?.window.orderOut(nil)
        halves.removeAll()
        trigger = nil
        overlayDisplayID = nil
        overlaySpace?.close()
        overlaySpace = nil
        commandQueue = nil
        metalDevice = nil
    }

    private enum Role { case multiply, trigger }

    private static func makeSurface(_ role: Role, frame: CGRect, device: MTLDevice) -> Surface {
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.collectionBehavior = overlayCollectionBehavior
        window.level = overlayWindowLevel
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.sharingType = .none

        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .rgba16Float
        layer.wantsExtendedDynamicRangeContent = true
        layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        switch role {
        case .multiply:
            layer.isOpaque = false
            layer.compositingFilter = "multiply"
            layer.drawableSize = CGSize(width: 2, height: 2)
        case .trigger:
            layer.drawableSize = CGSize(width: 1, height: 1)
        }
        let bounds = CGRect(origin: .zero, size: frame.size)
        layer.frame = bounds
        let view = NSView(frame: bounds)
        view.wantsLayer = true
        view.layer = layer
        window.contentView = view
        return Surface(window: window, layer: layer)
    }

    private func showOverlay(on screen: NSScreen) {
        removeSurfaces()
        overlaySpace = NotchOverlaySpace()
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        metalDevice = device
        commandQueue = queue
        overlayDisplayID = Self.displayID(of: screen)
        halves = ExtraBrightnessSupport.overlayFrames(for: screen.frame).map {
            Self.makeSurface(.multiply, frame: $0, device: device)
        }
        // Schedule the previous gain before revealing either half. Both must
        // join the dedicated Space before the first window becomes visible.
        render(wait: true)
        for half in halves { overlaySpace?.add(half.window) }
        for half in halves { half.window.orderFrontRegardless() }

        let pixel = Self.makeSurface(.trigger, frame: Self.triggerFrame(on: screen), device: device)
        trigger = pixel
        presentTrigger(wait: true)
        overlaySpace?.add(pixel.window)
        pixel.window.orderFrontRegardless()
    }

    // A plain EDR pixel sustains the grant even when multiplication alone
    // would lose it. Present it independently of the paired overlay drawables.
    private func presentTrigger(wait: Bool = false) {
        if let trigger { _ = present([trigger], grey: 1.8, wait: wait) }
    }

    /// Renders the multiply color for the current level and headroom, every
    /// poll tick. Both layers keep presenting for as long as the boost is on:
    /// macOS grants the panel's headroom in response to presented extended
    /// range content and revokes it moments after presents stop, which
    /// visibly dropped the boost after a second on XDR hardware. Two tiny
    /// clear passes per tick cost nothing measurable. The rendered factor
    /// moves one smoothing step per tick (with a grace window over transient
    /// dropouts), so a grant wobbling under HDR video reads as a gentle
    /// drift instead of stepped flashes; `immediate` (the level slider)
    /// snaps straight to the target.
    private func renderIfNeeded(immediate: Bool = false) {
        guard !screensAsleep else { return }
        guard let screen = overlayScreen, !halves.isEmpty else { return }
        // SecurityAgent's Touch ID / password panel and the Mac App Store's
        // PassKit purchase-authorization sheet (used even for free "Get"
        // installs) both stayed permanently hidden behind this overlay while
        // it was up, regardless of window level or collection behavior.
        // `systemAuthorizationUIIsActive()` covers exactly two signals:
        // SecurityAgent running, or the App Store being frontmost. Nothing
        // needs the boost while either is true, so stepping out of the way
        // costs nothing. It does NOT cover a purchase sheet opened from a
        // third-party app's own in-app purchase flow — that would not make
        // the App Store frontmost, and neither signal here is confirmed to
        // catch it; that path is still untested and may still be affected.
        guard !Self.systemAuthorizationUIIsActive(), !nativeCaptureActive else {
            overlayWindows.forEach { $0.orderOut(nil) }
            triggerWindow?.orderOut(nil)
            return
        }
        for window in overlayWindows where !window.isVisible { window.orderFrontRegardless() }
        if let triggerWindow, !triggerWindow.isVisible { triggerWindow.orderFrontRegardless() }
        presentTrigger()
        let level = Double(UserDefaults.standard.integer(forKey: DefaultsKey.extraBrightnessLevel)) / 100.0
        let headroom = Double(screen.maximumExtendedDynamicRangeColorComponentValue)
        let potential = Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
        history.update(level: level, current: headroom, potential: potential,
                       reference: Self.panelReference, immediate: immediate)
        render()
    }

    private func render(wait: Bool = false) {
        guard present(halves, grey: history.factor, wait: wait) else { return }
        let visible = history.factor > 1.001
        if boosting != visible { boosting = visible }
    }

    /// A group shares one command buffer. If any drawable or encoder is
    /// missing, abandon the entire frame to avoid a seam between halves.
    private func present(_ surfaces: [Surface], grey: Double, wait: Bool) -> Bool {
        let frames = surfaces.compactMap { $0.layer.nextDrawable() }
        guard !frames.isEmpty, frames.count == surfaces.count,
              let buffer = commandQueue?.makeCommandBuffer() else { return false }

        let colour = MTLClearColor(red: grey, green: grey, blue: grey, alpha: 1)
        for frame in frames {
            let pass = MTLRenderPassDescriptor()
            let attachment = pass.colorAttachments[0]!
            attachment.loadAction = .clear
            attachment.storeAction = .store
            attachment.texture = frame.texture
            attachment.clearColor = colour
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
            encoder.endEncoding()
            buffer.present(frame)
        }
        buffer.commit()
        if wait { buffer.waitUntilScheduled() }
        return true
    }
}
