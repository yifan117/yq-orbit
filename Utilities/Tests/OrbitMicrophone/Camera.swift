// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 2026-12-20. Detached camera and presentation fixtures.

let cameraEvents = NotificationCenter()
extension Notification.Name {
    static let AVCaptureDeviceWasConnected = Self("attached")
    static let AVCaptureDeviceWasDisconnected = Self("detached")
}

final class FixtureQueue {
    static let main = FixtureQueue(label: "main")
    static var work: [() -> Void] = []
    init(label: String) {}
    func async(_ job: @escaping () -> Void) { Self.work.append(job) }
    static func drain() {
        while !work.isEmpty { work.removeFirst()() }
    }
}

final class AVCaptureDevice {
    enum Kind { case builtInWideAngleCamera, external, continuityCamera }
    enum Medium { case video }
    enum Position { case unspecified }
    enum Status { case authorized, denied, restricted, notDetermined }
    static var status = Status.notDetermined
    static var completion: ((Bool) -> Void)?
    static func authorizationStatus(for medium: Medium) -> Status { status }
    static func requestAccess(for medium: Medium, completionHandler: @escaping (Bool) -> Void) {
        completion = completionHandler
    }
    static var userPreferredCamera: AVCaptureDevice?
    static var available: [AVCaptureDevice] = []
    struct DiscoverySession {
        init(deviceTypes: [Kind], mediaType: Medium, position: Position) {}
        var devices: [AVCaptureDevice] { AVCaptureDevice.available }
    }
    let uniqueID: String
    init(_ name: String) { uniqueID = name }
}

struct AVCaptureDeviceInput {
    let device: AVCaptureDevice
    init(device: AVCaptureDevice) throws { self.device = device }
}
final class AVCaptureSession: NSObject {
    enum Preset { case medium }
    static let runtimeErrorNotification = Notification.Name("failed")
    static let wasInterruptedNotification = Notification.Name("interrupted")
    var inputs: [AVCaptureDeviceInput] = []
    var isRunning = false
    var configurations = 0
    var starts = 0
    var sessionPreset: Preset?
    static var accepts = true
    func beginConfiguration() { configurations += 1 }
    func commitConfiguration() {}
    func canSetSessionPreset(_ value: Preset) -> Bool { true }
    func canAddInput(_ input: AVCaptureDeviceInput) -> Bool { Self.accepts }
    func addInput(_ input: AVCaptureDeviceInput) { inputs.append(input) }
    func removeInput(_ input: AVCaptureDeviceInput) { inputs.removeAll() }
    func startRunning() { isRunning = true; starts += 1 }
    func stopRunning() { isRunning = false }
}

final class QuickToolHotkey {
    var onPress: (() -> Void)?
    init(id: Int) {}
    func sync(enabled: Bool, shortcut: GlobalShortcut, storageKey: String) -> Bool { true }
    func unregister() {}
}
enum GlobalShortcut {
    case cameraPreviewDefault
    static func saved(for key: String, fallback: Self) -> Self { fallback }
}
enum DefaultsKey {
    static let cameraPreviewShortcut = "shortcut"
    static let cameraPreviewShortcutEnabled = "enabled"
}
struct UserDefaults {
    static let standard = Self()
    func bool(forKey key: String) -> Bool { false }
}
struct AppFeature {
    static let cameraPreview = Self()
    let isAvailable = true
}
struct SessionActivity {
    static let shared = Self()
    let isActive = true
}
struct Permissions {
    static let shared = Self()
    func refresh() {}
}
struct NotchService {
    enum Module { case camera }
    static let shared = Self()
    let selected = Module.camera
    let expanded = true
    let showingAppPanel = false
    let captureControls: Int? = nil
    func open(_ module: Module) {}
}
enum NotchCameraSupport {
    static func isEnabled() -> Bool { true }
    static func canPresent(expanded: Bool, selected: NotchService.Module, appPanel: Bool,
                           captureControls: Bool) -> Bool { true }
}
final class NSPanel {
    var alphaValue = 1.0
    var isVisible = false
    func orderFrontRegardless() { isVisible = true }
    func makeKey() {}
    func animator() -> NSPanel { self }
    func orderOut(_ sender: Any?) { isVisible = false }
}
final class NSAnimationContext {
    var duration = 0.0
    static func runAnimationGroup(_ block: (NSAnimationContext) -> Void) { block(NSAnimationContext()) }
}
extension CameraPreviewService {
    func installMonitors(for panel: NSPanel) {}
    func removeMonitors() {}
    func position(_ panel: NSPanel) {}
    func ensurePanel() -> NSPanel { NSPanel() }
}

let suite = TestSuite()
let camera = CameraPreviewService.shared
camera.showEmbedded()
suite.expect(camera.keepsNotchPermissionPrompt && camera.state == .waitingPermission, "permission protects notch")
let stale = AVCaptureDevice.completion
camera.hide()
camera.showEmbedded()
stale?(true)
FixtureQueue.drain()
suite.expect(camera.state == .waitingPermission && camera.session == nil, "a stale permission grant cannot start capture")
AVCaptureDevice.completion?(false)
FixtureQueue.drain()
suite.expect(camera.state == .denied && camera.session == nil, "denial creates no session")
camera.hide()
AVCaptureDevice.status = .authorized
camera.showEmbedded()
suite.expect(camera.state == .noCamera, "an empty inventory waits for a connection")
let a = AVCaptureDevice("A"), b = AVCaptureDevice("B")
AVCaptureDevice.available = [a, b]
AVCaptureDevice.userPreferredCamera = b
cameraEvents.post(name: .AVCaptureDeviceWasConnected, object: nil)
let first = camera.session
camera.hide()
FixtureQueue.drain()
suite.expect(first?.configurations == 0 && camera.state == .idle, "closing cancels queued configuration")
camera.showEmbedded()
FixtureQueue.drain()
let running = camera.session
suite.expect(camera.state == .running && running?.inputs.first?.device === b, "start with the preferred camera")
AVCaptureDevice.available = [a]
cameraEvents.post(name: .AVCaptureDeviceWasDisconnected, object: nil)
FixtureQueue.drain()
suite.expect(running?.inputs.first?.device === a && AVCaptureDevice.userPreferredCamera === b
             && running?.starts == 1, "fallback changes input without restarting or recording a preference")
AVCaptureDevice.available = [a, b]
camera.selectCamera(b)
camera.selectCamera(a)
FixtureQueue.drain()
suite.expect(AVCaptureDevice.userPreferredCamera === a && running?.inputs.first?.device === a,
             "the last explicit selection wins")
cameraEvents.post(name: AVCaptureSession.wasInterruptedNotification, object: running)
FixtureQueue.drain()
suite.expect(camera.state == .unavailable && running?.isRunning == false && running?.inputs.isEmpty == true,
             "interruption releases the device")
AVCaptureSession.accepts = false
camera.retryCapture()
FixtureQueue.drain()
suite.expect(camera.state == .unavailable && camera.session == nil, "a rejected input stops the session")
AVCaptureSession.accepts = true
camera.retryCapture()
FixtureQueue.drain()
cameraEvents.post(name: AVCaptureSession.runtimeErrorNotification, object: running)
suite.expect(camera.state == .running, "an old error cannot stop a fresh session")
camera.hide()
FixtureQueue.drain()
suite.finish()
