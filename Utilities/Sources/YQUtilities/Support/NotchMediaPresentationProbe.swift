// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: unify motion sampling and verify panel ownership.

#if YQUTILITIES_DEVELOPMENT
import AppKit
import SwiftUI
import QuartzCore

/// Runs the real media view and window compositor in an invisible, isolated
/// fixture. Cocoa actions stay within its controls; no system input is posted.
enum NotchMediaPresentationProbe {
    private final class Model: ObservableObject {
        let geometry: NotchGeometry
        let defaults: UserDefaults
        let media = MediaService(replacesExistingOutputs: false)
        let workspace = MediaWorkspaceSelection()
        let shortcuts = NotchQuickAccessConfiguration.initial
        @Published var height: CGFloat?
        weak var host: NotchWindowHost?
        var trace: [String] = []
        var backingTooSmall = false

        init(geometry: NotchGeometry, defaults: UserDefaults) {
            self.geometry = geometry
            self.defaults = defaults
        }

        var size: CGSize { geometry.expandedSize(module: .files, fileMediaHeight: height) }

        private func update(_ event: String, animated: Bool, replace: Bool = false) {
            trace.append(event)
            host?.present(size: size, geometry: geometry, animated: animated,
                          transitionContent: replace ? .replace : .none, quickAccess: shortcuts)
        }

        func measured(_ value: CGFloat) {
            let proposed = value.rounded(.up)
            guard value > 0, value.isFinite, proposed != height else { return }
            height = proposed
            update("measure:\(Int(value))", animated: true)
            guard let host else { return }
            let canvas = host.contentCanvasSize.height
            let requested = size.height
            trace.append("canvas:\(Int(canvas))/\(Int(requested))")
            backingTooSmall = backingTooSmall || canvas + 0.5 < requested
        }

        func willChange() { update("tool", animated: true, replace: true) }
        func syncPreferences() { update("preferences", animated: false) }
    }

    private struct Content: View {
        @ObservedObject var model: Model

        var body: some View {
            // The page below the island's top row, which names it no more.
            MediaWorkspaceView(compact: true, media: model.media, initialTool: .videoCompressor,
                               workspace: model.workspace,
                               onContentHeightChange: model.measured, onToolChange: model.willChange)
            .padding(.horizontal, NotchLayout.horizontalInset)
            .padding(.top, model.geometry.pageTopInset)
            .padding(.bottom, NotchLayout.bottomInset)
            .frame(width: model.size.width, height: model.size.height, alignment: .top)
            .background(.black).foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.colorScheme, .dark)
            .environment(\.notchPresentation, true)
            .defaultAppStorage(model.defaults)
        }
    }

    /// Preserve child order when walking either an AppKit or an accessibility tree.
    private static func first<Node>(_ root: Node, children: (Node) -> [Node], matches: (Node) -> Bool) -> Node? {
        var pending = [root]
        while let node = pending.popLast() {
            if matches(node) { return node }
            pending.append(contentsOf: children(node).reversed())
        }
        return nil
    }

    private static func picker(in view: NSView) -> NSSegmentedControl? {
        first(view, children: { $0.subviews }) { ($0 as? NSSegmentedControl)?.segmentCount == 4 } as? NSSegmentedControl
    }

    private static func button(_ title: String, in element: AnyObject) -> AnyObject? {
        first(element, children: { node in
            (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
        }) { node in
            node.accessibilityRole?() == .button && node.accessibilityLabel?() == title
        }
    }

    private static func settle(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        return condition()
    }

    private static func send(_ index: Int, to control: NSSegmentedControl) -> Bool {
        control.selectedSegment = index
        return control.sendAction(control.action, to: control.target)
    }

    private static func select(_ tool: MediaTool, in window: NSWindow) -> Bool {
        guard let control = window.contentView.flatMap(picker(in:)),
              let index = MediaTool.allCases.firstIndex(of: tool) else { return false }
        return send(index, to: control)
    }

    private static func fields(in view: NSView) -> [NSTextField] {
        var pending = [view]
        var fields: [NSTextField] = []
        while let node = pending.popLast() {
            if let field = node as? NSTextField, field.isEditable {
                fields.append(field)
            } else {
                pending.append(contentsOf: node.subviews.reversed())
            }
        }
        func position(_ field: NSTextField) -> CGFloat { field.convert(field.bounds, to: view).midX }
        return fields.sorted { position($0) < position($1) }
    }

    private static func edit(_ value: Int, field: NSTextField) -> Bool {
        guard let parent = field.window, parent.makeFirstResponder(field),
              let editor = field.currentEditor() as? NSTextView else { return false }
        let all = NSRange(location: 0, length: editor.string.utf16.count)
        editor.insertText(String(value), replacementRange: all)
        return parent.makeFirstResponder(nil)
    }

    private static func checkTrims(owner: MediaWorkspaceSelection, other: MediaWorkspaceSelection,
                                   exporting: NSWindow, editing: NSWindow, exportView: NSView, editView: NSView) -> String? {
        guard select(.videoCompressor, in: exporting) else { return "could not select video for trim" }
        guard settle({ fields(in: exportView).count == 2 }) else { return "video trim fields unavailable" }
        let original = fields(in: exportView)
        func unchanged() -> Bool { owner.trimStart == 1 && owner.trimEnd == 5 }
        guard original.count == 2, edit(5, field: original[1]), edit(1, field: original[0]), settle(unchanged),
              select(.videoCompressor, in: editing), settle({ fields(in: editView).count == 2 }) else {
            return "could not edit the first video's trim"
        }
        let peer = fields(in: editView)
        guard peer.map(\.doubleValue) == [0, 0], edit(3, field: peer[1]), settle({ other.trimEnd == 3 }),
              unchanged(), original.map(\.doubleValue) == [1, 5] else {
            return "opening or editing another video trim changed the first panel's range"
        }
        return nil
    }

    private static func validBatch(_ result: MediaResult, inputs: [URL]) -> Bool {
        guard result.imageBatchItems.map(\.inputURL) == inputs, result.outputURLs.count == inputs.count else {
            return false
        }
        return result.outputURLs.allSatisfy { MediaSupport.imageThumbnail(at: $0, maxPixel: 32) != nil }
    }

    private static func checkRetry(_ owner: MediaWorkspaceSelection, view: NSView, title: String,
                                   inputs: [URL], alternative: URL, result: MediaResult, failures: inout [String]) -> Bool {
        func action() -> AnyObject? { button(title, in: view) }
        guard settle({ action() != nil }), let stale = action() else {
            failures.append("the exporting panel did not offer Run Again")
            return false
        }

        // The first item and tool stay the same while a later input changes.
        owner.inputURLs = [inputs[0], alternative]
        _ = stale.accessibilityPerformPress?()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if owner.state != .completed(result) || action() != nil {
            failures.append("Run Again processed a different accepted input under the same tool")
        }
        owner.inputURLs = inputs
        func finished() -> Bool {
            guard case .completed(let current) = owner.state else { return false }
            return current.id != result.id
        }
        guard settle({ action()?.isAccessibilityEnabled?() == true }), action()?.accessibilityPerformPress?() == true,
              settle(finished), case .completed(let batch) = owner.state, validBatch(batch, inputs: inputs) else {
            failures.append("Run Again did not export the owning panel's original image batch")
            return false
        }
        return true
    }

    private static func checkWorkspaceActions(jpeg: Data, defaults: UserDefaults) throws -> [String] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Enough work to interact with the other window during a real export.
        func fixture(_ index: Int) throws -> URL {
            let url = directory.appendingPathComponent("image-\(index).jpg")
            try jpeg.write(to: url)
            return url
        }
        let inputs = try (0..<31).map(fixture)
        let alternate = try fixture(inputs.count)
        let owner = MediaWorkspaceSelection()
        let other = MediaWorkspaceSelection()
        let service = MediaService(replacesExistingOutputs: false)
        let strings = L10n.shared.s
        func window(_ workspace: MediaWorkspaceSelection, _ tool: MediaTool, _ inputs: [URL]) -> NSWindow {
            let content = MediaWorkspaceView(compact: false, media: service, initialInputs: inputs,
                                             initialTool: tool, workspace: workspace)
                .defaultAppStorage(defaults)
            let window = NSWindow(contentViewController: NSHostingController(rootView: content))
            window.setContentSize(CGSize(width: 640, height: 680))
            window.isReleasedWhenClosed = false
            show(window)
            return window
        }
        // Request only this process's accessibility tree. No desktop input or
        // Accessibility permission is needed to invoke the hosted SwiftUI actions.
        let attribute = "AXEnhancedUserInterface"
        let getter = NSSelectorFromString("accessibilityAttributeValue:")
        let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        let previous = NSApp.perform(getter, with: attribute)?.takeUnretainedValue() as? NSNumber ?? false
        NSApp.perform(setter, with: true, with: attribute)
        defer { NSApp.perform(setter, with: previous, with: attribute) }
        let exporting = window(owner, .imageCompressor, inputs)
        let editing = window(other, .textExtractor, [alternate])
        defer {
            exporting.close()
            editing.close()
        }
        func inputsLoaded() -> Bool { owner.inputURLs == inputs && other.inputURLs == [alternate] }
        guard let source = exporting.contentView, let peer = editing.contentView, settle(inputsLoaded),
              button(strings.mediaStartImage, in: source)?.accessibilityPerformPress?() == true else {
            return ["could not press Start on the image batch"]
        }
        guard settle({
            if case .running = owner.state { return true }
            return false
        }) else { return ["the image batch never entered its running state"] }

        var failures: [String] = []
        let switched = select(.imageCompressor, in: editing) && other.tool == .imageCompressor
        if !switched || other.inputURLs != [alternate] {
            failures.append("switching tools during another panel's export lost the second panel's accepted image")
        }
        if other.state != .idle { failures.append("the second panel showed the first panel's job") }
        func completed() -> Bool {
            if case .completed = owner.state { return true }
            return false
        }
        guard settle(completed), case .completed(let result) = owner.state else {
            return failures + ["switching the other panel's tool interrupted the image batch: \(owner.state)"]
        }
        if !validBatch(result, inputs: inputs) {
            failures.append("the real image batch did not create every decodable output")
        }
        if button(strings.mediaRunAgain, in: peer) != nil {
            failures.append("the other input in the same tool offered to repeat the first panel's export")
        }
        guard checkRetry(owner, view: source, title: strings.mediaRunAgain, inputs: inputs,
                         alternative: alternate, result: result, failures: &failures) else { return failures }
        for url in inputs + [alternate] where try Data(contentsOf: url) != jpeg {
            failures.append("a source image was modified")
            break
        }
        if let issue = checkTrims(owner: owner, other: other, exporting: exporting, editing: editing,
                                  exportView: source, editView: peer) {
            failures.append(issue)
        }
        return failures
    }

    private static func advance(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.008)))
        }
    }

    private struct Resize {
        let start: CGFloat
        let heights: [CGFloat]

        func intermediate(to end: CGFloat) -> Int {
            let lower = min(start, end) + 1
            let upper = max(start, end) - 1
            return heights.reduce(0) { count, value in
                value > lower && value < upper ? count + 1 : count
            }
        }
    }

    /// A tool's final measured height may only be known after layout.
    private static func capture(_ host: NotchWindowHost, action: () -> Bool) -> (Resize, Bool) {
        let initial = host.visibleFrame.height
        let delivered = action()
        let began = CACurrentMediaTime()
        var heights: [CGFloat] = []
        while CACurrentMediaTime() - began < 0.8 {
            advance(0.008)
            heights.append(min(host.visibleFrame.height, host.contentCanvasSize.height))
        }
        return (Resize(start: initial, heights: heights), delivered)
    }

    private static func show(_ window: NSWindow) {
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
    }

    private static func checkBacking(_ geometry: NotchGeometry, reduced: Bool) -> [String] {
        let initial = CGSize(width: geometry.expanded.width, height: 300)
        let backing = NotchWindowHost(content: AnyView(Color.black), geometry: geometry, size: initial,
                                      quickAccess: { _, _ in AnyView(Color.clear) })
        defer { backing.close() }
        show(backing.panel)
        backing.present(size: initial, geometry: geometry, animated: false, quickAccess: .initial)
        advance(0.1)
        var failures: [String] = []
        for height: CGFloat in [620, 320, 520] {
            let target = CGSize(width: initial.width, height: height)
            let (resize, ready) = capture(backing) {
                backing.probePresentDuringLayout(size: target, geometry: geometry)
            }
            let count = resize.intermediate(to: height)
            if !ready { failures.append("layout resize \(Int(height)) did not reserve its drawing area") }
            if !reduced && count < 3 { failures.append("layout resize \(Int(height)) has no visible intermediate frames") }
            print("MEDIA BACKING from=\(Int(resize.start)) to=\(Int(height)) reserved=\(ready) intermediate=\(count)")
        }
        if backing.concealedFrameChanges != 0 {
            failures.append("layout resizes concealed the island \(backing.concealedFrameChanges) times outside Mission Control")
        }
        return failures
    }

    private static func checkTools(_ host: NotchWindowHost, model: Model, reduced: Bool) -> [String] {
        var failures: [String] = []
        for index in [3, 2, 1, 0, 2, 3] {
            guard let control = host.panel.contentView.flatMap(picker(in:)) else {
                failures.append("media picker was not mounted")
                break
            }
            let (resize, delivered) = capture(host) {
                model.trace.removeAll()
                model.backingTooSmall = false
                return send(index, to: control)
            }
            let target = model.size.height
            let count = resize.intermediate(to: target)
            if !delivered { failures.append("tool \(index) action was not delivered") }
            if MediaTool.allCases[index] != model.workspace.tool { failures.append("tool \(index) was not selected") }
            if model.backingTooSmall { failures.append("tool \(index) started with a clipped backing view") }
            if !reduced && abs(resize.start - target) > 4 && count < 3 {
                failures.append("tool \(index) has no continuous resize")
            }
            if abs(target - host.visibleFrame.height) > 1 { failures.append("tool \(index) did not settle") }
            print("MEDIA MOTION tool=\(index) from=\(Int(resize.start)) to=\(Int(target)) intermediate=\(count) trace=\(model.trace.joined(separator: ","))")
        }
        return failures
    }

    static func runAndExit() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard let screen = NSScreen.main else { print("MEDIA MOTION FAILED: no display"); exit(1) }
        let domain = "com.yqsoftware.utilities.tests.media-motion.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defaults.register(defaults: Defaults.registeredDefaults)
        defaults.set(CommandLine.arguments.contains("--glass"), forKey: DefaultsKey.notchLiquidGlassEnabled)
        let geometry = NotchGeometry(screen: screen.frame, safeAreaTop: 32, cameraWidth: 180, layout: .spacious)
        let model = Model(geometry: geometry, defaults: defaults)
        let host = NotchWindowHost(content: AnyView(Content(model: model)), geometry: geometry, size: model.size,
                                   quickAccess: { _, _ in AnyView(Color.clear) })
        model.host = host
        show(host.panel)
        let observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                               object: nil, queue: .main) { _ in
            DispatchQueue.main.async { model.syncPreferences() }
        }
        advance(1)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var failures = checkBacking(geometry, reduced: reduceMotion)
        // Both ordinary panels share the last-tool preference, but each owns its selection.
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        guard let tiff = NSImage(named: NSImage.applicationIconName)?.tiffRepresentation,
              let jpg = NSBitmapImageRep(data: tiff)?.representation(using: .jpeg, properties: [:]),
              (try? jpg.write(to: input)) != nil else { print("MEDIA MOTION FAILED: image fixture"); exit(1) }
        let peer = MediaWorkspaceSelection()
        let peerView = MediaWorkspaceView(compact: false, media: model.media, initialInputs: [input],
                                          initialTool: .imageCompressor, workspace: peer)
            .defaultAppStorage(defaults)
        let peerWindow = NSWindow(contentViewController: NSHostingController(rootView: peerView))
        show(peerWindow)
        advance(0.1)
        failures += checkTools(host, model: model, reduced: reduceMotion)
        func matches(_ tool: MediaTool, retainsImage: Bool) -> Bool {
            let expected = retainsImage ? [input] : []
            return peer.tool == tool && peer.inputURLs == expected && (peer.outputURL != nil) == retainsImage
        }
        if !matches(.imageCompressor, retainsImage: true) {
            failures.append("the other panel lost its image when the island changed tools")
        }
        if let control = peerWindow.contentView.flatMap(picker(in:)) {
            for tool in [MediaTool.textExtractor, .videoCompressor] {
                _ = send(MediaTool.allCases.firstIndex(of: tool)!, to: control)
                advance(0.1)
                if !matches(tool, retainsImage: tool == .textExtractor) {
                    failures.append("wrong input or output after switching to \(tool)")
                }
            }
        } else {
            failures.append("second panel's tool picker unavailable")
        }
        if (try? Data(contentsOf: input)) != jpg { failures.append("tool switch changed the source image") }
        do { failures += try checkWorkspaceActions(jpeg: jpg, defaults: defaults) }
        catch { failures.append("workspace fixture: \(error)") }
        peerWindow.close()
        try? FileManager.default.removeItem(at: input)
        NotificationCenter.default.removeObserver(observer)
        host.close()
        defaults.removePersistentDomain(forName: domain)
        print("MEDIA MOTION \(failures.isEmpty ? "OK" : "FAILED") reduceMotion=\(reduceMotion) \(failures.joined(separator: "; "))")
        exit(failures.isEmpty ? 0 : 1)
    }

}
#endif
