import CoreAudio
import Foundation

enum OrbitAudioGroupTests {
    static func run(_ suite: TestSuite) {
        let a = OrbitAudioGroupMember(uid: "speakers", level: 0.5)
        suite.expect(OrbitAudioGroup(name: "Desk", members: [a]).isValid, "valid named group")
        suite.expect(!OrbitAudioGroup(name: " ", members: [a]).isValid, "empty name rejected")
        suite.expect(!OrbitAudioGroup(name: "Desk", members: [a, a]).isValid, "duplicate destination rejected")
        suite.expect(!OrbitAudioGroupMember(uid: "device", level: .nan).isValid, "nonfinite gain rejected")
        suite.expect(!OrbitAudioGroupMember(uid: "device", level: 1.1).isValid, "excess gain rejected")
        let group = OrbitAudioGroup(name: "Desk", members: [a])
        suite.expect(!OrbitAudioGroup(name: "Nested", members: [.init(uid: group.uid)]).isValid, "group nesting rejected")
        let route = OrbitAudioGroupRoute(uid: group.uid, destinations: [
            .init(uid: "a", channels: 2, gain: 1), .init(uid: "b", channels: 2, gain: 0.5)])
        var source: [Float] = [0.2, -0.4, 0.6, -0.8]
        var target = [Float](repeating: 99, count: 12)
        source.withUnsafeMutableBytes { input in
            target.withUnsafeMutableBytes { output in
                let buffer = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(input.count), mData: input.baseAddress)
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 4, mDataByteSize: UInt32(output.count), mData: output.baseAddress))
                let frames = withUnsafeMutablePointer(to: &list) { OrbitAudioGroupRender.render(source: buffer, into: UnsafeMutableAudioBufferListPointer($0), route: route) }
                suite.expect(frames == 2, "only complete source frames rendered")
            }
        }
        let expected: [Float] = [0.2,-0.4,0.1,-0.2,0.6,-0.8,0.3,-0.4,0,0,0,0]
        suite.expect(zip(target, expected).allSatisfy { abs($0 - $1) < 0.00001 }, "stereo duplicated with independent destination gains and silent tail")
        var mono = [Float](repeating: 99, count: 2)
        let monoRoute = OrbitAudioGroupRoute(uid: group.uid, destinations: [.init(uid: "mono", channels: 1, gain: 1)])
        source.withUnsafeMutableBytes { input in mono.withUnsafeMutableBytes { output in
            let buffer = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(input.count), mData: input.baseAddress)
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(output.count), mData: output.baseAddress))
            _ = withUnsafeMutablePointer(to: &list) { OrbitAudioGroupRender.render(source: buffer, into: UnsafeMutableAudioBufferListPointer($0), route: monoRoute) }
        }}
        suite.expect(abs(mono[0] + 0.1) < 0.00001 && abs(mono[1] + 0.1) < 0.00001, "mono destinations fold both source channels without speed change")
        var planar = [Float](repeating: 99, count: 8)
        source.withUnsafeMutableBytes { input in planar.withUnsafeMutableBytes { output in
            let allocation = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<AudioBufferList>.size + 3 * MemoryLayout<AudioBuffer>.stride, alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { allocation.deallocate() }
            let list = allocation.assumingMemoryBound(to: AudioBufferList.self)
            list.pointee.mNumberBuffers = 4
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            for index in 0..<4 {
                buffers[index] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 8, mData: output.baseAddress!.advanced(by: index * 8))
            }
            let buffer = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(input.count), mData: input.baseAddress)
            _ = OrbitAudioGroupRender.render(source: buffer, into: buffers, route: route)
        }}
        let planarExpected: [Float] = [0.2,0.6,-0.4,-0.8,0.1,0.3,-0.2,-0.4]
        suite.expect(zip(planar, planarExpected).allSatisfy { abs($0 - $1) < 0.00001 }, "planar aggregate streams preserve device channel ranges")
        var mismatch = [Float](repeating: 99, count: 6)
        source.withUnsafeMutableBytes { input in mismatch.withUnsafeMutableBytes { output in
            let buffer = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(input.count), mData: input.baseAddress)
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 3, mDataByteSize: UInt32(output.count), mData: output.baseAddress))
            let frames = withUnsafeMutablePointer(to: &list) { OrbitAudioGroupRender.render(source: buffer, into: UnsafeMutableAudioBufferListPointer($0), route: route) }
            suite.expect(frames == 0, "channel layout mismatch rejects render")
        }}
        suite.expect(mismatch.allSatisfy { $0 == 0 }, "channel layout mismatch fails silent")
        suite.expect(OrbitAudioGroupMember(uid: "device", level: 0.8, muted: true).gain == 0, "mute overrides retained member level")
        let encoded = try! JSONEncoder().encode(route)
        suite.expect((try? JSONDecoder().decode(OrbitAudioGroupRoute.self, from: encoded)) == route, "worker routing descriptor round trips")
    }
}
