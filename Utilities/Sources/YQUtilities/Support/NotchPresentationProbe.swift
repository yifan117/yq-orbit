// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: share probe measurements and isolate window scenarios.

#if YQUTILITIES_DEVELOPMENT
import AppKit
import SwiftUI
import QuartzCore

/// Exercises the production window host without touching user preferences, files,
/// clipboard, keyboard input or hardware controls. Tests keep the window
/// invisible; the separate, explicitly requested notice preview is visible.
enum NotchPresentationProbe {
    private static let requestsGlass = CommandLine.arguments.contains("--glass")

    /// Exercise the production backdrop, including its native glass rendering,
    /// without changing the app's preferences or making the test windows visible.
    private static func surface(_ presentation: NotchBackdropPresentation) -> AnyView {
        AnyView(NotchSurfaceBackground(presentation: presentation, glass: requestsGlass)
            .environment(\.colorScheme, .dark))
    }

    /// The floating buttons take the same glass choice as `surface`. The suite
    /// is only registered, so nothing is written to disk.
    private static let glassDefaults: UserDefaults = {
        let defaults = UserDefaults(suiteName: "com.yqsoftware.utilities.tests.notch-presentation")!
        defaults.register(defaults: [DefaultsKey.notchLiquidGlassEnabled: requestsGlass])
        return defaults
    }()

    /// Reduce Transparency and Increase Contrast keep the buttons solid.
    private static var quickAccessGlass: Bool {
        guard #available(macOS 26, *), requestsGlass else { return false }
        let workspace = NSWorkspace.shared
        let solid = workspace.accessibilityDisplayShouldReduceTransparency || workspace.accessibilityDisplayShouldIncreaseContrast
        return !solid
    }

    private static func quickAccess(_ motion: NotchQuickAccessMotion, _ backdrop: NotchBackdropPresentation) -> AnyView {
        AnyView(NotchQuickAccessView(service: .shared, motion: motion, backdrop: backdrop).defaultAppStorage(glassDefaults))
    }

    private static func advance(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// An AppKit frame can round a fractional camera inset by half a point.
    private static func matchesNativeFrame(_ actual: CGRect, _ expected: CGRect) -> Bool {
        let components: [KeyPath<CGRect, CGFloat>] = [\.minX, \.minY, \.width, \.height]
        return components.allSatisfy { abs(actual[keyPath: $0] - expected[keyPath: $0]) <= 0.5 }
    }

    private static func checkBackdrop(_ host: NotchWindowHost, failures: inout [String]) {
        host.synchronizeBackdropProbe()
        let background = host.backdropProbeFrame
        let visible = host.visibleFrame.size
        var contour = CGRect(origin: .zero, size: visible)
        if let gap = host.silhouetteProbeFloatingGap {
            contour = NotchLayout.capsuleBody(in: contour, gap: gap)
        }
        let widthError = abs(background.width - contour.width)
        let heightError = abs(background.height - contour.height)
        if !host.backdropProbeFollowsSilhouette {
            failures.append("backdrop contour differs from the animated silhouette")
        }
        if max(widthError, heightError) > 2 || abs(background.minY - contour.minY) > 0.5 {
            failures.append("backdrop detached from the animated silhouette: \(background), visible \(visible)")
        }
        if !host.backdropProbeIndependent { failures.append("content transition obscured the backdrop") }
    }

    /// Use the actual shoulder so the same test works on a short simulated notch.
    private static func hangingSilhouetteIsUpright(_ path: CGPath) -> Bool {
        let bounds = path.boundingBoxOfPath
        guard !bounds.isEmpty, bounds.height > 2 else { return false }
        let column = bounds.minX + NotchLayout.shoulder(height: bounds.height)
        let strip = bounds.insetBy(dx: 0, dy: 1)
        let top = CGPoint(x: column, y: strip.minY)
        let bottom = CGPoint(x: column, y: strip.maxY)
        return path.contains(top) && !path.contains(bottom)
    }

    private static func screenGeometry(_ screen: NSScreen) -> NotchGeometry {
        let inset = screen.safeAreaInsets.top
        return NotchGeometry(screen: screen.frame, safeAreaTop: inset, cameraWidth: inset > 0 ? 210 : 0)
    }

    private static func hiddenHost(_ geometry: NotchGeometry, size: CGSize,
                                   shortcuts: ((NotchQuickAccessMotion, NotchBackdropPresentation) -> AnyView)? = nil)
        -> NotchWindowHost {
        let host = NotchWindowHost(content: AnyView(Color.clear), geometry: geometry, size: size,
                                   background: surface, quickAccess: shortcuts)
        host.panel.alphaValue = 0
        host.panel.ignoresMouseEvents = true
        host.panel.orderFrontRegardless()
        return host
    }

    /// Native host contracts run with transparent panels. A second geometry
    /// exercises relocation even on one display; only a physical second display
    /// can establish that the handoff looks continuous on both screens.
    private static func checkRelocation(screen: NSScreen) -> [String] {
        var failures: [String] = []
        let geometry = NotchGeometry(screen: screen.frame, safeAreaTop: 32, cameraWidth: 210)
        let destination = NSScreen.screens.first { $0.frame != screen.frame }?.frame
            ?? screen.frame.offsetBy(dx: screen.frame.width, dy: 0)
        let away = NotchGeometry(screen: destination, safeAreaTop: 0, cameraWidth: 0, silhouette: .capsule)
        for ignored in [false, true] {
            let host = NotchWindowHost(content: AnyView(Color.clear), geometry: geometry, size: geometry.expanded,
                                      quickAccess: { _, _ in AnyView(Color.clear) })
            host.panel.alphaValue = 0
            let panel = host.panel
            func presentHome(shortcuts: Bool = false) {
                host.present(size: geometry.expanded, geometry: geometry, animated: false,
                             quickAccess: shortcuts ? .initial : nil)
            }
            func arrived() -> Bool {
                panel.isVisible && panel.ignoresMouseEvents == ignored && panel.alphaValue == 0
                    && host.contentProbeOpacity == 1
            }
            func cancelled() -> Bool {
                !panel.isVisible && !panel.holdsWave && !host.canRelocateOnScreen()
            }

            host.setMouseEventsIgnored(ignored)
            presentHome(shortcuts: true)
            panel.orderFrontRegardless()
            let departed = host.orderOutForRelocation() && !panel.isVisible
            let pending = departed && host.canRelocateOnScreen() && host.orderOutForRelocation()
            if !pending { failures.append("a repeated display move lost its pending native arrival") }
            presentHome(shortcuts: true)
            host.orderFrontForRelocation()
            if !arrived() || panel.holdsWave {
                failures.append("relocation changed the panel's mouse policy, opacity or content")
            }

            // Hiding and reopening before the queued arrival must still show
            // the island, at the same requested size and with the saved policy.
            _ = host.orderOutForRelocation()
            host.hide(animated: true)
            if host.panel.isVisible || !host.panel.ignoresMouseEvents || host.targetSize.height != 0
                || host.quickAccessProbeInteractive || host.panel.holdsWave {
                failures.append("hiding during relocation did not finish the ordinary hide lifecycle")
            }
            presentHome(shortcuts: true)
            host.orderFrontForRelocation()
            if !arrived() || !host.quickAccessProbeInteractive {
                failures.append("reopening during relocation lost input, content or floating controls")
            }

            // Change policy on opposite sides of the hide, then exercise both
            // an ordinary arrival and a cancelled arrival.
            for cancel in [false, true] {
                _ = host.orderOutForRelocation()
                if !cancel { host.setMouseEventsIgnored(!ignored) }
                host.hide(animated: false)
                if cancel { host.setMouseEventsIgnored(ignored) } else { presentHome() }
                host.orderFrontForRelocation()
                if cancel {
                    if panel.isVisible || panel.holdsWave {
                        failures.append("a cancelled arrival revealed a hidden island")
                    }
                    presentHome()
                    panel.orderFrontRegardless()
                    if panel.ignoresMouseEvents != ignored || host.contentProbeOpacity != 1 {
                        failures.append("reopening after a cancelled arrival lost the updated mouse policy or content")
                    }
                } else if panel.ignoresMouseEvents == ignored {
                    failures.append("hiding a relocation lost a mouse policy changed during the move")
                }
            }

            func interruptArrival(with action: @escaping () -> Void) {
                _ = host.orderOutForRelocation()
                host.probeOnNextLayout(action)
                host.orderFrontForRelocation()
            }
            interruptArrival { host.hide(animated: false) }
            if !cancelled() { failures.append("a hide during arrival layout failed to cancel the native reveal") }
            presentHome()
            panel.orderFrontRegardless()
            interruptArrival {
                _ = host.orderOutForRelocation()
                host.present(size: away.expanded, geometry: away, animated: false)
            }
            let redirected = !panel.isVisible && host.canRelocateOnScreen()
            if !redirected { failures.append("arrival layout let an older move reveal a newer destination") }
            host.orderFrontForRelocation()

            // A screen change during a live shape/content animation settles on
            // the destination and releases the waiters exactly once.
            host.present(size: geometry.collapsed, geometry: geometry, animated: false)
            host.present(size: geometry.expanded, geometry: geometry, animated: true,
                         transitionContent: .reveal, quickAccess: .initial)
            var settled = 0
            host.whenSettled { settled += 1 }
            advance(0.06)
            _ = host.orderOutForRelocation()
            host.present(size: away.expanded, geometry: away, animated: true, quickAccess: .initial)
            advance(0.04)
            let finished = settled == 1 && host.contentProbeOpacity == 1
            if panel.isVisible || !finished {
                failures.append("a screen change during animation revealed early or retained its old transition")
            }
            host.orderFrontForRelocation()
            let anchored = abs(destination.maxY - panel.frame.maxY) <= 0.5
            let unchanged = panel.ignoresMouseEvents == ignored && panel.alphaValue == 0
            if !panel.isVisible || !anchored || !unchanged {
                failures.append("an animated island failed to arrive with its geometry and interaction intact")
            }
            _ = host.orderOutForRelocation()
            host.close()
            host.orderFrontForRelocation()
            if !cancelled() {
                failures.append("a late arrival revived a closed native host")
            }
        }
        return failures
    }

    private static func checkHiddenReveal(screen: NSScreen) -> [String] {
        var failures: [String] = []
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for (safeArea, silhouette): (CGFloat, NotchSilhouette) in [(0, .notch), (32, .notch), (0, .capsule)] {
            let geometry = NotchGeometry(screen: screen.frame, safeAreaTop: safeArea,
                                         cameraWidth: safeArea > 0 ? 210 : 0, silhouette: silhouette)
            let host = NotchWindowHost(content: AnyView(Color.clear), geometry: geometry, size: geometry.collapsed, background: surface,
                                      quickAccess: quickAccess)
            host.panel.alphaValue = 0
            host.panel.ignoresMouseEvents = true
            func reveal(_ size: CGSize) {
                host.present(size: size, geometry: geometry, animated: true, quickAccess: .initial,
                             revealFromHidden: true, usesGlass: true)
            }
            func ready(_ size: CGSize) -> Bool {
                abs(host.visibleFrame.height - size.height) <= 0.5 && host.quickAccessProbeInteractive
            }
            let edge = CGPoint(x: screen.frame.midX, y: screen.frame.maxY)
            func checkOpening(_ size: CGSize, index: Int, interrupt: Bool) {
                host.panel.orderOut(nil)
                reveal(size)
                if host.quickAccessProbeInteractive && !reduceMotion {
                    failures.append("hidden reveal exposed floating controls before the island")
                }
                host.panel.orderFrontRegardless()
                advance(0.08)
                let height = host.visibleFrame.height
                if !reduceMotion && !(height > 0 && height < size.height) {
                    failures.append("hidden reveal has no intermediate frames (opening \(index), safe area \(safeArea))")
                }
                let anchors = [host.panel.frame.maxY, host.contentTopOnScreen]
                if anchors.contains(where: { abs($0 - edge.y) > 0.5 }) || !host.containsHover(edge) {
                    failures.append("hidden reveal detached from the screen edge or lost stationary hover")
                }
                let unrevealed = CGPoint(x: edge.x, y: host.panel.frame.maxY - size.height + 2)
                if !reduceMotion && host.contains(unrevealed) {
                    failures.append("hidden reveal accepted clicks in unrevealed content")
                }
                if interrupt { return }
                advance(1)
                if !ready(size) { failures.append("hidden reveal failed to settle with usable floating controls") }
            }
            checkOpening(geometry.expanded, index: 0, interrupt: false)
            checkOpening(geometry.expanded, index: 1, interrupt: true)
            checkOpening(geometry.peek, index: 2, interrupt: false)
            host.hide(animated: true)
            let before = host.resizeCount
            for _ in 0..<10 { host.hide(animated: true) }
            if !reduceMotion && before != host.resizeCount {
                failures.append("repeated hidden refreshes restarted the withdrawal")
            }
            advance(NotchQuickAccessLayout.withdrawalDuration + 0.08)
            checkBackdrop(host, failures: &failures)
            if !reduceMotion {
                let height = host.visibleFrame.height
                if !host.panel.isVisible || height <= 0 || height >= geometry.peek.height {
                    failures.append("hidden withdrawal has no intermediate frames")
                }
            }
            let inactive = !host.quickAccessProbeInteractive && host.panel.ignoresMouseEvents
            if !inactive { failures.append("departing island or floating controls retained mouse input") }
            reveal(geometry.expanded)
            host.panel.orderFrontRegardless()
            advance(1)
            if !host.panel.isVisible || !ready(geometry.expanded) || !host.panel.ignoresMouseEvents {
                failures.append("reopening during withdrawal lost the island, controls or prior mouse policy")
            }
            host.hide(animated: true)
            advance(1)
            if host.panel.isVisible || host.quickAccessProbeInteractive || host.quickAccessProbeTrackingAreas != 0 {
                failures.append("settled withdrawal left a window or floating control active")
            }
            reveal(geometry.expanded)
            host.panel.orderFrontRegardless()
            advance(0.08)
            host.hide(animated: true)
            advance(1)
            if host.panel.isVisible { failures.append("closing during reveal failed to hide the island") }

            for hidden in [true, false] {
                let size = hidden ? geometry.expanded : geometry.peek
                host.panel.orderOut(nil)
                host.present(size: size, geometry: geometry, animated: !hidden, revealFromHidden: hidden, usesGlass: true)
                host.panel.orderFrontRegardless()
                advance(0.03)
                if host.visibleFrame.size != size {
                    failures.append(hidden ? "nonanimated hidden reveal did not present its final size immediately"
                                    : "ordinary first presentation unexpectedly animated from a hidden panel")
                }
            }
            // On a hidden panel only opacity should animate. The page waits
            // until the island has reached its final dimensions.
            let panel = host.panel
            panel.orderOut(nil)
            host.present(size: geometry.expanded, geometry: geometry, animated: true,
                         transitionContent: .reveal, usesGlass: true)
            let fading = host.contentProbeAnimating
            let transformed = host.contentProbeBlurred || host.contentProbeGrowing
            if transformed { failures.append("a page opened at once blurred or grew as if the island moved") }
            panel.orderFrontRegardless()
            advance(0.02)
            let premature = !fading || host.contentProbeOpacity > 0.01
            if premature { failures.append("a page opened at once showed before the island reached its size") }
            advance(0.3)
            let complete = host.visibleFrame.size == geometry.expanded && host.contentProbeOpacity == 1
            if !complete { failures.append("a page opened at once did not appear once the island reached its size") }
            host.hide(animated: true)
            host.hide(animated: false)
            if panel.isVisible { failures.append("nonanimated withdrawal did not hide the island immediately") }
            host.close()
        }
        return failures
    }

    /// An explicitly requested preview uses the real notice and animation host,
    /// with no connection, audio adjustment or preference change.
    private static func previewNoticeAndExit(title: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard let screen = NSScreen.main else { print("NOTCH PREVIEW FAILED: no display"); exit(1) }
        var cameraWidth: CGFloat = 0
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            cameraWidth = max(right.minX - left.maxX, 0)
        }
        var measurements = NotchMenuBarMeasurements()
        let geometry = NotchGeometry(screen: screen.frame, safeAreaTop: screen.safeAreaInsets.top,
            cameraWidth: cameraWidth, menuBarHeight: measurements.height(
                displayID: screen.notchDisplayID, frame: screen.frame, visibleTop: screen.visibleFrame.maxY,
                scale: screen.backingScaleFactor, statusBarThickness: NSStatusBar.system.thickness))
        let notice = NotchNotice(event: .accessory, title: FeatureStrings.notchActivities(L10n.shared.language).connected,
                                detail: title, symbol: NotchAccessorySupport.symbol(name: title, majorClass: 0x04, minorClass: 0x06))
        let wings = notice.wings(in: geometry)
        let size = geometry.noticeSize(wings: wings)
        var shifted = geometry
        shifted.surfaceShift = geometry.noticeShift(wings)
        let content = NotchNoticeView(notice: notice, geometry: geometry)
            .frame(width: size.width, height: size.height).background(Color.black.offset(x: shifted.surfaceShift))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        let idle = geometry.restingSize(showsContent: false)
        let host = NotchWindowHost(content: AnyView(content), geometry: geometry, size: idle)
        host.panel.ignoresMouseEvents = true
        host.panel.title = "Connection preview"
        host.panel.orderFrontRegardless()
        let opening = DispatchTime.now() + 1
        let closing = opening + NotchEvent.accessory.duration
        DispatchQueue.main.asyncAfter(deadline: opening) {
            host.present(size: size, geometry: shifted, animated: true, transitionContent: .reveal)
        }
        DispatchQueue.main.asyncAfter(deadline: closing) {
            host.present(size: idle, geometry: geometry, animated: true, transitionContent: .dismiss)
        }
        DispatchQueue.main.asyncAfter(deadline: closing + 1) {
            host.close()
            print("NOTCH NOTICE PREVIEW OK")
            exit(0)
        }
        app.run()
        exit(1)
    }

    /// Reads the bounds the window server currently shows for a window; while
    /// Mission Control animates a frame change these trail the requested frame.
    private static func serverSize(of window: NSWindow) -> CGSize? {
        guard window.windowNumber > 0,
              let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(window.windowNumber))
                            as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
              let width = bounds["Width"], let height = bounds["Height"] else { return nil }
        return CGSize(width: width, height: height)
    }

    /// Record the first wrong server frame during motion, then probe again
    /// after the window has had time to release its reserved bounds.
    private static func checkServerFrames(_ host: NotchWindowHost, geometry: NotchGeometry,
                                          expanded: Bool, failures: inout [String]) {
        func mismatch() -> CGSize? {
            guard let actual = serverSize(of: host.panel) else { return nil }
            let target = host.panel.frame.size
            let error = max(abs(target.width - actual.width), abs(target.height - actual.height))
            return error > 0.5 ? actual : nil
        }

        let size = expanded ? geometry.expanded : geometry.collapsed
        let previous = host.concealedFrameChanges
        host.present(size: size, geometry: geometry, animated: true, transitionContent: expanded ? .reveal : .dismiss,
                     quickAccess: expanded ? .initial : nil, usesGlass: expanded)
        var complete = false
        host.whenSettled { complete = true }
        let deadline = Date().addingTimeInterval(3)
        var wrong: CGSize?
        while !complete && Date() < deadline {
            advance(0.008)
            wrong = mismatch()
            if wrong != nil { break }
        }
        if let shown = wrong ?? mismatch() {
            failures.append("Mission Control animated the island's frame to \(size): showing \(shown), reserved \(host.panel.frame.size)")
        } else if !complete {
            failures.append("the island did not settle at \(size) inside Mission Control")
        }
        advance(0.7)
        if let shown = mismatch() {
            failures.append("the settled island still shows \(shown) for a frame of \(host.panel.frame.size)")
        }
        if !host.panel.isVisible { failures.append("the island stayed off screen after settling at \(size)") }
        if previous == host.concealedFrameChanges {
            failures.append("the host applied the frame change to \(size) on screen inside Mission Control")
        }
    }

    /// Explicit opt-in only. This opens Mission Control on the current Mac.
    private static func runMissionControlAndExit() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard let screen = NSScreen.main else { print("NOTCH MISSION CONTROL PROBE FAILED: no display"); exit(1) }
        var failures: [String] = []
        func toggleMissionControl(wait seconds: TimeInterval) {
            let launcher = Process()
            launcher.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            launcher.arguments = ["-b", "com.apple.exposelauncher"]
            do { try launcher.run() } catch { failures.append("could not toggle Mission Control: \(error)") }
            advance(seconds)
        }
        let geometry = screenGeometry(screen)
        let host = NotchWindowHost(content: AnyView(Color.clear), geometry: geometry, size: geometry.collapsed, background: surface,
                                  quickAccess: quickAccess)
        let restingAlpha: CGFloat = 0.01
        host.panel.alphaValue = restingAlpha
        host.panel.ignoresMouseEvents = true
        host.panel.orderFrontRegardless()
        host.present(size: geometry.expanded, geometry: geometry, animated: false, quickAccess: .initial, usesGlass: true)
        // A plain window shows the mode itself: on the desktop its new size
        // reads back at once, in Mission Control the previous size lingers.
        let witness = NSWindow(contentRect: CGRect(x: screen.frame.minX, y: screen.frame.minY, width: 2, height: 2),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        witness.isOpaque = false
        witness.backgroundColor = .clear
        witness.hasShadow = false
        witness.alphaValue = 0
        witness.ignoresMouseEvents = true
        witness.isReleasedWhenClosed = false
        witness.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let witnessContent = NSView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        witnessContent.wantsLayer = true
        witness.contentView = witnessContent
        witness.orderFrontRegardless()
        func witnessLags() -> Bool {
            let length: CGFloat = witness.frame.width > 2 ? 2 : 40
            let size = CGSize(width: length, height: length)
            let origin = CGPoint(x: screen.frame.minX, y: screen.frame.minY)
            witness.setFrame(CGRect(origin: origin, size: size), display: false)
            witnessContent.layoutSubtreeIfNeeded()
            CATransaction.flush()
            guard let current = serverSize(of: witness) else { return false }
            return abs(length - current.width) > 0.5
        }
        func restored() -> Bool {
            !host.isConcealedForMissionControl && abs(host.panel.alphaValue - restingAlpha) <= 0.001
        }
        let baseline = host.missionControlFrameProbeCount
        advance(0.5)
        if baseline != host.missionControlFrameProbeCount { failures.append("the island probed window frames on the desktop") }
        if witnessLags() { failures.append("the desktop already animated a plain frame change") }
        if host.isConcealedForMissionControl { failures.append("the island hid on the desktop") }
        toggleMissionControl(wait: 2)
        guard witnessLags() else {
            print("NOTCH MISSION CONTROL PROBE FAILED: Mission Control did not engage; nothing was verified")
            witness.orderOut(nil)
            host.close()
            exit(1)
        }
        if !host.isConcealedForMissionControl || host.panel.alphaValue != 0
            || host.containsHover(CGPoint(x: screen.frame.midX, y: screen.frame.maxY)) {
            failures.append("the island still covers desktop names or accepts hover in Mission Control")
        }
        for expanded in [false, true, false] {
            checkServerFrames(host, geometry: geometry, expanded: expanded, failures: &failures)
        }
        toggleMissionControl(wait: 1.5)
        if !restored() || !host.panel.ignoresMouseEvents {
            failures.append("the island did not restore its prior visibility and input policy after Mission Control")
        }
        // A file pushed against the top of the screen opens Mission Control
        // itself. The island it was accepted by stays under it, still the
        // window a press there would reach, and the overview takes the island
        // once the file is dropped.
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.writeObjects([dropFixture as NSURL])
        host.setFileDropActions(NotchFileDropActions(canAccept: { _ in true }, enter: { _ in },
                                                     accept: { _ in true }, exit: {}))
        // Open, as the page a file entering the island brings up.
        host.present(size: geometry.expanded, geometry: geometry, animated: false, quickAccess: .initial, usesGlass: true)
        host.panel.alphaValue = 1
        host.setMouseEventsIgnored(false)
        let target = CGPoint(x: host.visibleFrame.midX, y: host.visibleFrame.midY)
        func islandTakesPress() -> Bool {
            NSWindow.windowNumber(at: target, belowWindowWithWindowNumber: 0) == host.panel.windowNumber
        }
        // The window server learns of the new input policy a moment later.
        advance(0.3)
        if !host.containsSurface(target) { failures.append("the island's centre is outside its own surface on the desktop") }
        if !islandTakesPress() { failures.append("the island is not the window under its own centre on the desktop") }
        if host.beginProbeDrop(pasteboard) != .copy { failures.append("file URL was refused before Mission Control") }
        toggleMissionControl(wait: 2)
        if host.isConcealedForMissionControl || host.panel.alphaValue != 1 {
            failures.append("Mission Control took the island from under an accepted file")
        }
        if !islandTakesPress() { failures.append("the held island is not the window under the file inside Mission Control") }
        if !host.finishProbeDrop(pasteboard) { failures.append("the file was not delivered inside Mission Control") }
        pasteboard.releaseGlobally()
        host.setFileDropActions(nil)
        host.panel.alphaValue = restingAlpha
        let checkpoints = [(0.2, false, "the island left the moment the file was dropped"),
                           (1.3, true, "the second Mission Control entry did not conceal the island")]
        for (delay, concealed, issue) in checkpoints {
            advance(delay)
            if host.isConcealedForMissionControl != concealed { failures.append(issue) }
        }
        if islandTakesPress() { failures.append("the concealed island still takes a press inside Mission Control") }
        host.setMouseEventsIgnored(true)
        host.panel.orderOut(nil)
        toggleMissionControl(wait: 1.5)
        if !restored() {
            failures.append("an ordered-out island did not restore without another hover event")
        }
        witness.orderOut(nil)
        host.close()
        print("NOTCH MISSION CONTROL PROBE \(failures.isEmpty ? "OK" : "FAILED")")
        failures.forEach { print($0) }
        exit(failures.isEmpty ? 0 : 1)
    }

    /// The server and the native view must agree on the same sixteen rim points.
    private struct Control {
        let center: CGPoint
        let side: NotchQuickAccessSide

        func inward(_ distance: CGFloat) -> CGPoint {
            switch side {
            case .left: return CGPoint(x: center.x + distance, y: center.y)
            case .right: return CGPoint(x: center.x - distance, y: center.y)
            case .bottom: return CGPoint(x: center.x, y: center.y + distance)
            }
        }

        func firstMiss(radius: CGFloat, accepts: (CGPoint) -> Bool) -> Int? {
            for step in 0..<16 {
                let radians = CGFloat(step) * .pi / 8
                let offset = CGPoint(x: radius * cos(radians), y: radius * sin(radians))
                let point = CGPoint(x: center.x + offset.x, y: center.y + offset.y)
                if !accepts(point) { return step }
            }
            return nil
        }
    }

    /// Visible window required. Only run on explicit request.
    private static func runQuickAccessClicksAndExit() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard let screen = NSScreen.main else { print("QUICK ACCESS CLICKS FAILED: no display"); exit(1) }
        let geometry = screenGeometry(screen)
        let host = NotchWindowHost(content: AnyView(Color.clear), geometry: geometry, size: geometry.collapsed, background: surface,
                                   quickAccess: quickAccess)
        host.panel.orderFrontRegardless()
        var failures: [String] = []
        func lands(_ point: CGPoint) -> Bool {
            NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == host.panel.windowNumber
        }
        for side in NotchQuickAccessSide.allCases {
            let configuration = NotchQuickAccessConfiguration(side: side, actions: [.explore, .settings, .module(.timer)])
            host.present(size: geometry.expanded, geometry: geometry, animated: false, quickAccess: configuration, usesGlass: true)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            for point in host.quickAccessProbeCenters {
                let target = Control(center: point, side: side)
                if let missed = target.firstMiss(radius: NotchQuickAccessLayout.diameter / 2 - 2, accepts: lands) {
                    failures.append("a \(side) control passed a click near its rim at \(missed * 45 / 2)° to the app behind")
                }
                let gap = target.inward(28)
                if lands(gap) { failures.append("the transparent gap beside a \(side) control kept a click from the app behind") }
            }
        }
        host.close()
        print(failures.isEmpty ? "QUICK ACCESS CLICKS OK glass=\(quickAccessGlass)"
              : "QUICK ACCESS CLICKS FAILED glass=\(quickAccessGlass)\n" + failures.joined(separator: "\n"))
        exit(failures.isEmpty ? 0 : 1)
    }

    /// Every flag `runAndExit` dispatches on, in the order it checks them.
    enum Mode: String, CaseIterable {
        case standard = "--notch-presentation-test"
        case mediaLayout = "--media-layout"
        case missionControl = "--mission-control"
        case previewNotice = "--preview-notice"
        case profileOnly = "--profile-only"
        case quickAccessClicks = "--quick-access-clicks"
    }

    /// Any mode selects the probe on its own, so none of them falls through
    /// to launching the whole app.
    static func isRequested(by arguments: [String]) -> Bool {
        arguments.contains { Mode(rawValue: $0) != nil }
    }

    private static let dropFixture = URL(fileURLWithPath: "/tmp/notch-presentation-probe.txt")

    private static func checkDrop(_ host: NotchWindowHost, geometry: NotchGeometry,
                                  advance: (TimeInterval) -> Void, fail: (String) -> Void) -> Int {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects([dropFixture as NSURL])
        if !host.beginProbeDrop(board).isEmpty { fail("disabled file target accepted a drop") }

        var events = (entered: 0, accepted: 0)
        let actions = NotchFileDropActions(canAccept: { $0.availableType(from: [.fileURL]) != nil },
            enter: { _ in
                events.entered += 1
                host.present(size: geometry.expanded, geometry: geometry, animated: true, usesGlass: true)
            }, accept: { source in
                let matches = source.string(forType: .fileURL) == dropFixture.absoluteString
                if matches { events.accepted += 1 }
                return matches
            }, exit: {})
        host.setFileDropActions(actions)
        if !host.beginProbeDrop(board, localSource: true).isEmpty { fail("file target stole an internal reorder") }
        if host.beginProbeDrop(board) != .copy { fail("file URL was refused") }
        advance(0.07)
        let delivered = host.finishProbeDrop(board)
        if !delivered || events != (1, 1) { fail("drop was lost while the native window expanded") }
        if host.finishProbeDrop(board) { fail("one drag was accepted twice") }
        host.setFileDropActions(nil)
        if !host.beginProbeDrop(board).isEmpty { fail("disabled target retained its drop handler") }
        return events.accepted
    }

    private static func checkActivation(_ host: NotchWindowHost, geometry: NotchGeometry,
                                        advance: (TimeInterval) -> Void, fail: (String) -> Void) {
        let panel = host.panel
        let stages = [geometry.collapsed, geometry.expanded, geometry.collapsed]
        let insets: [CGFloat] = [0, 0.5, 1]
        var clicks = 0
        defer { host.setActivationArea(.zero, title: "", willPress: {}, activate: {}) }

        func press(_ inset: CGFloat, size: CGSize) {
            let x = panel.frame.width / 2
            let point = CGPoint(x: x, y: panel.frame.height - inset)
            guard let target = panel.contentView?.hitTest(point) as? NSButton else {
                let covered = host.contains(panel.convertPoint(toScreen: point))
                fail("top activation failed at inset \(inset), size \(size), silhouette \(covered)")
                return
            }
            if !target.acceptsFirstMouse(for: nil) { fail("the native activation target requires an initial focus click") }
            target.performClick(nil)
            guard size == geometry.expanded else { return }
            let row = CGPoint(x: x, y: panel.frame.height - geometry.safeContentTop - 10)
            if panel.contentView?.hitTest(row) === target { fail("top activation covered the content controls") }
        }

        for size in stages {
            host.present(size: size, geometry: geometry, animated: false)
            let area = geometry.activationArea(in: size, hasHeader: size == geometry.expanded, compactActivity: false)
            host.setActivationArea(area, title: "Toggle", willPress: {}, activate: { clicks += 1 })
            advance(0.02)
            for inset in insets { press(inset, size: size) }
            if panel.contentView?.trackingAreas.count != 1 { fail("main hover tracking duplicated during resizing") }
        }
        if clicks != stages.count * insets.count { fail("native activation did not run once per click across opening and closing") }
    }

    private static func checkWindow(_ host: NotchWindowHost, capsule: Bool, failures: inout [String]) {
        for height: CGFloat in [16, 24, 32, 64] {
            let shape = NotchShape(attached: true, radius: NotchLayout.surfaceRadius(height: height))
            let path = shape.path(in: CGRect(x: 0, y: 0, width: 180, height: height)).cgPath
            let placement = CGAffineTransform(translationX: 40, y: 3)
            let inverted = placement.translatedBy(x: 0, y: height).scaledBy(x: 1, y: -1)
            func upright(_ transform: CGAffineTransform) -> Bool {
                var copy = transform
                return path.copy(using: &copy).map(hangingSilhouetteIsUpright) ?? false
            }
            if !upright(placement) || upright(inverted) {
                failures.append("the silhouette check does not distinguish an upright and inverted \(height) pt notch")
            }
        }
        host.setOutline(enabled: true, color: .systemOrange)
        let painted = host.outlineProbeOpacity == 1 && host.outlineProbeWidth == 2
        if !painted { failures.append("the optional outline is not visible around the compact island") }
        let contour = capsule ? host.outlineProbeAllRound : host.outlineProbeTopOpen
        if !contour {
            failures.append(capsule ? "the capsule's outline left a side undrawn"
                            : "the outline draws a line along the top of the screen")
        }
        host.setOutline(enabled: false, color: .white)
        if host.outlineProbeOpacity != 0 || host.outlineProbeWidth != 0.5 {
            failures.append("turning off the outline did not restore the compact island")
        }

        let panel = host.panel
        let policy = panel.collectionBehavior
        if !policy.contains([.stationary, .canJoinAllSpaces]) || !policy.isDisjoint(with: [.managed, .transient]) {
            failures.append("the island must stay stationary when revealing the desktop, without a conflicting window motion policy")
        }
        if host.overlayProbeHolds == false {
            failures.append("the island is not held in a Space of its own, so a desktop swipe would slide it away")
        }
        let level = panel.level.rawValue
        if !(NSWindow.Level.statusBar.rawValue < level && level < NSWindow.Level.popUpMenu.rawValue) {
            failures.append("top-edge activation must outrank status items while leaving native menus above the island")
        }
        guard let path = host.silhouetteProbePath else { return }
        if !capsule {
            if !hangingSilhouetteIsUpright(path) { failures.append("hanging silhouette is inverted") }
            return
        }
        let box = path.boundingBoxOfPath
        let margin = CGPoint(x: panel.frame.width / 2, y: panel.frame.height - 0.5)
        let inset = box.minY >= 0.5 && !path.contains(CGPoint(x: box.midX, y: 0.5))
        if !inset || !path.contains(CGPoint(x: box.midX, y: box.midY)) || !host.contains(panel.convertPoint(toScreen: margin)) {
            failures.append("the capsule is not drawn inside the menu bar, or its top margin lost the island's clicks")
        }
    }

    /// Latched errors survive a later good frame. Repeated per-frame violations
    /// remain visible in the transcript, except for a lost pointer (reported once).
    private struct MotionSamples {
        var count = 0
        var anchorError: CGFloat = 0
        var contentError: CGFloat = 0
        private var initialStage: CGSize?
        private var stable = true
        private var backed = true
        private var hovering = true

        mutating func record(window: CGRect, visible: CGRect, canvas: CGSize, stage: CGSize,
                             top: CGFloat, contentTop: CGFloat, limit: CGFloat?, failures: inout [String],
                             containsPointer: () -> Bool) {
            count += 1
            if initialStage == nil { initialStage = stage }
            stable = stable && initialStage == stage && stage.width >= window.width && stage.height >= window.height
            backed = backed && canvas == window.size
            anchorError = max(anchorError, abs(top - window.maxY))
            contentError = max(contentError, abs(window.maxY - contentTop))
            if abs(visible.maxY - window.maxY) > 0.5 {
                failures.append("visible silhouette detached from window top")
            }
            let envelope = window.insetBy(dx: -0.5, dy: -0.5)
            if !envelope.contains(visible) { failures.append("visible silhouette exceeded its backing area") }
            if let limit, visible.height > limit + 0.5 { failures.append("horizontal feedback grew below the menu bar") }
            if hovering && !containsPointer() {
                hovering = false
                failures.append("animation reported a stationary pointer at the screen top as outside the island")
            }
        }

        func summary() -> [String] {
            var issues: [String] = []
            if anchorError > 0.5 { issues.append("window detached from top: \(anchorError)") }
            if !backed { issues.append("content canvas escaped its stable native backing area") }
            if !stable { issues.append("the content stage changed with the window or did not cover it") }
            if contentError > 0.5 { issues.append("content detached from window top: \(contentError)") }
            return issues
        }
    }

    static func runAndExit() -> Never {
        let arguments = CommandLine.arguments
        let requested = Set(arguments.compactMap(Mode.init(rawValue:)))
        // Flags have a fixed priority regardless of their position on the command line.
        if let mode = Mode.allCases.first(where: { $0 != .standard && requested.contains($0) }) {
            switch mode {
            case .standard: break
            case .mediaLayout: NotchMediaPresentationProbe.runAndExit()
            case .missionControl: runMissionControlAndExit()
            case .previewNotice:
                let titles = arguments.drop(while: { $0 != mode.rawValue }).dropFirst()
                guard let title = titles.first else {
                    print("NOTCH PREVIEW FAILED: --preview-notice needs a title")
                    exit(1)
                }
                previewNoticeAndExit(title: title)
            case .profileOnly: runProfileAndExit()
            case .quickAccessClicks: runQuickAccessClicksAndExit()
            }
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard let screen = NSScreen.main else { print("NOTCH PROBE FAILED: no display"); exit(1) }
        // `--capsule` runs every check on this display as one without a
        // camera, where the island floats in the menu bar; `--capsule-fit`
        // with a capsule fitted wider, taller and lower.
        let fitted = CommandLine.arguments.contains("--capsule-fit")
        let capsule = fitted || CommandLine.arguments.contains("--capsule")
        let geometry = capsule
            ? NotchGeometry(screen: screen.frame, safeAreaTop: 0, cameraWidth: 0, silhouette: .capsule,
                            capsuleFit: fitted ? NotchCapsuleFit(width: 20, height: 6, drop: 8) : .zero)
            : screenGeometry(screen)
        let host = hiddenHost(geometry, size: geometry.collapsed)
        var failures = checkHiddenReveal(screen: screen) + checkRelocation(screen: screen)
        checkWindow(host, capsule: capsule, failures: &failures)
        var nativeResizes = 0
        let resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification,
                                                                     object: host.panel, queue: nil) { _ in
            nativeResizes += 1
        }
        defer { NotificationCenter.default.removeObserver(resizeObserver) }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let top = screen.frame.maxY - geometry.floatingDrop
        let pointer = CGPoint(x: screen.frame.midX - geometry.cameraWidth / 4, y: top)
        var hoverHosts = [host]
        var motion = MotionSamples()
        var tracksClosingGlass = false
        var closingGlassOpenness: Double?
        var noticeHeightLimit: CGFloat?
        func advance(_ seconds: TimeInterval) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                let tick = Date().addingTimeInterval(0.008)
                RunLoop.current.run(until: min(end, tick))
                if tracksClosingGlass && host.backdropProbeUsesGlass {
                    closingGlassOpenness = host.backdropProbeOpenness
                }
                motion.record(window: host.panel.frame, visible: host.visibleFrame, canvas: host.contentCanvasSize,
                              stage: host.contentStageSize, top: top, contentTop: host.contentTopOnScreen,
                              limit: noticeHeightLimit, failures: &failures) {
                    hoverHosts.allSatisfy { !$0.panel.isVisible || $0.containsHover(pointer) }
                }
            }
        }
        let restingContour = host.backdropProbeContour
        host.present(size: geometry.expanded, geometry: geometry, animated: true, transitionContent: .reveal, usesGlass: true)
        // SwiftUI draws the new contour a frame later; a window grown to
        // open must not move what it already drew.
        if !reduceMotion {
            if restingContour != host.backdropProbeContour {
                failures.append("growing the reserved area moved the drawn backdrop")
            }
            if !host.contentProbeAnimating { failures.append("opening content has no reveal transition") }
            let focused = host.contentProbeGrowing && host.contentProbeBlurred
            if !focused { failures.append("opening content arrived without growing into focus") }
            if host.backdropProbeOpenness > 0.01 {
                failures.append("glass opened at full strength over the black strip it grows out of")
            }
        }
        advance(0.09)
        let intermediate = host.visibleFrame
        if !reduceMotion && host.backdropProbeTicks == 0 {
            failures.append("backdrop display link did not advance during opening")
        }
        checkBackdrop(host, failures: &failures)
        if !reduceMotion {
            if intermediate.height <= geometry.collapsed.height || intermediate.height >= geometry.expanded.height {
                failures.append("opening has no intermediate frames")
            }
            let drift = host.contentProbeGrowthDrift
            if drift > 0.5 { failures.append("growing content left the island's top centre: \(drift)") }
            let envelope = NotchMotion.envelope(from: geometry.collapsed, to: geometry.expanded)
            let backing = NotchMotion.reservation(envelope, centring: geometry.expanded)
            let frame = host.panel.frame
            if !matchesNativeFrame(frame, geometry.frame(for: backing)) {
                failures.append("opening did not reserve its backing area")
            }
            let outside = CGPoint(x: frame.minX + 12, y: frame.minY + 4)
            if host.contains(outside) { failures.append("transparent transition area accepted an interaction") }
            if let canvas = host.panel.contentView {
                func reachesView(_ point: CGPoint) -> Bool {
                    canvas.hitTest(host.panel.convertPoint(fromScreen: point)) != nil
                }
                if reachesView(outside) { failures.append("native hit testing escaped the animated silhouette") }
                let center = CGPoint(x: intermediate.midX, y: intermediate.midY)
                if !host.contains(center) || !reachesView(center) {
                    failures.append("visible transition content could not receive an interaction")
                }
            }
        }

        func expectStableSize(_ message: String, during operation: () -> Void) {
            let before = host.resizeCount
            operation()
            if host.resizeCount != before { failures.append(message) }
        }
        var updatedGeometry = geometry
        updatedGeometry.compactSideRoom = 140
        expectStableSize("menu measurement restarted an unchanged presentation") {
            host.present(size: geometry.expanded, geometry: updatedGeometry, animated: true, usesGlass: true)
        }
        advance(0.52)
        if nativeResizes > 2 { failures.append("opening resized its native window every frame: \(nativeResizes)") }
        let openingResizes = nativeResizes
        if !reduceMotion, host.backdropProbeOpenness < 0.99 {
            failures.append("settled glass stayed partly closed")
        }
        if host.contentProbeBlurred || host.contentProbeGrowing {
            failures.append("arrived content kept its blur or growth")
        }
        tracksClosingGlass = true
        host.present(size: geometry.notice, geometry: geometry, animated: true, transitionContent: .dismiss)
        var completedActions = 0
        host.whenSettled { completedActions += 1 }
        if !reduceMotion, completedActions != 0 { failures.append("screen action ran before the closing transition finished") }
        func checkBurst(_ target: CGSize, failure: String) {
            expectStableSize(failure) {
                for _ in 0..<1000 { host.present(size: target, geometry: geometry, animated: true) }
            }
        }
        checkBurst(geometry.notice, failure: "value burst restarted the resize")
        advance(0.08)
        checkBackdrop(host, failures: &failures)
        if !reduceMotion && host.contentProbeOpacity > 0.01 {
            failures.append("closing left content visible under the moving clip")
        }
        if host.contentProbeAlpha != 1 { failures.append("closing disabled the hosting view's interaction frame") }
        advance(0.52)
        tracksClosingGlass = false
        let lastGlass = closingGlassOpenness ?? 1
        if !reduceMotion && lastGlass > 0.15 {
            failures.append("glass reached the black strip still open: \(lastGlass)")
        }
        let noticeFrame = geometry.frame(for: geometry.notice)
        if !matchesNativeFrame(host.panel.frame, noticeFrame) { failures.append("notice did not settle") }
        let glassActive = host.backdropProbeUsesGlass || host.backdropProbeScheduled
        if glassActive { failures.append("compact notice retained glass or its frame scheduler after settling") }
        if host.contentProbeOpacity != 1 { failures.append("settled content remained hidden") }
        if host.contentProbeBlurred || host.contentProbeGrowing {
            failures.append("content settled after closing kept its blur or growth")
        }
        if completedActions != 1 { failures.append("transition completion did not run exactly once") }
        // A leaving notice stays drawn while the shape closes around it, and
        // is gone before the resting content returns.
        host.present(size: geometry.collapsed, geometry: geometry, animated: true, transitionContent: .depart)
        if !reduceMotion, !host.departsContent { failures.append("departing notice has no departure transition") }
        let departureChecks: [(TimeInterval, String)] = [
            (0.04, "departing notice vanished before the shape closed around it"),
            (NotchMotion.departureHidden - 0.04, "departing notice was still visible when the view swapped it out"),
            (0.3, "departing notice returned before the view swapped it out")
        ]
        for (index, check) in departureChecks.enumerated() {
            advance(check.0)
            guard !reduceMotion else { continue }
            let opacity = host.contentProbeOpacity
            if index == 0 ? opacity < 0.3 : opacity > 0.01 { failures.append(check.1) }
        }
        host.finishDeparture()
        advance(0.52)
        if host.contentProbeOpacity != 1 { failures.append("content stayed hidden after a notice departed") }
        host.present(size: geometry.notice, geometry: geometry, animated: false)
        // A compact download can exceed 64pt. Its material is a presentation
        // decision, independent of that height and of the animation envelope.
        let crowded = NotchGeometry(screen: screen.frame, safeAreaTop: 38, cameraWidth: 210,
                                    compactSideRoom: 0)
        let downloadHost = hiddenHost(crowded, size: crowded.compactActivitySize)
        func compactDownload(animated: Bool) {
            downloadHost.present(size: crowded.compactActivitySize, geometry: crowded, animated: animated)
        }
        compactDownload(animated: false)
        if crowded.compactActivitySize.height <= 64 || downloadHost.backdropProbeUsesGlass {
            failures.append("tall compact download incorrectly selected glass")
        }
        downloadHost.present(size: crowded.expanded, geometry: crowded, animated: false, usesGlass: true)
        for animated in [true, false] {
            compactDownload(animated: animated)
            if animated {
                advance(0.08)
                checkBackdrop(downloadHost, failures: &failures)
            }
            if !reduceMotion && !downloadHost.backdropProbeUsesGlass {
                failures.append(animated ? "closing dropped the previous glass before settling"
                                : "an unanimated refresh dropped the closing glass before settling")
            }
        }
        advance(0.6)
        if downloadHost.backdropProbeUsesGlass || downloadHost.backdropProbeScheduled {
            failures.append("tall compact download retained the expanded material or scheduler")
        }
        downloadHost.present(size: crowded.expanded, geometry: crowded, animated: true, usesGlass: true)
        advance(0.6)
        if downloadHost.backdropProbeScheduled || !downloadHost.backdropProbeFollowsSilhouette {
            failures.append("settled expanded backdrop kept an intermediate contour or scheduler")
        }
        downloadHost.panel.orderOut(nil)
        let beforeContentTransition = nativeResizes
        host.present(size: geometry.notice, geometry: geometry, animated: true, transitionContent: .replace)
        if !reduceMotion, host.contentProbeTransition?.type != .fade {
            failures.append("same-size content changes have no transition")
        }
        if nativeResizes != beforeContentTransition { failures.append("content transition resized the window") }
        let pages: [(NotchContentTransition, CATransitionSubtype)] = [(.slideNext, .fromRight), (.slidePrevious, .fromLeft)]
        func checkSlide(_ kind: NotchContentTransition, side: CATransitionSubtype, size: CGSize, reduced: Bool) {
            host.present(size: geometry.notice, geometry: geometry, animated: false)
            host.present(size: size, geometry: geometry, animated: true, transitionContent: kind, reduceMotion: reduced)
            let transition = host.contentProbeTransition
            let valid = reduced ? transition?.type == .fade : transition?.type == .push && transition?.subtype == side
            if !valid { failures.append("wrong page transition for \(kind), size \(size), reduce motion \(reduced)") }
        }
        for reduced in [false, true] {
            for size in [geometry.notice, geometry.expanded] {
                for (kind, side) in pages { checkSlide(kind, side: side, size: size, reduced: reduced) }
            }
        }
        host.present(size: geometry.notice, geometry: geometry, animated: false)
        for _ in 0..<6 {
            host.present(size: geometry.expanded, geometry: geometry, animated: true, usesGlass: true)
            advance(0.04)
            let height = host.visibleFrame.height
            host.present(size: geometry.collapsed, geometry: geometry, animated: true)
            // Judge the transition's starting height. Drawing can advance inside present.
            if !reduceMotion {
                let start = host.motionProbeStart?.height ?? .infinity
                if abs(start - height) > 0.5 { failures.append("reversing the animation jumped to an endpoint") }
            }
            advance(0.04)
        }
        advance(0.60)
        if !matchesNativeFrame(host.panel.frame, geometry.frame(for: geometry.collapsed)) { failures.append("interrupted motion did not settle") }
        // The Command Bar's rows, measured while the island opens around its
        // field, move the target further down. Asked for as SwiftUI draws
        // them, the resize reaches the screen only with them, a few frames on;
        // the island carries on from where it has got to by then.
        if !reduceMotion {
            let field = CGSize(width: geometry.expanded.width, height: geometry.collapsed.height + 40)
            host.present(size: field, geometry: geometry, animated: true, transitionContent: .reveal)
            advance(0.03)
            let earlier = host.visibleFrame.width
            advance(0.03)
            let before = host.visibleFrame.width
            CATransaction.begin()
            host.present(size: geometry.expanded, geometry: geometry, animated: true)
            Thread.sleep(forTimeInterval: 0.03)
            CATransaction.commit()
            var lastWidth = host.visibleFrame.width
            if lastWidth < before + (before - earlier) / 2 {
                failures.append("an opening island went back as its target moved on: \(Int(earlier)), \(Int(before)), \(Int(lastWidth))")
            }
            var narrowed = false
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < 0.12 {
                advance(0.008)
                let width = host.visibleFrame.width
                if width < lastWidth - 0.5 { narrowed = true }
                lastWidth = width
            }
            if narrowed { failures.append("a carried opening narrowed before reaching its width") }
            advance(0.6)
            if !matchesNativeFrame(host.panel.frame, geometry.frame(for: geometry.expanded)) {
                failures.append("a carried opening did not settle at its new size")
            }
            host.present(size: geometry.collapsed, geometry: geometry, animated: true, transitionContent: .dismiss)
            advance(0.6)
        }
        noticeHeightLimit = geometry.notice.height
        for wing in [CGFloat(112), 190, 240] {
            let size = geometry.noticeSize(wingWidth: wing)
            host.present(size: size, geometry: geometry, animated: true, transitionContent: .reveal)
            advance(0.09)
            if !reduceMotion, host.visibleFrame.width <= geometry.collapsed.width || host.visibleFrame.width >= size.width {
                failures.append("horizontal reveal has no intermediate width")
            }
            checkBurst(size, failure: "horizontal value updates restarted the resize")
            advance(0.55)
            if !matchesNativeFrame(host.panel.frame, geometry.frame(for: size)) { failures.append("horizontal feedback did not settle") }
            host.present(size: geometry.collapsed, geometry: geometry, animated: true, transitionContent: .dismiss)
            advance(0.55)
        }
        // A notice whose sides differ reaches further toward its wider one,
        // its centre travelling with its width, so the camera's gap stays put.
        if !capsule {
            func drawnShift() -> CGFloat { host.visibleFrame.midX - screen.frame.midX }
            let wings = NotchNoticeWings(leading: 160, trailing: 40)
            let size = geometry.noticeSize(wings: wings)
            var shifted = geometry
            shifted.surfaceShift = geometry.noticeShift(wings)
            var opposite = geometry
            opposite.surfaceShift = geometry.noticeShift(NotchNoticeWings(leading: 40, trailing: 160))
            for (index, destination) in [shifted, opposite, shifted].enumerated() {
                let opening = index == 0
                let origin: CGFloat = opening ? 0 : drawnShift()
                let target = destination.surfaceShift
                host.present(size: size, geometry: destination, animated: true,
                             transitionContent: opening ? .reveal : .none, steady: !opening)
                if !reduceMotion, abs(drawnShift() - origin) > 1 {
                    failures.append(opening ? "a lopsided notice jumped sideways as it began"
                                    : "an equal-width notice replacement jumped sideways as it began")
                }
                advance(0.09)
                if !reduceMotion {
                    let value = drawnShift()
                    if !(value > min(origin, target) + 0.5 && value < max(origin, target) - 0.5) {
                        failures.append(opening ? "a lopsided notice's centre did not travel with its width"
                                        : "an equal-width notice replacement has no intermediate centre")
                    }
                }
                if !opening { checkBackdrop(host, failures: &failures) }
                advance(0.6)
                let frame = destination.frame(for: size)
                if !matchesNativeFrame(host.panel.frame, frame) || abs(drawnShift() - target) > 0.5 {
                    failures.append(opening ? "a lopsided notice did not settle toward its wider side"
                                    : "an equal-width notice replacement did not settle at its new centre")
                }
            }
            let mirrored = NotchNoticeWings(leading: 40, trailing: 120)
            var other = geometry
            other.surfaceShift = geometry.noticeShift(mirrored)
            host.present(size: geometry.noticeSize(wings: mirrored), geometry: other, animated: true, transitionContent: .replace)
            if !reduceMotion, abs(drawnShift() - shifted.surfaceShift) > 1 {
                failures.append("a lopsided notice jumped sideways as another replaced it")
            }
            advance(0.6)
            if abs(drawnShift() - other.surfaceShift) > 0.5 { failures.append("a replacing notice did not settle toward its own wider side") }
            host.present(size: geometry.collapsed, geometry: geometry, animated: true, transitionContent: .dismiss)
            advance(0.6)
            if !matchesNativeFrame(host.panel.frame, geometry.frame(for: geometry.collapsed)) || abs(drawnShift()) > 0.5 {
                failures.append("closing a lopsided notice did not return the island to the camera")
            }
        }
        noticeHeightLimit = nil
        failures += motion.summary()
        let accepted = checkDrop(host, geometry: geometry, advance: advance) { failures.append($0) }
        host.present(size: geometry.peek, geometry: geometry, animated: false, usesGlass: true)
        if !matchesNativeFrame(host.panel.frame, geometry.frame(for: geometry.peek))
            || host.panel.contentView?.layer?.mask?.animation(forKey: "notch.resize") != nil {
            failures.append("immediate presentation retained an animation")
        }
        host.present(size: geometry.expanded, geometry: geometry, animated: true, usesGlass: true)
        advance(0.04)
        host.panel.contentView?.layer?.mask?.removeAnimation(forKey: "notch.resize")
        advance(0.04)
        if !matchesNativeFrame(host.panel.frame, geometry.frame(for: geometry.expanded)) {
            failures.append("an externally cancelled animation retained its reserved frame")
        }
        checkActivation(host, geometry: geometry, advance: advance) { failures.append($0) }
        host.present(size: geometry.expanded, geometry: geometry, animated: true, usesGlass: true)
        host.whenSettled { completedActions += 1 }
        // The desktop applies frames at once; only Mission Control warrants
        // ordering the island out around a frame change.
        if host.concealedFrameChanges != 0 { failures.append("the desktop concealed the island for \(host.concealedFrameChanges) frame changes") }
        host.close()
        advance(0.02)
        if completedActions != 2 || host.panel.isVisible { failures.append("closing the host lost a pending action or reopened the window") }
        func dropPath(_ progress: CGFloat, side: NotchQuickAccessSide) -> Path {
            let shape = NotchQuickAccessDrop(progress: progress, index: 0, edge: 86, top: 55, side: side)
            return shape.path(in: CGRect(x: 0, y: 0, width: 200, height: 160))
        }
        for progress: CGFloat in [0.25, 0.5, 0.72, 0.9, 1] {
            for side in NotchQuickAccessSide.allCases {
                let path = dropPath(progress, side: side)
                let point = NotchQuickAccessLayout.center(index: 0, progress: progress, edge: 86, top: 55, side: side)
                // Paths use a downward y-axis, opposite the screen coordinates of a control.
                let target = Control(center: point, side: side)
                let link = target.inward(side == .bottom ? -10 : 10)
                if !path.contains(point) || !path.contains(link) {
                    failures.append("the liquid connection cut a hole into its drop")
                }
            }
        }
        if !dropPath(0, side: .left).isEmpty { failures.append("a withdrawn drop left a painted fragment") }
        let bubbles = hiddenHost(geometry, size: geometry.collapsed, shortcuts: quickAccess)
        hoverHosts.append(bubbles)
        checkShortcuts(bubbles, geometry: geometry, screen: screen, reduceMotion: reduceMotion, advance: advance) {
            failures.append($0)
        }
        let timerTransitions = checkTimer(screen, failures: &failures)
        let displayMoves = checkDisplays(screen, home: geometry, failures: &failures)
        print("NOTCH PROBE \(failures.isEmpty ? "OK" : "FAILED") samples=\(motion.count) openingNativeResizes=\(openingResizes) repeatedUpdates=1000 fileDrops=\(accepted) topError=\(motion.anchorError) contentError=\(motion.contentError) timerTransitions=\(timerTransitions) displayMoves=\(displayMoves)")
        failures.forEach { print($0) }
        exit(failures.isEmpty ? 0 : 1)
    }

    private static func checkShortcuts(_ bubbles: NotchWindowHost, geometry: NotchGeometry, screen: NSScreen,
                                       reduceMotion: Bool, advance: (TimeInterval) -> Void, fail: (String) -> Void) {
        func collapsed(in page: NotchGeometry) -> Bool {
            matchesNativeFrame(bubbles.panel.frame, page.frame(for: page.collapsed))
        }
        func checkControls(_ side: NotchQuickAccessSide) {
            let window = bubbles.panel.frame
            let size = geometry.expanded
            let width = size.width + 2 * NotchQuickAccessLayout.gutter
            if window.width != width || size.width != bubbles.contentCanvasSize.width || !screen.frame.contains(window) {
                fail("floating controls changed the notch content width or escaped the display")
            }
            if abs(window.maxY - bubbles.contentTopOnScreen) > 0.5 {
                fail("floating controls displaced the content below the top anchor")
            }
            let centers = bubbles.quickAccessProbeCenters
            if centers.count != 3 || !bubbles.quickAccessProbeInteractive {
                fail("settled floating controls did not become accessible")
            }
            if bubbles.quickAccessProbeTrackingAreas != 1 {
                fail("floating controls did not create exactly one hover corridor")
            }
            for center in centers {
                let location = CGPoint(x: center.x, y: center.y - 15)
                let depth = min(1, (window.maxY - location.y) / size.height)
                let expected = quickAccessGlass ? 1 - 0.45 * pow(depth, 2.5) : 1
                let opacity = bubbles.quickAccessProbeOpacity(at: location) ?? 0
                if abs(expected - opacity) > 0.04 {
                    fail("a floating control on the \(side) side drew opacity \(opacity), expected \(expected)")
                }
            }
        }
        for side in NotchQuickAccessSide.allCases {
            let configuration = NotchQuickAccessConfiguration(side: side, actions: [.explore, .settings, .module(.timer)])
            func expand(animated: Bool) {
                bubbles.present(size: geometry.expanded, geometry: geometry, animated: animated,
                                quickAccess: configuration, usesGlass: true)
            }
            expand(animated: false)
            advance(0.04)
            checkControls(side)
            if quickAccessGlass && !reduceMotion {
                // A drop still inside the translucent island must not show through it.
                bubbles.present(size: geometry.expanded, geometry: geometry, animated: false, usesGlass: true)
                expand(animated: true)
                let inside = bubbles.quickAccessProbeCenters.map { Control(center: $0, side: side).inward(38) }
                var covered = false
                let deadline = Date().addingTimeInterval(1)
                while Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.008))
                    for point in inside where (bubbles.quickAccessProbeOpacity(at: point) ?? 0) > 0.01 {
                        covered = true
                    }
                }
                if covered { fail("an emerging drop showed through the glass island on the \(side) side") }
            }
            func nativeHit(_ point: CGPoint) -> Bool {
                let local = bubbles.panel.convertPoint(fromScreen: point)
                return bubbles.panel.contentView?.hitTest(local) != nil
            }
            func clickable(_ point: CGPoint) -> Bool { bubbles.contains(point) && nativeHit(point) }
            for point in bubbles.quickAccessProbeCenters {
                let control = Control(center: point, side: side)
                if !clickable(point) { fail("a floating control could not receive a click") }
                if control.firstMiss(radius: NotchQuickAccessLayout.diameter / 2 - 2, accepts: clickable) != nil {
                    fail("a floating control on the \(side) side missed a click near its rim")
                }
                let gap = control.inward(28)
                if bubbles.contains(gap) || nativeHit(gap) {
                    fail("the transparent gap beside a floating control accepted a click")
                }
                let outside = control.inward(-34)
                if ![gap, outside].allSatisfy(bubbles.containsHover) || bubbles.contains(outside) {
                    fail("hover did not forgive travel around floating controls independently of clicks")
                }
            }
            func collapse() { bubbles.present(size: geometry.collapsed, geometry: geometry, animated: true) }
            collapse()
            if bubbles.quickAccessProbeInteractive { fail("departing floating controls still accepted input") }
            if bubbles.quickAccessProbeTrackingAreas != 0 { fail("departing controls retained hover tracking") }
            advance(0.06)
            let widthLoss = abs(geometry.expanded.width - bubbles.visibleFrame.width)
            if !reduceMotion && widthLoss > 0.5 {
                fail("the notch withdrew before its floating controls could rejoin it")
            }
            advance(0.95)
            if !collapsed(in: geometry) { fail("closing retained transparent space for the floating controls") }
            for _ in 0..<3 {
                expand(animated: true)
                advance(0.06)
                collapse()
                advance(0.04)
            }
            expand(animated: true)
            advance(1.05)
            let interactive = bubbles.quickAccessProbeInteractive && bubbles.quickAccessProbeTrackingAreas == 1
            if !interactive || !bubbles.quickAccessProbeCenters.allSatisfy(bubbles.contains) {
                fail("reversing the floating animation lost its final hit targets")
            }
        }

        func checkShortPage(_ page: NotchGeometry, side: NotchQuickAccessSide) {
            let size = page.expandedSize(module: .system, systemCards: 3)
            let access = NotchQuickAccessConfiguration(side: side, actions: [.explore, .settings, .pin])
            func present(animated: Bool) {
                bubbles.present(size: size, geometry: page, animated: animated, quickAccess: access)
            }
            present(animated: true)
            advance(0.8)
            if ![bubbles.visibleFrame.size, bubbles.contentCanvasSize].allSatisfy({ $0 == size }) {
                fail("reserving space for side buttons enlarged a short page")
            }
            let centers = bubbles.quickAccessProbeCenters
            if centers.count != 3 || !bubbles.quickAccessProbeInteractive {
                fail("a short page lost its side buttons")
            }
            let radius = NotchQuickAccessLayout.diameter / 2
            for center in centers {
                let circle = CGRect(origin: center, size: .zero).insetBy(dx: -radius, dy: -radius)
                let edge = CGPoint(x: center.x, y: circle.minY + 1)
                let margin = CGPoint(x: edge.x, y: edge.y - NotchQuickAccessLayout.hoverMargin)
                let local = bubbles.panel.convertPoint(fromScreen: edge)
                if !bubbles.panel.frame.contains(circle) || !bubbles.contains(edge)
                    || bubbles.panel.contentView?.hitTest(local) == nil || !bubbles.containsHover(margin) {
                    fail("a side button or its hover margin escaped a short page's backing window")
                }
            }
            let before = bubbles.resizeCount
            present(animated: false)
            if before != bubbles.resizeCount { fail("unchanged side-button padding restarted a window resize") }
            bubbles.present(size: page.collapsed, geometry: page, animated: true)
            advance(0.95)
            if !collapsed(in: page) || bubbles.quickAccessProbeInteractive || bubbles.quickAccessProbeTrackingAreas != 0 {
                fail("closing a short page retained side-button space or hover tracking")
            }
        }
        for layout: NotchSize in [.compact, .spacious] {
            let page = NotchGeometry(screen: screen.frame, safeAreaTop: 32, cameraWidth: 210, layout: layout)
            checkShortPage(page, side: .left)
            checkShortPage(page, side: .right)
        }
        var buttons: [NotchQuickButton] = []
        for side in NotchQuickAccessSide.allCases {
            for action: NotchQuickAction in [.explore, .settings, .pin] {
                buttons.append(NotchQuickButton(action: action, side: side))
            }
        }
        let mixed = NotchQuickAccessConfiguration(buttons: buttons)
        bubbles.present(size: geometry.expanded, geometry: geometry, animated: false, quickAccess: mixed, usesGlass: true)
        advance(0.04)
        let targets = bubbles.quickAccessProbeCenters
        let placed = targets.count == 9 && bubbles.quickAccessProbeTrackingAreas == 3
        if !placed || !targets.allSatisfy(bubbles.contains) || !screen.frame.contains(bubbles.panel.frame) {
            fail("simultaneous left, right and bottom shortcuts lost geometry or hit targets")
        }
        bubbles.close()
        advance(0.05)
        if bubbles.panel.isVisible || bubbles.quickAccessProbeInteractive || bubbles.quickAccessProbeTrackingAreas != 0 {
            fail("closing left a floating control alive")
        }
    }

    private static func checkTimer(_ screen: NSScreen, failures: inout [String]) -> Int {
        let rooms: [CGFloat?] = [100, 27, nil, 80, 0, 72, 100]
        func exercise(_ height: CGFloat, downloads: Bool) {
            var layout = NotchGeometry(screen: screen.frame, safeAreaTop: 32, cameraWidth: 179,
                                       menuBarHeight: height, compactSideRoom: 100)
            func timer(room: CGFloat?) -> NotchGeometry {
                layout.compactSideRoom = room
                return layout.compactTimerGeometry(showsDownloads: downloads)
            }
            let initial = timer(room: 100)
            let host = hiddenHost(initial, size: initial.compactActivitySize)
            defer { host.close() }
            for room in rooms {
                let next = timer(room: room)
                host.present(size: next.compactActivitySize, geometry: next, animated: true)
                let deadline = Date().addingTimeInterval(0.07)
                while Date() < deadline {
                    advance(0.008)
                    let frame = host.panel.frame
                    let top = screen.frame.maxY
                    let errors = [frame.maxY - top, frame.height - next.stripHeight, host.contentTopOnScreen - top]
                    if errors.contains(where: { abs($0) > 0.5 }) {
                        failures.append("compact timer moved below the camera during a menu-space transition")
                        break
                    }
                }
            }
        }
        var total = 0
        for height: CGFloat in [32, 40, 64] {
            exercise(height, downloads: false)
            exercise(height, downloads: true)
            total += 2 * rooms.count
        }
        return total
    }

    private static func checkDisplays(_ screen: NSScreen, home: NotchGeometry, failures: inout [String]) -> Int {
        guard let other = NSScreen.screens.first(where: { $0.frame != screen.frame }) else { return 0 }
        let away = screenGeometry(other)
        let host = hiddenHost(home, size: home.collapsed)
        defer { host.close() }
        let route = [away, home, away]
        for layout in route {
            let size = layout.collapsed
            host.present(size: size, geometry: layout, animated: true)
            let frame = host.panel.frame
            let onScreen = host.panel.isVisible && layout.screen.contains(frame)
            if !onScreen || !matchesNativeFrame(frame, layout.frame(for: size)) {
                failures.append("moving to another display left the island off that display's top")
            }
            if host.overlayProbeHolds == false {
                failures.append("moving to another display took the island out of its own Space")
            }
        }
        return route.count
    }

    /// Probe the destination hit region, including the portion changing ownership.
    private static func followsDestination(from: CGRect, to: CGRect, top: CGFloat,
                                           margin: CGFloat, contains: (CGPoint) -> Bool) -> Bool {
        guard contains(CGPoint(x: to.midX, y: top)) else { return false }
        if from.maxX + margin < to.maxX { return contains(CGPoint(x: to.maxX - margin, y: top)) }
        if to.maxX + margin < from.maxX { return !contains(CGPoint(x: from.maxX - 1, y: top)) }
        return true
    }

    private struct Profile {
        var samples = 0
        var transitions = 0
        var failures: Set<String> = []

        mutating func sample(_ host: NotchWindowHost, screen: CGRect, heightLimit: CGFloat?) {
            samples += 1
            let visible = host.visibleFrame
            let window = host.panel.frame
            if let heightLimit, visible.height > heightLimit + 0.5 {
                failures.insert("a compact simulated transition grew below the menu bar")
            }
            if abs(screen.maxY - visible.maxY) > 0.5 {
                failures.insert("an opening, feedback or collapse frame detached from the screen edge")
            }
            func covers(_ outer: CGRect, _ inner: CGRect) -> Bool {
                outer.insetBy(dx: -0.5, dy: -0.5).contains(inner)
            }
            if !covers(screen, window) || !covers(window, visible) {
                failures.insert("an animated island or its shortcuts escaped the screen or backing window")
            }
            let pointer = CGPoint(x: screen.midX, y: visible.maxY - 1)
            if abs(window.maxY - host.contentTopOnScreen) > 0.5 || !host.containsHover(pointer) {
                failures.insert("resizing displaced content or lost a stationary pointer inside the notch")
            }
        }

        mutating func checkShape(_ host: NotchWindowHost, floating: Bool) {
            let frame = host.visibleFrame
            let upper = frame.maxY - 0.25
            if floating {
                let x = frame.minX + NotchLayout.shoulder(height: frame.height)
                let inside = [CGPoint(x: frame.midX, y: upper), CGPoint(x: x + 1, y: frame.midY)]
                let outside = CGPoint(x: x - 1, y: frame.midY)
                if !inside.allSatisfy(host.contains) || host.contains(outside) {
                    failures.insert("a capsule lost its ends or the menu bar above it")
                }
            } else {
                let x = frame.minX + min(NotchLayout.shoulder, frame.height * 0.28)
                if !host.contains(CGPoint(x: x, y: upper)) || host.contains(CGPoint(x: x, y: frame.minY + 0.25)) {
                    failures.insert("a physical or simulated notch lost its attached shoulders or rounded lower corners")
                }
            }
        }

        mutating func exercise(_ geometry: NotchGeometry, screen: NSScreen, simulatedBar: CGFloat?) {
            let host = hiddenHost(geometry, size: geometry.collapsed, shortcuts: { _, _ in AnyView(Color.clear) })
            let resting = geometry.restingSize(showsContent: false)
            let states: [(size: CGSize, compact: Bool)] = [
                (geometry.collapsed, true), (geometry.compactMusicGeometry.compactActivitySize, true),
                (geometry.notice, true), (geometry.expanded, false), (geometry.noticeSize(wingWidth: 190), true),
                (geometry.compactTimerGeometry(showsDownloads: true).compactActivitySize, true),
                (geometry.peek, false), (resting, true)
            ]
            let buttons = NotchQuickAccessConfiguration(buttons: [
                NotchQuickButton(action: .explore, side: .left),
                NotchQuickButton(action: .settings, side: .right),
                NotchQuickButton(action: .module(.timer), side: .bottom)
            ])
            var compact = true
            for index in 0..<(2 * states.count) {
                let state = states[index % states.count]
                let shortTransition = state.compact && compact
                compact = state.compact
                transitions += 1
                let access = state.size == geometry.expanded ? buttons : nil
                let origin = geometry.frame(for: host.targetSize)
                let destination = geometry.frame(for: state.size)
                func present(animated: Bool) {
                    host.present(size: state.size, geometry: geometry, animated: animated, quickAccess: access)
                }
                present(animated: index >= states.count)
                var complete = false
                host.whenSettled { complete = true }
                let until = Date().addingTimeInterval(3)
                repeat {
                    advance(0.008)
                    let bounds = screen.frame
                    if shortTransition && !followsDestination(from: origin, to: destination, top: bounds.maxY,
                                                              margin: NotchLayout.shoulder + 2,
                                                              contains: host.containsDestination) {
                        failures.insert("a top-edge click did not follow the shape the island is resizing to")
                    }
                    sample(host, screen: bounds, heightLimit: shortTransition ? simulatedBar : nil)
                } while !complete && Date() < until

                var reserved = state.size
                if access != nil {
                    reserved.width += 2 * NotchQuickAccessLayout.gutter
                    reserved.height += NotchQuickAccessLayout.gutter
                }
                let expected = geometry.frame(for: reserved)
                let frame = host.panel.frame
                let positionError = max(abs(frame.midX - expected.midX), abs(frame.maxY - expected.maxY))
                let sizeError = max(abs(frame.width - expected.width), abs(frame.height - expected.height))
                if !complete || state.size != host.targetSize || positionError > 0.5 || sizeError > 1 {
                    failures.insert("a transition did not settle at its requested size and screen-edge position")
                }
                let before = host.resizeCount
                for _ in 0..<10 { present(animated: false) }
                if before != host.resizeCount {
                    failures.insert("pixel alignment caused unchanged presentations to resize repeatedly")
                }
                if compact, let simulatedBar, host.visibleFrame.minY < screen.frame.maxY - simulatedBar - 0.5 {
                    failures.insert("a closed or compact simulated notch escaped the actual menu bar")
                }
                checkShape(host, floating: geometry.floats)
            }

            let original = host.panel.frame
            host.panel.setFrameOrigin(original.offsetBy(dx: 20, dy: -10).origin)
            host.present(size: resting, geometry: geometry, animated: false)
            if original != host.panel.frame {
                failures.insert("an external window move was not restored to the notch's screen-edge position")
            }
            host.close()
            if host.panel.isVisible { failures.insert("closing left the test window visible") }
        }
    }

    private static func runProfileAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard let screen = NSScreen.main else { print("NOTCH PROFILE PROBE FAILED: no display"); exit(1) }
        let heights: [CGFloat] = [16, 22, 24, 32, 40, 64]
        let displays: [(CGFloat, CGFloat, NotchSilhouette)] = [(0, 0, .notch), (32, 180, .notch), (0, 0, .capsule)]
        var profile = Profile()
        for height in heights {
            for (top, camera, style) in displays {
                var geometry = NotchGeometry(screen: screen.frame, safeAreaTop: top, cameraWidth: camera,
                                             menuBarHeight: height, compactSideRoom: 64, silhouette: style)
                geometry.quickAccessBottomInset = NotchQuickAccessLayout.gutter
                profile.exercise(geometry, screen: screen, simulatedBar: top == 0 ? height : nil)
            }
        }
        let passed = profile.failures.isEmpty
        print("NOTCH PROFILE PROBE \(passed ? "OK" : "FAILED") samples=\(profile.samples) transitions=\(profile.transitions) menuHeights=\(heights.count)")
        profile.failures.sorted().forEach { print($0) }
        exit(passed ? 0 : 1)
    }
}
#endif
