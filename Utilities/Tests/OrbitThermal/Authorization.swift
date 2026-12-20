// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

final class Authorization {
    enum Failure: Error { case helperUnavailable }
    enum DefaultsKey { static let fanControlHelperVersion = "version" }
    enum UserDefaults {
        static let standard = Store()
        final class Store {
            var values: [String: String] = [:]
            func set(_ value: String, forKey key: String) { values[key] = value }
        }
    }
    enum SMAppService {
        static var visits = 0
        static func openSystemSettingsLoginItems() { visits += 1 }
    }
    struct Registration {
        var attempt: () throws -> Void
        func register() throws { try attempt() }
    }
    static let helperVersion = "new"
    static var appService = Registration { fatalError("unexpected registration") }
    var accessState = AccessState.unavailable
    var status = AccessState.unavailable
    var error: Failure?
    var isWorking = false
    var events: [String] = []
    func refreshAccessState() { accessState = status }
    func requestStatus() { precondition(!isWorking); events.append("read") }
    func startTimerIfNeeded() { precondition(!isWorking); events.append("timer") }

    static func check() {
        func verify(_ initial: AccessState, after: AccessState? = nil, fails: Bool = false,
                    read: Bool = false, approval: Bool = false, unavailable: Bool = false) {
            let client = Authorization()
            client.status = initial
            SMAppService.visits = 0
            UserDefaults.standard.values = [:]
            appService = Registration {
                precondition(client.isWorking)
                client.events.append("register")
                client.status = after!
                if fails { throw Failure.helperUnavailable }
            }
            client.authorize()
            var expected = after == nil ? [] : ["register"]
            if read { expected.append("read") }
            expected.append("timer")
            precondition(client.events == expected)
            precondition(client.accessState == (after ?? initial))
            precondition(SMAppService.visits == (approval ? 1 : 0))
            precondition(client.error == (unavailable ? .helperUnavailable : nil))
            let version = UserDefaults.standard.values[DefaultsKey.fanControlHelperVersion]
            precondition(version == (after != nil && !fails ? helperVersion : nil))
        }

        verify(.enabled, read: true)
        verify(.requiresApproval, approval: true)
        verify(.unavailable, unavailable: true)
        verify(.notRegistered, after: .enabled, read: true)
        verify(.notRegistered, after: .requiresApproval, approval: true)
        verify(.notRegistered, after: .notRegistered)
        verify(.notRegistered, after: .unavailable)
        verify(.notRegistered, after: .requiresApproval, fails: true, approval: true)
        verify(.notRegistered, after: .enabled, fails: true, unavailable: true)
        verify(.notRegistered, after: .notRegistered, fails: true, unavailable: true)
        print("Authorization passed (10 scenarios)")
    }
}
