// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

// Exercise the window controller's two entry points without a window or a display clock.
enum CommandBarView { static let fieldHeight: CGFloat = 50 }
enum NotchMascotLook { case test }
enum NotchMascotMood { case surprised, idle }
enum NotchService {
    static let shared = Fixture()
    struct Fixture {
        func setMascotInBar(_ active: Bool, homecoming: NotchMascotMood? = nil) {}
        func commandBarDropSource() -> CGRect? { nil }
    }
}

final class CommandBarDroplet {
    // insert controller
    static var reducesMotion = false
    var generation = 0, falling = false
    var island: CGRect?, areaShown: CGRect?
    var fall: (CommandBarDropletMotion, CGFloat, CGFloat, CFTimeInterval)?
    var reveal: ((TimeInterval) -> Void)?
    var playback = [CommandBarDropletMotion]()
    var panel: Panel?
    struct Panel { func orderOut(_ sender: Any?) {} }
    struct Mascot { func turn(to: NotchMascotMood, at: CFTimeInterval) {} }
    let mascot = Mascot()
    struct Stage { func add(_ animation: CABasicAnimation, forKey: String) {} }
    let stage = Stage()
    enum CATransaction {
        static var completion: (() -> Void)?
        static func begin() {}
        static func setCompletionBlock(_ body: @escaping () -> Void) { completion = body }
        static func commit() { completion?(); completion = nil }
    }
    func cancel() { generation += 1; falling = false }
    func rewind(homecoming: NotchMascotMood) -> Bool { fatalError("unexpected rewind") }
    func prepare(in area: CGRect, look: NotchMascotLook, mood: NotchMascotMood) { areaShown = area }
    func play(_ motion: CommandBarDropletMotion, edge: CGFloat, centerX: CGFloat, begin: CFTimeInterval,
              completion: (() -> Void)?) {
        playback.append(motion)
        completion?()
    }
    func fadeOut(_ generation: Int) {}
    func CACurrentMediaTime() -> CFTimeInterval { 1 }

    static func check(_ suite: TestSuite) {
        let island = CGRect(x: -500, y: 800, width: 120, height: 30)
        let controller = CommandBarDroplet()
        var reveals = [TimeInterval]()
        for height: CGFloat in [50, 220] {
            let bar = CGRect(x: -760, y: 740 - height, width: 560, height: height)
            controller.drop(from: island, into: bar, look: .test) { reveals.append($0) }
            let start = controller.areaShown
            let landed = controller.playback.last?.frames.last
            suite.expect(start == CGRect(x: -788, y: 662, width: 616, height: 144)
                         && landed?.bead == CGRect(x: 28, y: 66, width: 560, height: 50)
                         && landed?.mascot == CGPoint(x: 55, y: 91)
                         && controller.fall?.2 == 348, "opening over an offset display targets only the input field")
            controller.retract(from: bar, look: .test, mood: .idle)
            let returning = controller.playback.last?.frames.first
            suite.expect(controller.areaShown?.minY == bar.minY - 28 && controller.areaShown?.maxY == start?.maxY
                         && returning?.bead == CGRect(x: 28, y: 66, width: 560, height: height)
                         && returning?.mascot == landed?.mascot, "return keeps the same anchor with bar height \(height)")
        }
        reducesMotion = true
        controller.drop(from: island, into: .zero, look: .test) { reveals.append($0) }
        controller.retract(from: .zero, look: .test, mood: .idle)
        suite.expect(reveals == [0, 0, 0] && controller.playback.count == 4,
                     "each opening hands off once and reduced motion skips both animations")
    }
}
