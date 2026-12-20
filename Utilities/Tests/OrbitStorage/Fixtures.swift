// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20: in-memory doubles for command-line diagnostics.

import CoreGraphics
import Foundation

let flags = Set(CommandLine.arguments.dropFirst())
func enabled(_ flag: String) -> Bool { flags.contains(flag) }

enum FanControlService {
    static func restoreAndUnregisterForRemoval() -> Bool { enabled("detached") }
}
enum DefaultsKey { static let sleepDisabledFlag = "disabled" }
final class UserDefaults {
    static let standard = UserDefaults()
    var storage: [String: String] = [:]
    func bool(forKey key: String) -> Bool { key == "disabled" && enabled("sleep") }
    func set(_ value: String, forKey key: String) { storage[key] = value }
    func string(forKey key: String) -> String? { enabled("writeError") ? nil : storage[key] }
    func removeObject(forKey key: String) { storage[key] = nil }
}
enum Shell {
    static func run(_ program: String, _ args: [String]) -> (status: Int, output: String) {
        precondition(program == "/usr/bin/pmset" && args == ["-g"])
        print("probe")
        return (enabled("unreadable") ? 1 : 0, enabled("disabled") ? "yes" : "no")
    }
}
enum Sudoers {
    static func pmsetDisableSleep(_ value: Bool) -> Bool {
        precondition(!value)
        print("restore")
        return enabled("restored")
    }
}
enum SudoersSupport {
    static func sleepDisabled(inPmsetOutput output: String) -> Bool { output == "yes" }
}
enum SpacesOrderHold {
    static var hasPendingRestore: Bool { enabled("spaces") }
    static func restoreForRemoval() -> Bool { enabled("reset") }
}
struct SMAppService {
    static let mainApp = Self()
    struct Missing: Error {}
    func unregister() throws { if enabled("missing") { throw Missing() } }
}

typealias IOPMAssertionID = UInt32
typealias IOPMAssertionLevel = UInt32
let kIOPMAssertionLevelOn = 1
let kIOReturnSuccess = 0
func IOPMAssertionCreateWithName(_ kind: CFString, _ level: UInt32, _ name: CFString,
                                  _ assertion: inout UInt32) -> Int {
    assertion = 12
    return enabled("denied") ? 9 : 0
}
func IOPMAssertionRelease(_ assertion: UInt32) { precondition(assertion == 12 && !enabled("denied")) }
enum SystemInfo {
    static func memoryUsage() -> (used: UInt64, appUsed: UInt64, total: UInt64, compressed: UInt64,
                                  cached: UInt64, swapUsed: UInt64?)? {
        if enabled("absent") { return nil }
        return (enabled("zero") ? 0 : 3, 1, 10, 2, enabled("overflow") ? 11 : 10, enabled("swap") ? nil : 0)
    }
    static func batterySnapshot() -> Int? { nil }
    static func wallClockUptimeSeconds() -> Int? { enabled("clock") ? nil : 5 }
}
struct SMCClient {
    struct Key { let name: String; let dataType = "flt "; let value: Double? }
    init?() { if enabled("noSMC") { return nil } }
    func keys(where filter: (String) -> Bool) -> [Key] {
        let input: [(String, Double?)] = [("Tg01", 40), ("Te00", 25.125), ("Tp99", 1), ("Tp00", 125),
                                         ("Tp01", 46), ("TB0T", 20), ("TBxT", 10), ("Tg03", nil)]
        return input.filter { filter($0.0) && (!enabled("batteryOnly") || $0.0 == "TB0T") }
            .map { Key(name: $0.0, value: $0.1) }
    }
    func readValue(_ key: Key) -> Double? { enabled("noRead") ? nil : key.value }
}
enum TemperatureSensorSelector {
    static func currentPlatform() -> Bool { !enabled("generic") }
    static func hasCPUCoreSet(platform: Bool) -> Bool { platform }
    static func isCPUCoreKey(_ name: String, platform: Bool) -> Bool { name == "Tp01" }
}
enum SymbolicHotKeys { static func liveEntries() -> [Int]? { enabled("hotkeys") ? [] : [1] } }
struct AirPlayRouteManager { static let shared = Self(); let isAvailable = true }
enum NetworkSampler {
    static var count = 0
    static func readCounters() -> (received: UInt64, sent: UInt64)? {
        count += 1
        if enabled("offline") && count == 2 { return nil }
        return (4, count == 2 && enabled("rollback") ? 0 : 1)
    }
}
struct DiskSampler {
    static func readCounters() -> [Int] { [1] }
    func sample(now: TimeInterval) -> [Int] { [1] }
}
struct PowerSampler { let smc: SMCClient?; func sample() -> [Int] { [1] } }
enum KeepAwakeActiveIcon: String, CaseIterable { case active }
enum Defaults { static let menuBarIconGallery = ["known"] }
struct Bundle {
    static let main = Self()
    func url(forResource name: String, withExtension ext: String) -> String? { "fixture" }
}
final class NSImage {
    struct Rep { let pixelsWide = 16; let pixelsHigh = 16 }
    let representations = [Rep()]
    var size = CGSize(width: 16, height: 16)
}
enum BlackHoleGlyph {
    enum Tint { case orange }
    static let pointSize = CGSize(width: 16, height: 16)
    static let fallback = NSImage()
    static func mark(symbolName: String) -> NSImage? { fallback }
    static func activeImage(style: KeepAwakeActiveIcon, tint: Tint) -> NSImage? { enabled("icon") ? nil : fallback }
    static func customMark(named name: String) -> NSImage? { name == "known" ? fallback : nil }
}
