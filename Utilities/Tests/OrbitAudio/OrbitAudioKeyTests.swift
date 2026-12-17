import CoreGraphics
import Foundation

enum OrbitAudioKeyTests {
    static func run(_ suite: TestSuite) {
        let keys = OrbitSoftwareVolumeKeys()
        var calls: [(String,OrbitSoftwareVolumeKeys.Action,Double)] = []
        func event(_ code: Int,_ down: Bool = true,_ repeated: Bool = false) -> Int { code<<16 | (down ? 0x0a00 : 0x0b00) | (repeated ? 1 : 0) }
        suite.expect(!keys.handle(data1: event(0),subtype: 8,flags: []),"disabled software controls leave native keys alone")
        keys.configure(uid: "fixed-A") { calls.append(($0,$1,$2)) }
        suite.expect(keys.handle(data1: event(0),subtype: 8,flags: []),"volume-up is owned on an explicitly enabled fixed output")
        suite.expect(calls.count == 1 && calls[0].1 == .up && calls[0].2 == 1.0/16,"normal volume step is passed to control queue")
        suite.expect(keys.handle(data1: event(0,false),subtype: 8,flags: []),"matching key release is consumed")
        suite.expect(!keys.handle(data1: event(0,false),subtype: 8,flags: []),"orphan releases are not claimed")
        suite.expect(!keys.handle(data1: event(16),subtype: 8,flags: []),"media playback keys remain untouched")
        suite.expect(!keys.handle(data1: event(0),subtype: 8,flags: .maskCommand),"command combinations retain native ownership")
        suite.expect(!keys.handle(data1: event(0),subtype: 7,flags: []),"other system-event subtypes are untouched")
        suite.expect(!keys.handle(data1: event(1,true,true),subtype: 8,flags: []),"a repeat cannot start a gesture")
        suite.expect(keys.handle(data1: event(7),subtype: 8,flags: []),"mute key is owned")
        let count = calls.count
        suite.expect(keys.handle(data1: event(7,true,true),subtype: 8,flags: []) && calls.count == count,"holding mute never toggles repeatedly")
        _ = keys.handle(data1: event(7,false),subtype: 8,flags: [])
        _ = keys.handle(data1: event(1),subtype: 8,flags: [.maskAlternate,.maskShift])
        suite.expect(calls.last?.2 == 1.0/64,"Option-Shift preserves fine adjustments")
        _ = keys.handle(data1: event(1,false),subtype: 8,flags: [])
        _ = keys.handle(data1: event(0),subtype: 8,flags: [])
        keys.configure(uid: "fixed-B") { calls.append(($0,$1,$2)) }
        let before = calls.count
        suite.expect(keys.handle(data1: event(0,true,true),subtype: 8,flags: []) && calls.count == before,"a held key never changes a newly selected device")
        _ = keys.handle(data1: event(0,false),subtype: 8,flags: [])
        _ = keys.handle(data1: event(0),subtype: 8,flags: [],fine: true)
        suite.expect(calls.last?.0 == "fixed-B" && calls.last?.2 == 1.0/64,"a new gesture uses the new device and precision preference")
        keys.configure(uid: nil,receive: nil)
        suite.expect(keys.handle(data1: event(0,false),subtype: 8,flags: []),"an owned release drains safely after disabling")
        suite.expect(!keys.handle(data1: event(0),subtype: 8,flags: []),"new gestures pass through after disabling")
    }
}
