import CoreGraphics
import Foundation

/// A keyboard-event boundary, not an audio callback. The short lock protects
/// only a cached UID/closure and three held keys; no HAL or pipe IO occurs here.
final class OrbitSoftwareVolumeKeys {
    static let shared = OrbitSoftwareVolumeKeys()
    static let preferenceKey = "orbit.audio.softwareVolumeKeys"
    enum Action: Equatable { case up, down, mute }
    typealias Receiver = (String,Action,Double) -> Void
    private let lock = NSLock()
    private var uid: String?
    private var receive: Receiver?
    private var held: [Int:String] = [:]
    func configure(uid: String?,receive: Receiver?) {
        lock.lock();defer { lock.unlock() }
        self.uid = uid.flatMap { !$0.isEmpty && $0.count <= 1024 ? $0 : nil }
        self.receive = receive
    }
    func handle(data1: Int,subtype: Int,flags: CGEventFlags,fine: Bool = false) -> Bool {
        guard subtype == 8 else { return false }
        let code = (data1 >> 16) & 0xffff,state = (data1 >> 8) & 0xff
        let action: Action
        switch code { case 0:action = .up;case 1:action = .down;case 7:action = .mute;default:return false }
        lock.lock()
        if state == 0x0b { let owned = held.removeValue(forKey: code) != nil;lock.unlock();return owned }
        guard state == 0x0a,flags.isDisjoint(with: [.maskCommand,.maskControl]),let uid,let receive else { lock.unlock();return false }
        let repeated = data1 & 1 != 0
        if repeated {
            guard let owner = held[code] else { lock.unlock();return false }
            if owner != uid || action == .mute { lock.unlock();return true }
        } else { held[code] = uid }
        let step = fine || (flags.contains(.maskAlternate) && flags.contains(.maskShift)) ? 1.0/64 : 1.0/16
        lock.unlock()
        receive(uid,action,step)
        return true
    }
}
