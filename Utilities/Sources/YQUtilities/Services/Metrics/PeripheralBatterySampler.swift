// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Snapshot battery inputs under lock and reserve one Bluetooth refresh per interval.
// Modified by YQ Software Solutions on 2026-12-20. Separate Bluetooth teardown from locked cache transitions.

import Foundation
import CoreBluetooth
import IOKit

protocol PeripheralBluetoothReading: AnyObject {
    func start()
    func cancel()
}

final class PeripheralBatterySampler {
    private let lock = NSLock()
    private let bluetoothQueue: DispatchQueue
    private let readFast: () -> [PeripheralBatteryDevice]
    private let readProfiler: (BoundedProcessCancellation) -> Data
    private let makeBluetoothRead: (DispatchQueue, BoundedProcessCancellation, @escaping ([BluetoothBatteryReading]) -> Void) -> PeripheralBluetoothReading
    private let currentTime: () -> TimeInterval
    private var enabled = false
    private var generation = UUID()
    private var cached = PeripheralBatterySample()
    private var cachedAt: TimeInterval = -.greatestFiniteMagnitude
    private var cachedBluetoothDevices: [PeripheralBatteryDevice] = []
    private var bluetoothObservedAt: TimeInterval = -.greatestFiniteMagnitude
    private var bluetoothStartedAt: TimeInterval = -.greatestFiniteMagnitude
    private var bluetoothFinishedAt: TimeInterval = -.greatestFiniteMagnitude
    private var request: BoundedProcessCancellation?
    // The reader itself belongs only to bluetoothQueue.
    private var bluetoothBatteryRead: (request: BoundedProcessCancellation, reader: PeripheralBluetoothReading)?
    private let fastCacheInterval: TimeInterval = 15
    private let bluetoothCacheInterval: TimeInterval = 300
    /// Called on the Bluetooth queue after a refresh stores new devices, so
    /// the owner can read them now instead of at its next sampling stride.
    /// Set once before sampling starts.
    var onBluetoothRefresh: (() -> Void)?

    init(bluetoothQueue: DispatchQueue = DispatchQueue(label: "com.yqsoftware.utilities.peripheral-battery.bluetooth", qos: .utility),
         readFast: @escaping () -> [PeripheralBatteryDevice] = PeripheralBatterySampler.readFastDevices,
         readProfiler: @escaping (BoundedProcessCancellation) -> Data = PeripheralBatterySampler.readBluetoothSystemProfilerData,
         makeBluetoothRead: @escaping (DispatchQueue, BoundedProcessCancellation, @escaping ([BluetoothBatteryReading]) -> Void) -> PeripheralBluetoothReading = {
             BluetoothBatteryRead(queue: $0, cancellation: $1, completion: $2)
         },
         currentTime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.bluetoothQueue = bluetoothQueue
        self.readFast = readFast
        self.readProfiler = readProfiler
        self.makeBluetoothRead = makeBluetoothRead
        self.currentTime = currentTime
    }

    /// SystemMonitor supplies the combined demand, not one surface's demand.
    func setEnabled(_ enabled: Bool) {
        let interrupted: BoundedProcessCancellation? = lock.withLock {
            guard enabled != self.enabled else { return nil }
            self.enabled = enabled
            generation = UUID()
            cachedAt = -.greatestFiniteMagnitude

            let previous = request
            request = nil
            if previous != nil {
                // An interrupted refresh must be immediately eligible on resume.
                bluetoothStartedAt = -.greatestFiniteMagnitude
                bluetoothFinishedAt = -.greatestFiniteMagnitude
            }
            if enabled, currentTime() - bluetoothObservedAt >= bluetoothCacheInterval {
                cachedBluetoothDevices.removeAll()
            }

            guard let previous else { return nil }
            // Enqueue before another generation can reserve a reader.
            bluetoothQueue.async { [weak self] in
                guard let self, let active = self.bluetoothBatteryRead, active.request === previous else { return }
                active.reader.cancel()
                self.bluetoothBatteryRead = nil
            }
            return previous
        }
        // Cancelling a profiler process can call back into the sampler.
        interrupted?.cancel()
    }

    func sample(now: TimeInterval) -> PeripheralBatterySample {
        guard let token = lock.withLock({ enabled ? generation : nil }) else { return PeripheralBatterySample() }
        startBluetoothRefreshIfNeeded(now: now)
        enum Input {
            case ready(PeripheralBatterySample)
            case combine([PeripheralBatteryDevice], TimeInterval)
        }
        let input: Input = lock.withLock {
            guard enabled, token == generation else { return .ready(PeripheralBatterySample()) }
            if now - cachedAt < fastCacheInterval { return .ready(cached) }
            return .combine(cachedBluetoothDevices, bluetoothObservedAt)
        }
        switch input {
        case .ready(let sample): return sample
        case .combine(let wireless, let timestamp):
            let local = readFast()
            var times = [String: TimeInterval]()
            for device in local { times[device.id] = now }
            for device in wireless { times[device.id] = timestamp }
            let sample = PeripheralBatterySample(devices: Self.uniqueDevices(from: local + wireless), observedAt: times)
            return lock.withLock {
                guard enabled, token == generation else { return PeripheralBatterySample() }
                cachedAt = now
                cached = sample
                return sample
            }
        }
    }

    private func startBluetoothRefreshIfNeeded(now: TimeInterval) {
        let reservation: BoundedProcessCancellation? = lock.withLock {
            guard enabled, PeripheralBatteryRefreshPolicy.shouldStartBluetoothRefresh(
                now: now, lastStartedAt: bluetoothStartedAt, lastFinishedAt: bluetoothFinishedAt,
                isRunning: request != nil, interval: bluetoothCacheInterval) else { return nil }
            bluetoothStartedAt = now
            request = BoundedProcessCancellation()
            return request
        }
        guard let request = reservation else { return }

        bluetoothQueue.async { [weak self] in
            guard let self, !request.isCancelled else { return }
            let profilerData = self.readProfiler(request)
            guard !request.isCancelled else { return }
            let profilerDevices = PeripheralBatterySupport.bluetoothDevices(fromSystemProfilerJSON: profilerData)
            let knownKinds = PeripheralBatterySupport.bluetoothKindsByName(fromSystemProfilerJSON: profilerData)
            let reader = self.makeBluetoothRead(self.bluetoothQueue, request) { [weak self] readings in
                guard let self, !request.isCancelled else { return }
                let devices = PeripheralBatterySupport.mergingBluetoothReadings(
                    readings, into: profilerDevices, knownKinds: knownKinds)
                self.finishBluetoothRefresh(with: devices, request: request, observedAt: now)
                if self.bluetoothBatteryRead?.request === request { self.bluetoothBatteryRead = nil }
            }
            self.bluetoothBatteryRead = (request, reader)
            if request.isCancelled {
                reader.cancel()
                self.bluetoothBatteryRead = nil
            } else { reader.start() }
        }
    }

    private func finishBluetoothRefresh(with devices: [PeripheralBatteryDevice],
                                        request: BoundedProcessCancellation, observedAt: TimeInterval) {
        let onRefresh: (() -> Void)? = lock.withLock {
            guard enabled, self.request === request, !request.isCancelled else { return nil }
            self.request = nil
            cachedAt = -.greatestFiniteMagnitude
            cachedBluetoothDevices = devices
            bluetoothObservedAt = observedAt
            bluetoothFinishedAt = currentTime()
            return onBluetoothRefresh
        }
        onRefresh?()
    }

    private static func readBluetoothSystemProfilerData(cancellation: BoundedProcessCancellation) -> Data {
        let result = BoundedProcessRunner.run(
            "/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"],
            timeout: 2, maxOutputBytes: 4 * 1024 * 1024, cancellation: cancellation)
        return result.status == 0 && !cancellation.isCancelled ? result.output : Data()
    }

    private static func readFastDevices() -> [PeripheralBatteryDevice] {
        let devices = readMatchingServices(named: "AppleDeviceManagementHIDEventService")
            + readMatchingServices(named: "IOHIDDevice")
        return uniqueDevices(from: devices)
    }

    private static func readMatchingServices(named className: String) -> [PeripheralBatteryDevice] {
        guard let matching = IOServiceMatching(className) else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var devices: [PeripheralBatteryDevice] = []
        var service = IOIteratorNext(iterator)
        while service != 0 {
            if let properties = properties(for: service),
               let device = device(from: properties, service: service) {
                devices.append(device)
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return devices
    }

    private static func properties(for service: io_object_t) -> [String: Any]? {
        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let unmanaged else {
            return nil
        }
        let properties = unmanaged.takeRetainedValue() as NSDictionary
        return properties as? [String: Any]
    }

    private static func device(from properties: [String: Any],
                               service: io_object_t) -> PeripheralBatteryDevice? {
        let name = PeripheralBatterySupport.name(in: properties)
        let percent = PeripheralBatterySupport.percent(in: properties)
        let builtIn = PeripheralBatterySupport.isBuiltIn(properties)
        guard PeripheralBatterySupport.shouldInclude(name: name, isBuiltIn: builtIn, percent: percent),
              let name,
              let percent else {
            return nil
        }
        let primaryUsagePage = PeripheralBatterySupport.int(from: properties["PrimaryUsagePage"])
            ?? PeripheralBatterySupport.int(from: properties["DeviceUsagePage"])
        let primaryUsage = PeripheralBatterySupport.int(from: properties["PrimaryUsage"])
            ?? PeripheralBatterySupport.int(from: properties["DeviceUsage"])
        let pairs = PeripheralBatterySupport.usagePairs(from: properties["DeviceUsagePairs"])
        let kind = PeripheralBatterySupport.kind(product: name,
                                                 primaryUsagePage: primaryUsagePage,
                                                 primaryUsage: primaryUsage,
                                                 usagePairs: pairs)
        return PeripheralBatteryDevice(id: deviceID(from: properties, service: service, fallbackName: name),
                                       name: name,
                                       percent: percent,
                                       kind: kind)
    }

    private static func deviceID(from properties: [String: Any],
                                 service: io_object_t,
                                 fallbackName: String) -> String {
        for key in ["SerialNumber", "DeviceAddress", "LocationID", "ProductID", "VendorID"] {
            if let value = PeripheralBatterySupport.string(from: properties[key]) {
                return "\(key):\(value)"
            }
            if let value = PeripheralBatterySupport.int(from: properties[key]) {
                return "\(key):\(value)"
            }
        }
        var entryID: UInt64 = 0
        if IORegistryEntryGetRegistryEntryID(service, &entryID) == KERN_SUCCESS, entryID != 0 {
            return "registry:\(entryID)"
        }
        return "name:\(fallbackName.lowercased())"
    }

    private static func uniqueDevices(from devices: [PeripheralBatteryDevice]) -> [PeripheralBatteryDevice] {
        let latest = Dictionary(devices.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var seen: [PeripheralBatteryKind: Set<String>] = [:]
        return PeripheralBatterySupport.sorted(Array(latest.values)).filter { device in
            seen[device.kind, default: []].insert(device.name.lowercased()).inserted
        }
    }
}

private final class BluetoothBatteryRead: NSObject, PeripheralBluetoothReading, CBCentralManagerDelegate, CBPeripheralDelegate {
    private static let batteryService = CBUUID(string: "180F")
    private static let batteryLevel = CBUUID(string: "2A19")

    private let queue: DispatchQueue
    private let completion: ([BluetoothBatteryReading]) -> Void
    private let cancellation: BoundedProcessCancellation
    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var pending = Set<UUID>()
    private var readings: [BluetoothBatteryReading] = []
    private var didRetrieve = false
    private var finished = false
    private var timeout: DispatchWorkItem?

    init(queue: DispatchQueue, cancellation: BoundedProcessCancellation,
         completion: @escaping ([BluetoothBatteryReading]) -> Void) {
        self.queue = queue
        self.cancellation = cancellation
        self.completion = completion
    }

    func start() {
        guard !finished, !cancellation.isCancelled else { return }
        central = CBCentralManager(delegate: self,
                                   queue: queue,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
        let timeout = DispatchWorkItem { [weak self] in self?.finish() }
        self.timeout = timeout
        queue.asyncAfter(deadline: .now() + 5, execute: timeout)
    }

    func cancel() { cancellation.cancel(); finish() }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard !finished, !cancellation.isCancelled else { return }
        switch central.state {
        case .unknown, .resetting:
            return
        case .poweredOn:
            break
        default:
            finish()
            return
        }

        // A reset may deliver another poweredOn while connections are pending.
        guard !didRetrieve else { return }
        didRetrieve = true
        let devices = central.retrieveConnectedPeripherals(withServices: [Self.batteryService])
        guard !devices.isEmpty else { finish(); return }
        for device in devices {
            guard !cancellation.isCancelled else { finish(); return }
            let id = device.identifier
            peripherals[id] = device
            pending.insert(id)
            device.delegate = self
            central.connect(device)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard !finished, !cancellation.isCancelled, pending.contains(peripheral.identifier) else { return }
        peripheral.discoverServices([Self.batteryService])
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        complete(peripheral)
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        complete(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard !finished, !cancellation.isCancelled else { return }
        guard error == nil,
              let service = peripheral.services?.first(where: { $0.uuid == Self.batteryService }) else {
            complete(peripheral)
            return
        }
        peripheral.discoverCharacteristics([Self.batteryLevel], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard !finished, !cancellation.isCancelled else { return }
        guard error == nil,
              let characteristic = service.characteristics?.first(where: { $0.uuid == Self.batteryLevel }) else {
            complete(peripheral)
            return
        }
        peripheral.readValue(for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard !finished, !cancellation.isCancelled else { return }
        defer { complete(peripheral) }
        guard error == nil,
              characteristic.uuid == Self.batteryLevel,
              let data = characteristic.value,
              data.count == 1,
              let name = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return
        }
        let percent = Int(data[data.startIndex])
        guard percent <= 100 else { return }
        readings.append(BluetoothBatteryReading(id: peripheral.identifier.uuidString,
                                                name: name,
                                                percent: percent))
    }

    private func complete(_ peripheral: CBPeripheral) {
        guard pending.remove(peripheral.identifier) != nil else { return }
        central?.cancelPeripheralConnection(peripheral)
        peripherals[peripheral.identifier] = nil
        if pending.isEmpty {
            finish()
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        timeout?.cancel()
        timeout = nil
        for peripheral in peripherals.values {
            peripheral.delegate = nil
            central?.cancelPeripheralConnection(peripheral)
        }
        peripherals.removeAll()
        pending.removeAll()
        central?.delegate = nil
        central = nil
        if !cancellation.isCancelled { completion(readings) }
    }
}
