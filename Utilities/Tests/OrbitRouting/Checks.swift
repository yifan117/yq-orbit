// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import CoreGraphics
import Foundation

enum VNBarcodeSymbology { case qr, microQR, aztec, dataMatrix, pdf417 }

struct VNBarcodeObservation {
    let payloadStringValue: String?
    let boundingBox: CGRect
}

final class VNDetectBarcodesRequest {
    var symbologies: [VNBarcodeSymbology] = []
    var results: [VNBarcodeObservation]?
}

struct VNImageRequestHandler {
    static var observations: [VNBarcodeObservation]?
    init(cgImage: CGImage, options: [String: Any]) { precondition(options.isEmpty) }

    func perform(_ requests: [VNDetectBarcodesRequest]) throws {
        precondition(requests.count == 1)
        precondition(requests[0].symbologies == [.qr, .microQR, .aztec, .dataMatrix, .pdf417])
        guard let observations = Self.observations else { throw CocoaError(.fileReadUnknown) }
        requests[0].results = observations
    }
}

final class Application {
    enum Policy { case regular, accessory }
    var current = Policy.regular
    var attempts = [Policy]()
    var succeeds = true
    func activationPolicy() -> Policy { current }
    func setActivationPolicy(_ next: Policy) -> Bool {
        attempts.append(next)
        if succeeds { current = next }
        return succeeds
    }
}
let NSApp = Application()

enum AXError { case success, cannotComplete }
final class AXUIElement {
    var pid: pid_t = 7
    var status = AXError.success
    var reads: [Bool?] = []
    var writes: [Bool] = []
    var timeout: Float?
}
let owner = AXUIElement()

func AXUIElementGetPid(_ window: AXUIElement, _ pid: inout pid_t) -> AXError {
    pid = window.pid
    return window.status
}

func AXUIElementCreateApplication(_ pid: pid_t) -> AXUIElement {
    precondition(pid == owner.pid)
    return owner
}

@discardableResult
func AXUIElementSetMessagingTimeout(_ app: AXUIElement, _ timeout: Float) -> AXError {
    app.timeout = timeout
    return .success
}

func AXUIElementCopyAttributeValue(_ app: AXUIElement, _ key: CFString, _ value: inout CFTypeRef?) -> AXError {
    precondition(app === owner && app.timeout == 0.35 && key as String == "AXEnhancedUserInterface")
    guard let enabled = app.reads.removeFirst() else { return .cannotComplete }
    value = enabled as NSNumber
    return .success
}

func AXUIElementSetAttributeValue(_ app: AXUIElement, _ key: CFString, _ value: CFTypeRef) -> AXError {
    precondition(app === owner && key as String == "AXEnhancedUserInterface")
    app.writes.append(value as! Bool)
    return .cannotComplete
}

// Unused by the hit tests, needed by the shared window list adapter.
enum MouseAppExceptionSupport {
    struct Window {}
    static func windows(from rows: [[String: Any]]) -> [Window] { fatalError() }
}

func fixtureWindowInfo(_ options: CGWindowListOption, _ window: CGWindowID) -> CFArray? {
    precondition(options == [.optionOnScreenOnly, .excludeDesktopElements] && window == kCGNullWindowID)
    return [getpid(), getpid() + 1, getpid() + 2].map { pid -> [String: Any] in
        [kCGWindowNumber as String: pid, kCGWindowOwnerPID as String: pid,
         kCGWindowLayer as String: 0,
         kCGWindowBounds as String: ["X": 10, "Y": 10, "Width": 100, "Height": 100]]
    } as CFArray
}

@main
enum RoutingChecks {
    static func main() {
        barcodes()
        activation()
        accessibility()
        clicks()
        print("Routing checks passed (barcodes, activation, accessibility, window hits)")
    }

    static func barcodes() {
        let image = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        func code(_ text: String?, _ x: CGFloat = 0, _ y: CGFloat = 0) -> VNBarcodeObservation {
            .init(payloadStringValue: text, boundingBox: CGRect(x: x, y: y, width: 0.25, height: 0.25))
        }
        precondition(BarcodeDetector.read(image) == nil)
        VNImageRequestHandler.observations = [code(nil), code(""), code(" ")]
        precondition(BarcodeDetector.read(image) == nil)
        let link = "https://example.invalid/a"
        VNImageRequestHandler.observations = [code(nil), code(link, 0.25, 0.5), code("")]
        let decoded = BarcodeDetector.decode(image)
        precondition(decoded.count == 1 && decoded[0].x == 0.25 && decoded[0].y == 0.625)
        precondition(BarcodeDetector.read(image) == .init(payload: link, url: URL(string: link)))
        let padded = "  " + link + "\n"
        VNImageRequestHandler.observations = [code(padded)]
        precondition(BarcodeDetector.read(image) == .init(payload: padded, url: URL(string: link)))
        VNImageRequestHandler.observations = [code(link), code(" ")]
        precondition(BarcodeDetector.read(image) == .init(payload: link, url: nil))
        VNImageRequestHandler.observations = [code("mailto:test@example.invalid")]
        precondition(BarcodeDetector.read(image) == .init(payload: "mailto:test@example.invalid", url: nil))
        VNImageRequestHandler.observations = [code("bottom"), code("right", 0.5, 0.5), code("left", 0, 0.5)]
        precondition(BarcodeDetector.read(image) == .init(payload: "left\nright\nbottom", url: nil))
    }

    static func activation() {
        typealias Policy = WindowActivationPolicy
        Policy.retain()
        Policy.release()
        precondition(NSApp.attempts.isEmpty)
        NSApp.current = .accessory
        NSApp.succeeds = false
        Policy.retain()
        NSApp.succeeds = true
        Policy.retain()
        Policy.release()
        precondition(NSApp.attempts == [.regular, .regular])
        NSApp.succeeds = false
        Policy.release()
        Policy.release()
        precondition(NSApp.attempts == [.regular, .regular, .accessory])
        NSApp.succeeds = true
        Policy.retain()
        Policy.release()
        precondition(NSApp.current == .accessory && NSApp.attempts == [.regular, .regular, .accessory, .accessory])
    }

    static func accessibility() {
        let window = AXUIElement()
        func suspend() -> EnhancedUserInterfaceSuspension? {
            EnhancedUserInterfaceSuspension.suspend(forAppOf: window)
        }
        window.status = .cannotComplete
        precondition(suspend() == nil)
        window.status = .success
        window.pid = 0
        precondition(suspend() == nil)
        window.pid = owner.pid
        owner.reads = [nil, false, true, true]
        for _ in 0..<3 { precondition(suspend() == nil) }
        precondition(owner.reads.isEmpty && owner.writes == [false])
        for readBack in [false, nil] {
            owner.writes = []
            owner.reads = [true, readBack]
            let token = suspend()
            precondition(token != nil && owner.reads.isEmpty && owner.writes == [false])
            token?.resume()
            precondition(owner.writes == [false, true])
        }
    }

    static func clicks() {
        var reads = 0
        for bad in [CGFloat.nan, .infinity, -.infinity] {
            precondition(PointerWindowSnapshot(CGPoint(x: bad, y: 0)) { reads += 1; return [] } == nil)
            precondition(PointerWindowSnapshot(CGPoint(x: 1, y: bad)) { reads += 1; return [] } == nil)
        }
        precondition(reads == 0)
        let snapshot = PointerWindowSnapshot(.zero) { reads += 1; return [] }
        precondition(snapshot?.window(allow: { _ in true }) == nil)
        precondition(snapshot?.control(.zoom, allow: { _ in true }) == nil)
        precondition(reads == 1)
        let point = CGPoint(x: 28, y: 28)
        let front = getpid() + 1
        precondition(WindowServerWindowHitTest.candidate(at: point)?.pid == front)
        precondition(WindowServerWindowHitTest.candidate(at: point, pidIsEligible: { $0 != front })?.pid == front + 1)
        precondition(WindowServerTrafficLightHitTest.candidate(at: point, button: .close)?.pid == front)
        precondition(WindowServerTrafficLightHitTest.candidate(at: point, button: .zoom) == nil)
        precondition(WindowServerTrafficLightHitTest.candidate(at: point, button: .close,
                                                              pidIsEligible: { $0 != front }) == nil)
        let edge = CGPoint(x: 110, y: 28)
        precondition(WindowServerWindowHitTest.candidate(at: edge)?.pid == front)
        precondition(WindowServerTrafficLightHitTest.candidate(at: edge, button: .zoom) == nil)
    }
}
