import ApplicationServices
import Foundation

// The only real AX object is an inert handle to this test process. No messages are sent.
enum WindowFixture {
    static let handle = ApplicationServices.AXUIElementCreateApplication(getpid())
    static var trusted = true
    enum Resize {
        case accept, refuse, ignore, minimumWidth, unreadable, lostReadback
        case screenEdge, refuseRetry
    }
    static var resize = Resize.accept
    static var positionWrites = 0
    static var sizeWrites = 0
    static var origin = CGPoint.zero
    static var size = CGSize.zero
    static var reads = 0
    static var writes = 0

    static func AXIsProcessTrusted() -> Bool { trusted }
    static func AXUIElementCreateApplication(_ pid: pid_t) -> AXUIElement { handle }
    static func AXUIElementSetMessagingTimeout(_ owner: AXUIElement, _ timeout: Float) {}

    static func AXUIElementCopyAttributeValue(
        _ owner: AXUIElement, _ key: CFString, _ result: inout CFTypeRef?
    ) -> AXError {
        reads += 1
        if key == kAXFocusedWindowAttribute as CFString {
            result = handle
        } else if key == kAXSizeAttribute as CFString {
            if resize == .unreadable || (resize == .lostReadback && sizeWrites == 1) {
                return .attributeUnsupported
            }
            result = AXValueCreate(.cgSize, &size)
        } else if key == kAXPositionAttribute as CFString {
            result = AXValueCreate(.cgPoint, &origin)
        } else {
            return .attributeUnsupported
        }
        return .success
    }

    static func AXUIElementSetAttributeValue(
        _ window: AXUIElement, _ key: CFString, _ value: AXValue
    ) -> AXError {
        writes += 1
        if key == kAXSizeAttribute as CFString {
            sizeWrites += 1
            if resize == .refuse || (resize == .refuseRetry && sizeWrites == 2) {
                return .attributeUnsupported
            }
            if resize == .ignore { return .success }
            precondition(AXValueGetValue(value, .cgSize, &size))
            if resize == .minimumWidth { size.width = max(size.width, 800) }
            if resize == .screenEdge || resize == .refuseRetry {
                // AppKit clips at the current origin and can reserve one point at the Dock.
                size.width = min(size.width, 1440 - origin.x)
                size.height = min(size.height, 860 - origin.y - 1)
            }
        } else {
            precondition(key == kAXPositionAttribute as CFString)
            positionWrites += 1
            precondition(AXValueGetValue(value, .cgPoint, &origin))
        }
        return .success
    }
}

struct NSWorkspace {
    static let shared = Self()
    var frontmostApplication: Self? { self }
    let processIdentifier: pid_t = -1
}

struct NSScreen {
    static let screens = [Self()]
    let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let visibleFrame = CGRect(x: 0, y: 40, width: 1440, height: 830)
}

extension NotchGeometry {
    init(screen: NSScreen) {
        self.init(frame: screen.frame, left: nil, right: nil, inset: 0, menuHeight: 30)
    }
}

struct NSEvent {
    enum Kind { case leftMouseDown, leftMouseUp }
    let type: Kind
    static var mouseLocation = CGPoint.zero
}

@MainActor final class DragFixture {
    let screen = NSScreen.screens.first
    var app: DragFixture { self }
    var prefs: DragFixture { self }
    var notch: DragFixture { self }
    var frame: CGRect { NotchGeometry(screen: screen!).frame(expanded: false) }
    var movedWindow: (AXUIElement, CGPoint)?
    var enabled = false
    var feedback: String?
    func bool(forKey key: String) -> Bool {
        precondition(key == "tileDrag")
        return enabled
    }
    func show(_ icon: String, _ text: String) { feedback = text }

    func drop(x: CGFloat, y: CGFloat = 885, distance: CGFloat = 50) {
        feedback = nil
        handle(NSEvent(type: .leftMouseDown))
        WindowFixture.origin.x += distance
        NSEvent.mouseLocation = CGPoint(x: x, y: y)
        handle(NSEvent(type: .leftMouseUp))
        precondition(movedWindow == nil)
    }
}

@main enum DiscoverTilingTests {
    @MainActor static func main() {
        typealias AX = WindowFixture
        let entry = DiscoverBuiltIn.tiling
        precondition(entry.id == "tiling" && entry.title == "Tile windows")
        precondition(entry.symbol == "rectangle.split.2x1" && entry.alternative == "Magnet")
        precondition(entry.summary == "Move a window left, right or full width.")
        precondition(entry.details == "Choose Left, Fill or Right, or drop a window at the notch. Requires Accessibility. Some apps limit resizing.")
        precondition(entry.enableHint == "Enable adds the shortcut. Allow Accessibility for Orbit in System Settings before moving a window.")
        precondition(entry.sourcePath == "Sources/Orbit/Desktop.swift")
        precondition(["window tiling", "snap", "drag"].allSatisfy(entry.keywords.contains))
        precondition(AX.reads == 0 && AX.writes == 0)
        print("PASS Discover content and default shortcut safety")

        let drag = DragFixture()
        let screen = NSScreen.screens.first
        drag.drop(x: 720)
        drag.enabled = true
        AX.trusted = false
        drag.drop(x: 720)
        for layout in Tiling.allCases {
            precondition(!layout.apply(Tiling.focused(), screen: screen))
        }
        precondition(AX.reads == 0 && AX.writes == 0 && drag.feedback == nil)
        print("PASS drag off and Accessibility denied, zero AX reads or writes")

        AX.trusted = true
        let window = Tiling.focused()
        precondition(window != nil)
        precondition(!Tiling.left.apply(nil, screen: screen))
        precondition(!Tiling.right.apply(window, screen: nil))
        drag.drop(x: 720, distance: 15)
        drag.drop(x: 720, y: 800)
        precondition(AX.writes == 0 && drag.feedback == nil)
        precondition(Tiling.allCases.map(\.rawValue) == ["Left", "Fill", "Right"])
        let cases: [(Tiling, CGFloat, CGFloat, CGFloat)] = [
            (.left, 640, 0, 720), (.fill, 720, 0, 1440), (.right, 800, 720, 720)
        ]
        for (layout, dropX, x, width) in cases {
            let expected = CGRect(x: x, y: 30, width: width, height: 830)
            precondition(layout.apply(window, screen: screen))
            precondition(CGRect(origin: AX.origin, size: AX.size) == expected)
            drag.drop(x: dropX)
            precondition(drag.feedback == layout.rawValue)
            precondition(CGRect(origin: AX.origin, size: AX.size) == expected)
        }
        let secondary = CGRect(x: -1401, y: 200, width: 1401, height: 750)
        precondition(Tiling.right.frame(secondary, top: 1000) == CGRect(x: -700, y: 50, width: 700, height: 750))
        print("PASS Left, Fill, Right via buttons and notch drops, secondary display and rejected drops")

        let original = CGRect(x: 155, y: 115, width: 920, height: 600)
        for response in [AX.Resize.refuse, .ignore, .minimumWidth, .unreadable, .lostReadback] {
            AX.resize = response
            for (layout, dropX, _, _) in cases {
                // Fill satisfies this fixture's 800-point minimum.
                if response == .minimumWidth && layout == .fill { continue }
                AX.origin = original.origin
                AX.size = original.size
                AX.positionWrites = 0
                AX.sizeWrites = 0
                let applied = layout.apply(window, screen: screen)
                guard !applied, AX.positionWrites == 0, AX.origin == original.origin,
                      AX.size == original.size else {
                    print("FAIL \(layout) \(response) at \(AX.origin), size \(AX.size), position writes \(AX.positionWrites)")
                    exit(1)
                }

                // The user's drag changes the origin. Orbit must leave it at the release point.
                AX.sizeWrites = 0
                drag.drop(x: dropX, distance: 55)
                precondition(AX.positionWrites == 0 && AX.origin == CGPoint(x: 210, y: 115))
                precondition(AX.size == original.size && drag.feedback == nil)
            }
            print("PASS \(response) via buttons and drops, zero position writes and no success feedback")
        }

        // Even if the dimensions already match, an explicit refusal must stop the move.
        AX.resize = .refuse
        AX.size = CGSize(width: 720, height: 830)
        precondition(!Tiling.right.apply(window, screen: screen) && AX.positionWrites == 0)
        print("PASS explicit refusal with dimensions already matching")

        AX.resize = .minimumWidth
        precondition(Tiling.fill.apply(window, screen: screen))
        precondition(CGRect(origin: AX.origin, size: AX.size) == CGRect(x: 0, y: 30, width: 1440, height: 830))
        print("PASS constrained window accepts compatible Fill after rejected layouts")

        for (layout, dropX, x, width) in cases {
            let expected = CGRect(x: x, y: 30, width: width, height: 829)
            AX.resize = .screenEdge
            AX.origin = original.origin
            AX.size = original.size
            AX.sizeWrites = 0
            precondition(layout.apply(window, screen: screen))
            precondition(AX.sizeWrites == 2 && CGRect(origin: AX.origin, size: AX.size) == expected)
            AX.origin = original.origin
            AX.size = original.size
            drag.drop(x: dropX, distance: 55)
            precondition(drag.feedback == layout.rawValue && CGRect(origin: AX.origin, size: AX.size) == expected)

            AX.resize = .refuseRetry
            AX.origin = original.origin
            AX.size = original.size
            AX.sizeWrites = 0
            precondition(!layout.apply(window, screen: screen))
            precondition(AX.sizeWrites == 3 && CGRect(origin: AX.origin, size: AX.size) == original)

            // An unchanged window that happens to reach the screen edge isn't a partial resize.
            AX.resize = .ignore
            AX.size = CGSize(width: min(width, 1440 - AX.origin.x), height: 859 - AX.origin.y)
            AX.positionWrites = 0
            precondition(!layout.apply(window, screen: screen) && AX.positionWrites == 0)
        }
        print("PASS screen-edge clipping, failed retry rollback and unchanged edge windows")
    }
}
