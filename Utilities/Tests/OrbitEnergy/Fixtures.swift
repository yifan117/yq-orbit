// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 2026-12-20. Supply deterministic readings and record native requests.

import Foundation
import CoreGraphics

let suite = TestSuite()
func expect(_ result: Bool, _ message: String, line: UInt = #line) {
    suite.expect(result, message, line: line)
}

// Insert cores
var counters: [Int32]?
func processorInfo<T>(_ flavor: processor_flavor_t, stride: Int,
                      _ read: (processor_info_array_t, Int) -> T) -> T? {
    guard var data = counters else { return nil }
    let count = data.count / stride
    return data.withUnsafeMutableBufferPointer { read($0.baseAddress!, count) }
}

let sampler = CPUCoreSampler()
counters = [0, 0, 0, 0, -1, 0, 0, 0]
expect(sampler.sample(now: 1) == [nil, nil], "first read primes every slot")
counters = [1, 2, 4, 1, 0, 0, 3, 0]
expect(sampler.sample(now: 13.5) == [0.5, 0.25], "inclusive gap, busy states and unsigned wrap")
counters = [2, 2, 4, 1]
expect(sampler.sample(now: 14) == [nil], "topology change")
counters = [3, 2, 4, 1]
expect(sampler.sample(now: 14) == [nil], "zero interval")
counters = [3, 2, 5, 1]
expect(sampler.sample(now: 15) == [0], "zero interval replaces baseline")
counters = [4, 2, 5, 1]
expect(sampler.sample(now: 28) == [nil], "stale interval")
counters = nil
expect(sampler.sample(now: 29).isEmpty, "failed read")
counters = [5, 2, 6, 1]
expect(sampler.sample(now: 30) == [nil], "failure drops baseline")

// No real queues, alerts, input events or volume operations in the extracted methods.
private typealias DispatchQueue = FixtureQueue
final class FixtureQueue {
    enum QoS { case utility }
    static let main = FixtureQueue(), worker = FixtureQueue()
    static func global(qos: QoS) -> FixtureQueue { worker }
    var jobs: [() -> Void] = []
    func async(_ block: @escaping () -> Void) { jobs.append(block) }
    func asyncAfter(deadline: DispatchTime, execute: DispatchWorkItem) { jobs.append { execute.perform() } }
    func drain() { while !jobs.isEmpty { jobs.removeFirst()() } }
}

// Insert state
struct DiskDeviceReading { let canEject: Bool; let id = "a", mountPath = "/fixture" }
enum NSWorkspace {
    enum Failure: Error { case busy }
    static let shared = Workspace()
    final class Workspace {
        var fail = false
        func unmountAndEjectDevice(at url: URL) throws {
            if fail { throw Failure.busy }
        }
    }
}
final class Disk {
    var states: [String: DiskEjectState] = [:]
    var fallback = false
    func ejectWithDiskArbitration(_ disk: DiskDeviceReading, fallbackError: Error) {
        fallback = (fallbackError as? NSWorkspace.Failure) == .busy
    }
    // Insert disk
}
let disk = Disk()
disk.eject(.init(canEject: false))
expect(FixtureQueue.main.jobs.isEmpty && FixtureQueue.worker.jobs.isEmpty, "skip protected disk")
for fail in [false, true] {
    NSWorkspace.shared.fail = fail
    disk.eject(.init(canEject: true))
    FixtureQueue.main.drain()
    expect(disk.states["a"] == .ejecting, "publish ejecting before result")
    FixtureQueue.worker.drain()
    FixtureQueue.main.drain()
    expect(disk.fallback == fail && disk.states["a"] == (fail ? .ejecting : .ready), "fallback owns failure")
}

final class CentralRead {
    enum State { case poweredOn, resetting, unknown, poweredOff, unsupported, unauthorized }
    static let batteryService = "180F"
    final class Device {
        let identifier = UUID()
        weak var delegate: CentralRead?
    }
    final class CBCentralManager {
        var state = State.unknown, devices = [Device(), Device()]
        var requests = 0, connections = 0
        var onConnect: (() -> Void)?
        func retrieveConnectedPeripherals(withServices services: [String]) -> [Device] {
            requests += 1
            return services == ["180F"] ? devices : []
        }
        func connect(_ device: Device) {
            expect(device.delegate?.pending.contains(device.identifier) == true &&
                   device.delegate?.peripherals[device.identifier] === device, "register before connecting")
            connections += 1
            onConnect?()
        }
    }
    let cancellation = BoundedProcessCancellation()
    var finished = false, didRetrieve = false
    var pending = Set<UUID>(), peripherals = [UUID: Device]()
    func finish() { finished = true }
    // Insert central
}
let central = CentralRead.CBCentralManager(), reader = CentralRead()
for state in [CentralRead.State.unknown, .resetting, .poweredOn, .poweredOn, .poweredOff] {
    central.state = state
    reader.centralManagerDidUpdateState(central)
}
expect(central.requests == 1 && central.connections == 2 && reader.finished, "one retrieval until power off")
let interrupted = CentralRead()
central.state = .poweredOn
central.onConnect = { interrupted.cancellation.cancel() }
interrupted.centralManagerDidUpdateState(central)
expect(interrupted.finished && central.connections == 3, "stop mid-batch")
central.devices = []
let empty = CentralRead()
empty.centralManagerDidUpdateState(central)
expect(empty.finished, "finish an empty scan")

// Both registry clients consume retained properties and release acquired handles.
private typealias io_object_t = UInt32
private typealias io_iterator_t = UInt32
private let kIOMainPortDefault = 0, kIOReturnSuccess = 0
private let kAppleClamshellCausesSleepKey = "Lid"
var released = [UInt32](), entries: [UInt32] = [1, 2, 3]
var properties: [UInt32: AnyObject] = [1: "bad" as NSString, 2: ["Device Utilization %": 0] as NSDictionary]
private func fixtureIOServiceMatching(_ name: String) -> String { name }
private func fixtureIOServiceGetMatchingServices(_ port: Int, _ name: String, _ handle: inout UInt32) -> Int {
    handle = 99
    return name == "IOAccelerator" ? 0 : 1
}
private func fixtureIOServiceGetMatchingService(_ port: Int, _ name: String) -> UInt32 { name == "IOPMrootDomain" ? 9 : 0 }
private func fixtureIOIteratorNext(_ handle: UInt32) -> UInt32 { entries.isEmpty ? 0 : entries.removeFirst() }
private func fixtureIOObjectRelease(_ handle: UInt32) { released.append(handle) }
private func fixtureIORegistryEntryCreateCFProperty(_ entry: UInt32, _ key: CFString, _ allocator: CFAllocator?,
                                     _ options: Int) -> Unmanaged<AnyObject>? {
    expect(key as String == (entry == 9 ? "Lid" : "PerformanceStatistics"), "only selected property")
    return properties[entry].map { .passRetained($0) }
}
var assertions = NSDictionary(), copyStatus = 0
private func fixtureIOPMCopyAssertionsByProcess(_ result: inout Unmanaged<CFDictionary>?) -> Int {
    result = .passRetained(assertions as CFDictionary)
    return copyStatus
}
enum Monitor {
    // Insert gpu
    static func check() {
        expect(readGPUUsage() == 0 && entries == [3] && released == [1, 2, 99], "first usable GPU, no read ahead")
        expect(readGPUUsage() == nil && released.suffix(2) == [3, 99], "release on exhaustion")
        entries = [4]
        properties[4] = ["Device Utilization %": 45] as NSDictionary
        expect(readGPUUsage() == 0.45, "scale integer utilisation to a fraction")
    }
}
Monitor.check()

final class KeepAwakeManager {
    final class Source {
        let send: () -> Void
        init(_ send: @escaping () -> Void) { self.send = send }
    }
    var powerSourceRunLoopSource: Source?
    var powerDisconnectDelay = 0, installs = 0, removals = 0
    var evaluations = [Double]()
    func IOPSNotificationCreateRunLoopSource(_ callback: @escaping @convention(c) (UnsafeMutableRawPointer?) -> Void,
                                             _ context: UnsafeMutableRawPointer?) -> Unmanaged<Source>? {
        .passRetained(Source { callback(context) })
    }
    enum Mode { case commonModes }
    func CFRunLoopGetMain() -> Int { 0 }
    func CFRunLoopAddSource(_ loop: Int, _ source: Source, _ mode: Mode) { installs += 1 }
    func CFRunLoopRemoveSource(_ loop: Int, _ source: Source, _ mode: Mode) { removals += 1 }
    func evaluateAutomation() { evaluations.append(0) }
    func scheduleAutomationEvaluation(after: Double) { evaluations.append(after) }

    enum SessionTrigger { case manual, launch, automation }
    enum EndReason { case timer }
    enum AppFeature { case keepAwake; var isAvailable: Bool { true } }
    typealias Rules = Set<KeepAwakeAutomationCondition>
    struct BatteryInfo { let isOnBattery = true }
    enum SystemInfo { static func batterySnapshot() -> BatteryInfo? { BatteryInfo() } }
    static func hasExternalDisplay() -> Bool? { true }
    var sessionTrigger: SessionTrigger?
    var automationSuppressedUntilConditionsClear = false, requireAll = true
    var activeAutomationConditions = Rules(), samples = 0, activations = 0
    func currentEnabledAutomationConditions() -> Rules { [.power, .externalDisplay] }
    func automationRequiresAllConditions() -> Bool { requireAll }
    func batterySnapshot(powerEnabled: Bool) -> BatteryInfo? { samples += 1; return powerEnabled ? BatteryInfo() : nil }
    func batteryProtectionPercent(for sample: BatteryInfo?) -> Int? { nil }
    func currentMatchingAutomationConditions(enabled: Rules, battery: BatteryInfo?) -> Rules { [.externalDisplay] }
    func activate(end: Date?, trigger: SessionTrigger, assertionFailureReason: EndReason, battery: BatteryInfo?) {
        expect(end == nil && trigger == .automation && battery != nil &&
               activeAutomationConditions == [.externalDisplay], "publish matches before indefinite handoff")
        activations += 1
    }

    enum DefaultsKey { case keepAwakeMouseJiggleEnabled }
    enum UserDefaults {
        static let standard = UserDefaults.on
        case on
        func bool(forKey: DefaultsKey) -> Bool { true }
    }
    var isActive = true, syncs = 0
    var pendingMouseReturn: DispatchWorkItem?
    static var cursor = CGPoint.zero, canPost = true
    func syncMouseJiggleTimer() { syncs += 1 }
    static func currentMouseLocation() -> CGPoint? { cursor }
    static func mouseJiggleTarget(from origin: CGPoint) -> CGPoint? { CGPoint(x: 1, y: 1) }
    static func postMouseMove(to target: CGPoint) -> Bool {
        if canPost { cursor = target }
        return canPost
    }
    // Insert power

    func check() {
        setPowerMonitoringEnabled(true)
        setPowerMonitoringEnabled(true)
        powerSourceRunLoopSource?.send()
        powerDisconnectDelay = 1
        powerSourceRunLoopSource?.send()
        setPowerMonitoringEnabled(false)
        setPowerMonitoringEnabled(false)
        expect(installs == 1 && removals == 1 && evaluations == [0.1, 0], "idempotent monitoring and live delay")

        expect(!continueAutomaticallyAfterTimerIfNeeded() && samples == 0, "no timer owner")
        sessionTrigger = .launch
        expect(!continueAutomaticallyAfterTimerIfNeeded() && activations == 0, "partial All match")
        requireAll = false
        expect(continueAutomaticallyAfterTimerIfNeeded() && samples == 2 && activations == 1, "Any handoff")

        expect(!Self.lidSleepIsAllowed(), "no lid policy")
        properties[9] = NSNumber(value: true)
        copyStatus = 1
        expect(!Self.lidSleepIsAllowed(), "failed copy with a dictionary")
        copyStatus = 0
        assertions = [1: [], 2: [["ProcessingHotPlug": true]]]
        expect(!Self.lidSleepIsAllowed(), "inspect every process")
        assertions = [1: [["AssertLevel": 0, "ProcessingHotPlug": true]]]
        expect(Self.lidSleepIsAllowed() && released.suffix(4) == [9, 9, 9, 9], "released assertion on battery")
        assertions = [1: "invalid"]
        expect(!Self.lidSleepIsAllowed(), "reject malformed process assertions")

        jiggleMousePointer()
        let pending = pendingMouseReturn
        Self.canPost = false
        jiggleMousePointer()
        expect(pending != nil && pending === pendingMouseReturn && syncs == 0, "failed post keeps previous work")
        Self.canPost = true
        Self.cursor = CGPoint(x: 3, y: -1)
        FixtureQueue.main.drain()
        expect(Self.cursor == .zero && pendingMouseReturn == nil, "inclusive two-point tolerance on both axes")
        jiggleMousePointer()
        Self.cursor.x = 3.01
        FixtureQueue.main.drain()
        expect(Self.cursor.x == 3.01, "respect pointer movement")
        isActive = false
        jiggleMousePointer()
        expect(syncs == 1, "inactive session resynchronises timer")
    }
}
KeepAwakeManager().check()

enum MetricFormat {
    // Insert clock
}
// Insert row
final class ProcessFixture {
    struct L10n {
        static let shared = L10n()
        var s: Self { self }
        let language = "en", uninstallerCancel = "Cancel"
    }
    struct FeatureStrings {
        static func killProcess(_ language: String) -> Self { Self() }
        let confirmForceKillFormat = "Quit %@?", forceKillButton = "Quit"
    }
    enum NSApp { static func activate(ignoringOtherApps: Bool) {} }
    final class NSAlert {
        enum Style { case critical }
        enum Response { case alertFirstButtonReturn, cancel }
        final class Button { var hasDestructiveAction = false, keyEquivalent = "" }
        static var confirm = false
        var alertStyle: Style?, messageText = "", buttons: [Button] = []
        func addButton(withTitle title: String) -> Button {
            let button = Button()
            buttons.append(button)
            return button
        }
        func runModal() -> Response {
            expect(alertStyle == .critical && messageText == "Quit Test?" &&
                   buttons.first?.hasDestructiveAction == true && buttons.last?.keyEquivalent == "\u{1b}",
                   "panel title, destructive action and Escape")
            return Self.confirm ? .alertFirstButtonReturn : .cancel
        }
        static func confirmAboveIsland(_ title: String, message: String, action: String,
                                       destructive: Bool, cancel: String) -> Bool {
            expect(title == "Quit Test?" && destructive && action == "Quit" && cancel == "Cancel", "notch labels")
            return confirm
        }
    }
    final class KillProcessService {
        static let shared = KillProcessService()
        var calls = [UInt64]()
        func kill(pid: pid_t, name: String, startedAt: UInt64, force: Bool) { calls.append(startedAt) }
    }
    var allowed = true
    func canForceQuit(_ row: ProcessUsage) -> Bool { allowed }

    static var clockAvailable = true
    static func mach_timebase_info(_ info: inout mach_timebase_info_data_t) -> Int32 {
        info.numer = 2
        info.denom = 1
        return clockAvailable ? KERN_SUCCESS : KERN_FAILURE
    }
    static func proc_listallpids(_ buffer: UnsafeMutableRawPointer?, _ size: Int32) -> Int32 {
        guard let buffer else { return 1 }
        let ids: [pid_t] = [-1, 0, 1, 2, 3, 4, 5]
        ids.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        return 100
    }
    static func proc_pid_rusage(_ pid: pid_t, _ flavor: Int32, _ data: UnsafeMutablePointer<rusage_info_t?>) -> Int32 {
        expect(pid > 0, "ignore nonpositive PIDs")
        let info = UnsafeMutableRawPointer(data).assumingMemoryBound(to: rusage_info_current.self)
        info.pointee.ri_user_time = pid == 3 || pid == 4 ? .max : UInt64(pid)
        info.pointee.ri_system_time = pid == 4 ? 0 : 1
        return pid == 2 ? -1 : 0
    }
    // Insert process
    func check() {
        expect(Self.cpuTimePerPid() == [1: 4, 5: 12], "skip failed reads, sum overflow and conversion overflow")
        Self.clockAvailable = false
        expect(Self.cpuTimePerPid().isEmpty, "unavailable timebase produces no samples")
        let row = ProcessUsage(pid: 10, name: "Test", value: 0, startedAt: 99)
        confirmForceQuit(row, inNotch: false)
        NSAlert.confirm = true
        confirmForceQuit(row, inNotch: true)
        allowed = false
        FixtureQueue.main.drain()
        expect(KillProcessService.shared.calls.isEmpty, "panel cancellation and deferred identity recheck")
        allowed = true
        confirmForceQuit(row, inNotch: false)
        confirmForceQuit(row, inNotch: true)
        expect(KillProcessService.shared.calls == [99], "only panel is synchronous")
        FixtureQueue.main.drain()
        expect(KillProcessService.shared.calls == [99, 99], "both preserve the selected start time")
    }
}
let processFixture = ProcessFixture()
processFixture.check()
OrbitEnergyRegressionTests.run(suite)
suite.finish()
