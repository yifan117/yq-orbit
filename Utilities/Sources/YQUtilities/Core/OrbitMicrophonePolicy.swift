import Foundation

enum OrbitMicrophoneMode: String,CaseIterable {
    case off,passive,active
    func shouldCapture(enabled: Bool,visible: Bool,authorized: Bool,otherInputRunning: Bool) -> Bool {
        enabled && visible && authorized && self != .off && (self == .active || otherInputRunning)
    }
}
