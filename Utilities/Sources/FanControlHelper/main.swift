// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Unify session activation and separate verification from recovery.

import Darwin
import Foundation
import os

private let log = Logger(subsystem: FanControlIdentifiers.helperID, category: "FanControl")

private final class FanControlOwnership {
    private let lockPath = "/var/run/yqutilities-fan-control.lock"
    private let markerPath = "/var/run/yqutilities-fan-control.active"
    private var lockFile: Int32 = -1

    var isHeld: Bool { lockFile >= 0 }

    private func accepts(_ info: stat) -> Bool {
        let kind = info.st_mode & S_IFMT
        let shared = info.st_mode & mode_t(0o077)
        return kind == S_IFREG && shared == 0 && info.st_nlink == 1 && info.st_uid == 0
    }

    // Transfer ownership of the descriptor only after checking the opened file.
    private func openPrivateFile(_ path: String, access: Int32) -> Int32? {
        let flags = O_NOFOLLOW | O_CLOEXEC | O_CREAT | access
        let file = Darwin.open(path, flags, mode_t(0o600))
        guard file >= 0 else { return nil }
        var info = stat()
        if fstat(file, &info) == 0 && accepts(info) { return file }
        Darwin.close(file)
        return nil
    }

    func acquire() -> Bool {
        guard !isHeld else { return true }
        guard let file = openPrivateFile(lockPath, access: O_RDWR) else { return false }
        if flock(file, LOCK_NB | LOCK_EX) != 0 {
            Darwin.close(file)
            return false
        }
        lockFile = file
        return true
    }

    func release() {
        guard isHeld else { return }
        _ = flock(lockFile, LOCK_UN)
        Darwin.close(lockFile)
        lockFile = -1
    }

    func markerExists() -> Bool {
        var info = stat()
        return lstat(markerPath, &info) == 0 && accepts(info)
    }

    func createMarker() -> Bool {
        guard isHeld, !markerExists(),
              let file = openPrivateFile(markerPath, access: O_WRONLY | O_EXCL) else { return false }
        let payload = Data("v1\n".utf8)
        let bytes = payload.withUnsafeBytes { Darwin.write(file, $0.baseAddress, $0.count) }
        let durable = fsync(file) == 0 && bytes == payload.count
        Darwin.close(file)
        if !durable { _ = unlink(markerPath) }
        return durable
    }

    func removeMarker() -> Bool {
        !markerExists() || unlink(markerPath) == 0
    }

    deinit { release() }
}

private final class FanControlController {
    private let log = Logger(subsystem: FanControlIdentifiers.helperID, category: "FanControl")
    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.fan-control.helper")
    private let ownership = FanControlOwnership()
    private var hardware: FanControlHardware?
    private var owner: UUID?
    private var unregisterSession: UUID?
    private var isCooling = false
    private var isRecovering = false
    private var endsAt: Date?
    private var endsAtUptime: TimeInterval?
    private var lastHeartbeatUptime = ProcessInfo.processInfo.systemUptime
    private var verificationFailures = 0
    private var temperatureFailures = 0
    private var lastStopReason: FanControlStopReason?
    private var coolingLevel: Int?
    private var activeConfiguration: FanControlConfiguration?
    private var connectionCount = 0
    private var pendingExit: DispatchWorkItem?
    private var timer: DispatchSourceTimer?

    init() {
        queue.async { [weak self] in self?.recoverAbandonedControlIfNeeded() }
    }

    func connectionOpened() {
        queue.async {
            self.connectionCount += 1
            self.pendingExit?.cancel()
            self.pendingExit = nil
        }
    }

    func connectionClosed(_ id: UUID) {
        queue.async { [self] in
            defer { scheduleExitIfIdle() }
            if connectionCount > 0 { connectionCount -= 1 }
            if owner == id && isCooling { _ = performRestore(reason: .appDisconnected) }
            if unregisterSession == id { unregisterSession = nil }
        }
    }

    func status(reply: @escaping (Data) -> Void) {
        queue.async {
            var response = self.statusResponse()
            response.supportsUnregisterPreparation = true
            reply(FanControlIPC.encode(response))
        }
    }

    func prepareForUnregister(session id: UUID, reply: @escaping (Data) -> Void) {
        queue.async { [self] in
            func reserve() -> FanControlResponse {
                if let holder = unregisterSession, holder != id { return .failure(.alreadyControlled) }
                guard !isCooling && !isRecovering && ownership.acquire() else { return .failure(.alreadyControlled) }
                defer { ownership.release() }
                guard !ownership.markerExists() else { return .failure(.controlFailed) }
                // The connection retains the reservation after the file lock is released.
                unregisterSession = id
                return .success(.empty)
            }
            reply(FanControlIPC.encode(reserve()))
        }
    }

    func startLegacySession(_ id: UUID, reply: @escaping (Data) -> Void) {
        queue.async {
            let response = self.applyConfiguration(
                session: id,
                configuration: .manual(level: FanControlPolicy.maximumCoolingLevel),
                duration: FanControlPolicy.coolingDuration
            )
            reply(FanControlIPC.encode(response))
        }
    }

    func apply(session id: UUID, encodedConfiguration: Data,
               reply: @escaping (Data) -> Void) {
        queue.async { [self] in
            let result = FanControlIPC.decodeConfiguration(encodedConfiguration).map {
                applyConfiguration(session: id, configuration: $0, duration: nil)
            } ?? .failure(.controlFailed, snapshot: currentSnapshot())
            reply(FanControlIPC.encode(result))
        }
    }

    func heartbeat(session id: UUID, reply: @escaping (Data) -> Void) {
        queue.async { [self] in
            let result: FanControlResponse
            switch (isCooling, owner == id) {
            case (false, _): result = statusResponse()
            case (true, false): result = .failure(.alreadyControlled, snapshot: currentSnapshot())
            case (true, true):
                lastHeartbeatUptime = ProcessInfo.processInfo.systemUptime
                result = .success(currentSnapshot())
            }
            reply(FanControlIPC.encode(result))
        }
    }

    func restore(session id: UUID? = nil, reply: @escaping (Data) -> Void) {
        queue.async { [self] in
            if let id, !(isCooling && owner == id) {
                reply(FanControlIPC.encode(.failure(isCooling ? .alreadyControlled : .controlFailed,
                                                    snapshot: currentSnapshot())))
                return
            }
            let restored = performRestore(reason: nil)
            let state = currentSnapshot()
            reply(FanControlIPC.encode(restored ? .success(state) : .failure(.controlFailed, snapshot: state)))
            scheduleExitIfIdle()
        }
    }

    func shutdown(completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            let idle = !isCooling && !isRecovering && !ownership.isHeld
            completion(idle || performRestore(reason: .appDisconnected))
        }
    }

    // MARK: - Control

    private func applyConfiguration(session id: UUID,
                                    configuration: FanControlConfiguration,
                                    duration: TimeInterval?) -> FanControlResponse {
        guard FanControlPolicy.validConfiguration(configuration) else { return .failure(.controlFailed) }
        // System mode is also the escape path for clients without a session.
        if configuration.mode == .system {
            let ok = performRestore(reason: nil)
            let state = currentSnapshot()
            return ok ? .success(state) : .failure(.controlFailed, snapshot: state)
        }
        guard unregisterSession == nil else { return .failure(.alreadyControlled) }
        if isCooling {
            return owner == id ? updateActiveConfiguration(configuration, duration: duration)
                               : .failure(.alreadyControlled, snapshot: currentSnapshot())
        }

        guard ownership.acquire() else { return .failure(.alreadyControlled) }
        if ownership.markerExists() {
            _ = performRestore(reason: .recovery)
            return .failure(.controlFailed, snapshot: currentSnapshot())
        }
        // Until the marker exists every rejection can simply drop the lock.
        var marked = false
        defer { if !marked { ownership.release() } }
        let control = FanControlHardware()
        hardware = control
        guard let control else { return .failure(.unsupportedHardware) }
        do {
            try control.validateAutomaticControl()
        } catch FanControlHardwareError.noFans {
            return .failure(.noFans)
        } catch FanControlHardwareError.alreadyControlled {
            return .failure(.alreadyControlled)
        } catch {
            return .failure(.unsupportedHardware)
        }
        marked = ownership.createMarker()
        guard marked else { return .failure(.controlFailed, retryableApply: true) }
        return updateActiveConfiguration(configuration, duration: duration, starting: id)
    }

    private func updateActiveConfiguration(_ configuration: FanControlConfiguration,
                                           duration: TimeInterval?, starting session: UUID? = nil) -> FanControlResponse {
        if hardware == nil { hardware = FanControlHardware() }
        guard let hardware, let level = requestedLevel(for: configuration, hardware: hardware) else {
            guard session != nil else { return .failure(.controlFailed, snapshot: currentSnapshot()) }
            finishFailedStart(mayHaveChangedHardware: false)
            return .failure(.controlFailed, retryableApply: true)
        }
        do {
            if session == nil {
                _ = try hardware.updateCooling(level: level)
            } else {
                _ = try hardware.startCooling(level: level)
            }
        } catch {
            if session == nil {
                _ = performRestore(reason: .hardwareChanged)
                return .failure(.controlFailed, snapshot: currentSnapshot(), localStopReason: .hardwareChanged)
            }
            let rejection: FanControlErrorCode
            switch error {
            case FanControlHardwareError.noFans: rejection = .noFans
            case FanControlHardwareError.unsupported: rejection = .unsupportedHardware
            case FanControlHardwareError.alreadyControlled: rejection = .alreadyControlled
            default:
                finishFailedStart(mayHaveChangedHardware: true)
                return .failure(.controlFailed, snapshot: currentSnapshot(),
                                localStopReason: isRecovering ? .recovery : nil, retryableApply: !isRecovering)
            }
            finishFailedStart(mayHaveChangedHardware: false)
            return .failure(rejection)
        }

        // Both initial and replacement settings start a fresh verification window.
        (activeConfiguration, coolingLevel) = (configuration, level)
        lastHeartbeatUptime = ProcessInfo.processInfo.systemUptime
        endsAtUptime = duration.map { lastHeartbeatUptime + $0 }
        endsAt = duration.map { Date().addingTimeInterval($0) }
        (temperatureFailures, verificationFailures) = (0, 0)
        lastStopReason = nil
        if let session {
            owner = session
            (isCooling, isRecovering) = (true, false)
            startWatchdog()
            log.notice("Cooling session started")
        }
        return .success(currentSnapshot(), supportsOwnedRestore: true)
    }

    private func requestedLevel(for configuration: FanControlConfiguration,
                                hardware: FanControlHardware,
                                previousLevel: Int? = nil) -> Int? {
        switch configuration.mode {
        case .system:
            return nil
        case .manual:
            return configuration.manualLevel
        case .curve:
            let sample = hardware.readTemperatures()
            return FanControlPolicy.curveCoolingLevel(
                curves: configuration.curves,
                temperatures: sample.readings,
                gpuPoweredDown: sample.gpuPoweredDown,
                previousLevel: previousLevel
            )
        }
    }

    private func finishFailedStart(mayHaveChangedHardware: Bool) {
        let safe = !mayHaveChangedHardware || hardware?.restoreAutomatic() == true
        isRecovering = !safe
        if safe {
            _ = ownership.removeMarker()
            ownership.release()
            hardware = nil
            stopWatchdogIfIdle()
        } else {
            lastStopReason = .recovery
            startWatchdog()
        }
    }

    @discardableResult
    private func performRestore(reason: FanControlStopReason?) -> Bool {
        guard ownership.isHeld || ownership.acquire() else { return false }
        if !ownership.markerExists() && !isCooling && !isRecovering {
            ownership.release()
            return true
        }
        if !isRecovering { lastStopReason = reason }
        if hardware == nil { hardware = FanControlHardware() }

        // A partial restore retires the session too. Only the watchdog may retry.
        let automatic = hardware?.restoreAutomatic() == true
        isRecovering = !automatic || !ownership.removeMarker()
        (isCooling, owner) = (false, nil)
        (activeConfiguration, coolingLevel) = (nil, nil)
        (endsAt, endsAtUptime) = (nil, nil)
        (verificationFailures, temperatureFailures) = (0, 0)
        if isRecovering {
            startWatchdog()
            log.error("Automatic fan recovery will retry: \(self.lastStopReason?.rawValue ?? "requested", privacy: .public)")
        } else {
            ownership.release()
            stopWatchdogIfIdle()
            log.notice("Automatic fan control restored: \(self.lastStopReason?.rawValue ?? "requested", privacy: .public)")
        }
        return !isRecovering
    }

    private func recoverAbandonedControlIfNeeded() {
        defer { if !isRecovering { scheduleExitIfIdle() } }
        guard ownership.acquire() else { return }
        guard ownership.markerExists() else { ownership.release(); return }
        hardware = FanControlHardware()
        performRestore(reason: .recovery)
    }

    // MARK: - Watchdog

    private func startWatchdog() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.watchdogTick() }
        self.timer = timer
        timer.resume()
    }

    private func watchdogTick() {
        switch (isRecovering, isCooling) {
        case (true, _):
            if performRestore(reason: .recovery) { scheduleExitIfIdle() }
            return
        case (false, false):
            stopWatchdogIfIdle()
            return
        case (false, true): break
        }

        func nextLevel() -> Int? {
            guard let curve = activeConfiguration, curve.mode == .curve else { return coolingLevel }
            let sample = hardware.flatMap { requestedLevel(for: curve, hardware: $0, previousLevel: coolingLevel) }
            temperatureFailures = sample == nil ? temperatureFailures + 1 : 0
            return sample ?? coolingLevel
        }
        let level = nextLevel()
        // Verify the last write before considering a different curve target.
        let verified = level != nil && hardware?.coolingIsIntact() == true
        if !verified { verificationFailures += 1 }
        if let stop = watchdogStopReason() {
            _ = performRestore(reason: stop)
            return
        }
        if temperatureFailures > 0 || (verified && level == coolingLevel) {
            if verified { verificationFailures = 0 }
            else { _ = performRestore(reason: .temperatureUnavailable) }
            return
        }
        guard let level, let hardware else { return }
        do {
            try hardware.holdCooling(level: level)
            coolingLevel = level
            if verified { verificationFailures = 0 }
            else { log.info("Manual fan control reasserted") }
        } catch FanControlHardwareError.unsafeControlState {
            log.error("Fan control write left the manual targets unverified")
            _ = performRestore(reason: .hardwareChanged)
            return
        } catch {
            // Count each tick at most once, even when verification and writing both fail.
            if verified { verificationFailures += 1 }
            log.error("Fan control write failed (\(self.verificationFailures, privacy: .public) of \(FanControlPolicy.verificationFailureLimit, privacy: .public))")
        }
        if let stop = watchdogStopReason() { _ = performRestore(reason: stop) }
    }

    private func watchdogStopReason() -> FanControlStopReason? {
        let process = ProcessInfo.processInfo
        let now = process.systemUptime
        let expired = endsAtUptime.map { now >= $0 } ?? false
        return FanControlPolicy.restoreReason(
            now: (expired ? endsAt : nil) ?? Date(), endsAt: endsAt,
            heartbeatAge: max(0, now - lastHeartbeatUptime),
            verificationFailures: verificationFailures, temperatureFailures: temperatureFailures,
            thermalState: process.thermalState
        )
    }

    private func stopWatchdogIfIdle() {
        guard !isCooling, !isRecovering else { return }
        timer?.cancel()
        timer = nil
    }

    // MARK: - Status and lifecycle

    private func statusResponse() -> FanControlResponse {
        func sessionStatus() -> FanControlResponse {
            let state = currentSnapshot()
            return isRecovering ? .failure(.controlFailed, snapshot: state) : .success(state)
        }
        if isCooling || isRecovering { return sessionStatus() }
        guard ownership.acquire() else { return .failure(.alreadyControlled) }
        if ownership.markerExists() {
            _ = performRestore(reason: .recovery)
            return sessionStatus()
        }
        ownership.release()
        if hardware == nil { hardware = FanControlHardware() }
        guard let hardware else { return .failure(.unsupportedHardware) }
        do {
            let state = try hardware.snapshot(isCooling: false, endsAt: nil, stopReason: lastStopReason,
                                              coolingLevel: nil, configuration: nil)
            return state.fans.allSatisfy { !$0.isManuallyControlled }
                ? .success(state) : .failure(.alreadyControlled, snapshot: state)
        } catch FanControlHardwareError.noFans {
            return .failure(.noFans)
        } catch FanControlHardwareError.unsupported {
            return .failure(.unsupportedHardware)
        } catch {
            return .failure(.controlFailed)
        }
    }

    private func currentSnapshot() -> FanControlSnapshot {
        (try? hardware?.snapshot(isCooling: isCooling, endsAt: endsAt,
                                 stopReason: lastStopReason,
                                 coolingLevel: coolingLevel,
                                 configuration: activeConfiguration))
            ?? FanControlSnapshot(fans: [], isCooling: isCooling,
                                  endsAt: endsAt, stopReason: lastStopReason,
                                  coolingLevel: coolingLevel,
                                  configuration: activeConfiguration,
                                  temperatures: nil)
    }

    private var idle: Bool { connectionCount == 0 && !isCooling && !isRecovering }

    private func scheduleExitIfIdle() {
        guard idle else { return }
        pendingExit?.cancel()
        let check = DispatchWorkItem { [weak self] in
            if self?.idle == true { exit(EXIT_SUCCESS) }
        }
        pendingExit = check
        queue.asyncAfter(deadline: .now() + 1, execute: check)
    }
}

private final class FanControlSession: NSObject, FanControlXPCProtocol {
    let id = UUID()
    private let controller: FanControlController

    init(controller: FanControlController) {
        self.controller = controller
    }

    func status(withReply reply: @escaping (Data) -> Void) {
        controller.status(reply: reply)
    }

    func startMaximumCooling(withReply reply: @escaping (Data) -> Void) {
        controller.startLegacySession(id, reply: reply)
    }

    func applyConfiguration(_ configuration: Data, withReply reply: @escaping (Data) -> Void) {
        controller.apply(session: id, encodedConfiguration: configuration, reply: reply)
    }

    func heartbeat(withReply reply: @escaping (Data) -> Void) {
        controller.heartbeat(session: id, reply: reply)
    }

    func restoreAutomatic(withReply reply: @escaping (Data) -> Void) {
        controller.restore(reply: reply)
    }

    func restoreOwnedControl(withReply reply: @escaping (Data) -> Void) {
        controller.restore(session: id, reply: reply)
    }

    func prepareForUnregister(withReply reply: @escaping (Data) -> Void) {
        controller.prepareForUnregister(session: id, reply: reply)
    }
}

private final class FanControlListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let controller: FanControlController

    init(controller: FanControlController) {
        self.controller = controller
    }

    func listener(_ listener: NSXPCListener,
                  shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let session = FanControlSession(controller: controller)
        connection.exportedInterface = NSXPCInterface(with: FanControlXPCProtocol.self)
        connection.exportedObject = session
        connection.invalidationHandler = { [weak controller] in
            controller?.connectionClosed(session.id)
        }
        controller.connectionOpened()
        connection.activate()
        return true
    }
}

private func runSelfTest() -> Bool {
    guard FanControlIdentifiers.helperID.hasSuffix(".fan-control"),
          FanControlPolicy.coolingDuration == 900,
          FanControlPolicy.validCoolingLevel(FanControlPolicy.defaultCoolingLevel),
          FanControlPolicy.validConfiguration(.curve([FanControlConfiguration.defaultCurve])),
          let encoded = SMCValueCodec.encode(4_800, type: "flt ", size: 4),
          SMCValueCodec.decode(encoded, type: "flt ") == 4_800 else { return false }
    print("fan-control-helper: ok")
    return true
}

if ProcessInfo.processInfo.arguments.contains("--selftest") {
    exit(runSelfTest() ? EXIT_SUCCESS : EXIT_FAILURE)
}

guard geteuid() == 0 else {
    log.error("The helper must run as root")
    exit(EXIT_FAILURE)
}

private let controller = FanControlController()
private let delegate = FanControlListenerDelegate(controller: controller)
private let listener = NSXPCListener(machServiceName: FanControlIdentifiers.helperID)
listener.setConnectionCodeSigningRequirement(FanControlIdentifiers.appCodeRequirement)
listener.delegate = delegate
listener.activate()

private func shutdownSource(for number: Int32) -> DispatchSourceSignal {
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler {
        controller.shutdown { restored in
            if restored { exit(EXIT_SUCCESS) }
        }
    }
    source.resume()
    return source
}

let termination = shutdownSource(for: SIGTERM)
let interruption = shutdownSource(for: SIGINT)

RunLoop.main.run()
