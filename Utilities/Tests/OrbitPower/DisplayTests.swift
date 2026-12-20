// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 2026-12-20. Added a synthetic display list and brightness bridge.

typealias CGDirectDisplayID = UInt32

enum CGError { case success, failure }

enum Displays {
    static var online: [UInt32] = []
    static var builtIn: [UInt32] = []
    static var status = CGError.success
    static var reads: [UInt32] = []
    static var writes: [(UInt32, Float)] = []
}

func CGGetOnlineDisplayList(_ capacity: UInt32, _ ids: UnsafeMutablePointer<UInt32>?,
                            _ count: UnsafeMutablePointer<UInt32>) -> CGError {
    let visible = Displays.online.prefix(Int(capacity))
    count.pointee = UInt32(visible.count)
    for (index, id) in visible.enumerated() { ids?[index] = id }
    return Displays.status
}

func CGDisplayIsBuiltin(_ id: UInt32) -> UInt32 {
    Displays.builtIn.contains(id) ? 1 : 0
}

enum BrightnessBridge {
    static var getBrightness: ((UInt32, UnsafeMutablePointer<Float>) -> Int32)?
    static var setBrightness: ((UInt32, Float) -> Int32)?
}

@main
enum DisplayTests {
    static func main() {
        precondition(LidDisplayDimmer.builtInDisplayID() == nil)
        Displays.online = [12, 13, 14]
        Displays.builtIn = [14, 13]
        precondition(LidDisplayDimmer.builtInDisplayID() == 13)
        precondition(LidDisplayDimmer.currentBrightness() == nil)
        precondition(!LidDisplayDimmer.setBrightness(0))

        var status: Int32 = 0
        var level: Float = 0
        BrightnessBridge.getBrightness = { id, output in
            Displays.reads.append(id)
            output.pointee = level
            return status
        }
        BrightnessBridge.setBrightness = { id, value in
            Displays.writes.append((id, value))
            return status
        }
        precondition(LidDisplayDimmer.currentBrightness() == 0)
        level = 0.7
        Displays.online = [12, 14]
        precondition(LidDisplayDimmer.currentBrightness() == Double(level))
        precondition(LidDisplayDimmer.setBrightness(0.7))
        status = -1
        precondition(LidDisplayDimmer.currentBrightness() == nil)
        precondition(!LidDisplayDimmer.setBrightness(0))

        status = 0
        Displays.status = .failure
        precondition(LidDisplayDimmer.currentBrightness() == nil)
        precondition(!LidDisplayDimmer.setBrightness(0))
        Displays.status = .success
        Displays.online = [12]
        precondition(LidDisplayDimmer.currentBrightness() == nil)
        precondition(!LidDisplayDimmer.setBrightness(0))
        precondition(Displays.reads == [13, 14, 14])
        precondition(Displays.writes.count == 2)
        precondition(Displays.writes[0] == (14, Float(0.7)))
        precondition(Displays.writes[1] == (14, 0))

        Displays.online = Array(1...17)
        Displays.builtIn = [17]
        precondition(LidDisplayDimmer.builtInDisplayID() == nil)
        Displays.builtIn.append(16)
        precondition(LidDisplayDimmer.builtInDisplayID() == 16)
        print("Lid display tests passed")
    }
}
