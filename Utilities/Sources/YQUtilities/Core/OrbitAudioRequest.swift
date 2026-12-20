import Foundation

enum OrbitAudioRequest {
    static func acceptsDiscover(_ url: URL) -> Bool {
        url.absoluteString == "yqutilities://discover"
    }

    static func acceptsTools(_ url: URL) -> Bool {
        url.scheme == "yqutilities" && url.host == "tools"
            && (url.path.isEmpty || url.path == "/") && url.user == nil
            && url.password == nil && url.port == nil && url.query == nil && url.fragment == nil
    }
    static func accepts(_ url: URL) -> Bool {
        url.scheme == "yqutilities" && url.host == "audio"
            && (url.path.isEmpty || url.path == "/") && url.user == nil
            && url.password == nil && url.port == nil && url.query == nil && url.fragment == nil
    }
}
