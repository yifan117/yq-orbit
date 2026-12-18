import AppKit
import Security

/// One normal quit request per SoundSource launch. The mixer independently
/// waits for the process to disappear before admitting playback taps.
final class SoundSourceHandoff {
    static let bundleID = "com.rogueamoeba.soundsource"
    static let preferenceKey = "mixerPreferOrbitOverSoundSource"

    struct Client {
        let pid: pid_t
        let url: URL
        let quit: () -> Bool
    }

    private var requested: Set<pid_t> = []
    private var restoreURL: URL?

    func takePriority(over clients: [Client]) {
        requested.formIntersection(clients.map(\.pid))
        for client in clients where requested.insert(client.pid).inserted {
            if client.quit() { restoreURL = client.url }
        }
    }

    func release(reopen: (URL) -> Void = SoundSourceHandoff.openInBackground) {
        requested.removeAll()
        guard let url = restoreURL else { return }
        restoreURL = nil
        reopen(url)
    }

    static func client(_ app: NSRunningApplication) -> Client? {
        guard app.bundleIdentifier?.lowercased() == bundleID, !app.isTerminated,
              app.isFinishedLaunching, let url = app.bundleURL else { return nil }
        return Client(pid: app.processIdentifier, url: url) {
            guard isSoundSource(url), !app.isTerminated else { return false }
            return app.terminate()
        }
    }

    private static func isSoundSource(_ url: URL) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "identifier \"\(bundleID)\" and anchor apple generic and certificate leaf[subject.OU] = \"7266XEXAPM\""
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let code else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), requirement) == errSecSuccess
    }

    private static func openInBackground(_ url: URL) {
        guard isSoundSource(url) else { return }
        // This can run inside applicationWillTerminate, after the last turn
        // of the main run loop. Hand launch to a process that can finish it.
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        launcher.arguments = ["-g", url.path]
        do { try launcher.run() }
        catch { NSLog("Orbit could not reopen SoundSource: %@", error.localizedDescription) }
    }
}
