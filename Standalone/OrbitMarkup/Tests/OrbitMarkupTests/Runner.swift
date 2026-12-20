// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String, _ line: Int) { description = "line \(line) — \(message)" }
}
func unwrap<T>(_ value: T?, line: Int = #line) throws -> T {
    guard let value else { throw Failure("Missing value", line) }
    return value
}
func equal<T: Equatable>(_ got: T, _ expected: T, _ context: String = "", line: Int = #line) throws {
    if got != expected { throw Failure("\(context) got \(got), expected \(expected)", line) }
}
func check(_ value: Bool, _ context: String = "", line: Int = #line) throws {
    if !value { throw Failure("Expected true \(context)", line) }
}
func reject(_ value: Bool, line: Int = #line) throws { try check(!value, line: line) }
func larger<T: Comparable>(_ lhs: T, _ rhs: T, line: Int = #line) throws {
    try check(lhs > rhs, line: line)
}
func present<T>(_ value: T?, line: Int = #line) throws { try check(value != nil, line: line) }
func absent<T>(_ value: T?, line: Int = #line) throws { try check(value == nil, line: line) }
func mustFail<T>(_ operation: @autoclosure () throws -> T, line: Int = #line) throws {
    do { _ = try operation() } catch { return }
    throw Failure("Expected an error", line)
}

@main
enum Runner {
    @MainActor static func main() {
        let tests = ExportTests()
        let cases: [(String, () throws -> Void)] = [
            ("Exif orientations and 2× density", tests.testAllOrientationsAndRetinaDimensions),
            ("flattening, opacity and metadata", tests.testRedactionEliminatesHiddenContentAndMetadata),
            ("transparency and drawing", tests.testPNGAlphaAndMarkGeometry),
            ("cancellation, invalid input and collisions", tests.testCancellationCollisionAndUnreadableInput),
            ("editing and undo", tests.testDragResizeClampHistory),
            ("concurrent saves preserve first copy", tests.testConcurrentCopies),
            ("JPEG, multi-frame and size rejection", tests.testLossyInputAndBadFrames),
            ("native board events at 25%, 100% and 250%", tests.testBoardAtMultipleScales),
            ("fresh export name per folder", tests.testFreshExportName),
            ("workspace accessibility labels", tests.testWorkspaceLabels),
        ]
        var failures = 0
        for (name, run) in cases {
            do {
                try tests.setUpWithError()
                defer { try? tests.tearDownWithError() }
                try run()
                print("PASS", name)
            } catch {
                print("FAIL", name, error)
                failures += 1
            }
        }
        if failures > 0 { exit(1) }
    }
}
