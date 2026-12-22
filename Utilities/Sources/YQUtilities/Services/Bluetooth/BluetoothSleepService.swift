// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Rebuilt by YQ Software Solutions on 2026-12-22. Isolate hardware access from the sleep session.

import AppKit
import IOKit

protocol BluetoothSleepEnvironment: AnyObject {
    var supported: Bool { get }
    var events: NotificationCenter { get }
    var enabled: Bool { get }
    var restore: Bool { get }
    var pending: Bool { get set }
    func readPower() -> Bool
    func writePower(_ value: Bool)
}

final class BluetoothSleepService {
    private static let mac = WorkspaceRadio()
    static let shared = BluetoothSleepService(mac)
    static var isSupported: Bool { mac.supported }

    private let environment: BluetoothSleepEnvironment
    private var unsubscribe: (() -> Void)?

    init(_ environment: BluetoothSleepEnvironment) {
        self.environment = environment
    }

    deinit { stop() }

    func stop() {
        unsubscribe?()
        unsubscribe = nil
    }

    func syncWithPreferences() {
        guard environment.supported else { return }
        // Complete the previous session even after a relaunch with the feature disabled.
        resume()
        guard environment.enabled else { return stop() }
        guard unsubscribe == nil else { return }

        let center = environment.events
        let sleep = center.addObserver(forName: NSWorkspace.willSleepNotification,
                                       object: nil, queue: .main) { [weak self] _ in self?.suspend() }
        let wake = center.addObserver(forName: NSWorkspace.didWakeNotification,
                                      object: nil, queue: .main) { [weak self] _ in self?.resume() }
        unsubscribe = {
            center.removeObserver(sleep)
            center.removeObserver(wake)
        }
    }

    private func suspend() {
        let command = BluetoothSleepSupport.sleepPlan(
            isPoweredOn: environment.readPower(), restoresOnWake: environment.restore)
        environment.pending = command.owesRestore
        if command.powersOff { environment.writePower(false) }
    }

    private func resume() {
        let turnOn = BluetoothSleepSupport.restores(
            owesRestore: environment.pending, isPoweredOn: environment.readPower())
        environment.pending = false
        if turnOn { environment.writePower(true) }
    }
}

private final class WorkspaceRadio: BluetoothSleepEnvironment {
    let supported: Bool = {
        let handle = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOBluetoothHCIController"))
        if handle == IO_OBJECT_NULL { return false }
        IOObjectRelease(handle)
        return true
    }()

    var events: NotificationCenter { NSWorkspace.shared.notificationCenter }
    var enabled: Bool {
        AppFeature.bluetoothSleep.isAvailable &&
            UserDefaults.standard.bool(forKey: DefaultsKey.bluetoothSleepEnabled)
    }
    var restore: Bool { UserDefaults.standard.bool(forKey: DefaultsKey.bluetoothSleepRestoreOnWake) }
    var pending: Bool {
        get { UserDefaults.standard.bool(forKey: DefaultsKey.bluetoothSleepRestorePending) }
        set { UserDefaults.standard.set(newValue, forKey: DefaultsKey.bluetoothSleepRestorePending) }
    }

    // Keep the library loaded for the lifetime of the function pointers.
    private struct Driver {
        typealias Read = @convention(c) () -> Int32
        typealias Write = @convention(c) (Int32) -> Void
        let read: Read
        let write: Write

        init?() {
            guard let library = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY) else { return nil }
            guard let reader = dlsym(library, "IOBluetoothPreferenceGetControllerPowerState"),
                  let writer = dlsym(library, "IOBluetoothPreferenceSetControllerPowerState") else {
                dlclose(library)
                return nil
            }
            read = unsafeBitCast(reader, to: Read.self)
            write = unsafeBitCast(writer, to: Write.self)
        }
    }

    private static let driver = Driver()
    func readPower() -> Bool { (Self.driver?.read() ?? 0) != 0 }
    func writePower(_ value: Bool) { Self.driver?.write(value ? 1 : 0) }
}
