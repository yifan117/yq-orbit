import Combine
import Foundation

struct OrbitHeadphoneEntry: Identifiable {
    var id: String { path }
    let name: String
    let measurement: String
    let path: String
    var url: URL? {
        let decoded = path.removingPercentEncoding ?? path
        guard !decoded.contains(".."), !decoded.contains("\\"), !decoded.contains(":"),
              !decoded.hasPrefix("/"), let last = decoded.split(separator: "/").last else { return nil }
        var url = URL(string: "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/")!
        for component in decoded.split(separator: "/") { url.appendPathComponent(String(component)) }
        url.appendPathComponent(String(last) + " ParametricEQ.txt")
        return url
    }
}

/// Explicit downloads from the upstream MIT-licensed AutoEq library only.
/// Redirects and oversized responses are rejected before buffering them.
private final class OrbitHeadphoneDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var data = Data()
    private let maximum: Int
    private var continuation: CheckedContinuation<Data, Error>?
    private var session: URLSession?
    init(maximum: Int) { self.maximum = maximum }
    func fetch(_ url: URL) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 20; config.timeoutIntervalForResource = 40
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            self.session = session; session.dataTask(with: url).resume()
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.expectedContentLength <= maximum else { completionHandler(.cancel); return }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard chunk.count <= maximum - data.count else { dataTask.cancel(); return }; data.append(chunk)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let continuation = self.continuation; self.continuation = nil
        if let error { continuation?.resume(throwing: error) } else { continuation?.resume(returning: data) }
        session.finishTasksAndInvalidate(); self.session = nil
    }
}

@MainActor final class OrbitHeadphoneLibrary: ObservableObject {
    static let shared = OrbitHeadphoneLibrary()
    @Published private(set) var entries: [OrbitHeadphoneEntry] = []
    @Published private(set) var savedProfiles: [OrbitHeadphoneProfile] = []
    @Published private(set) var loading = false
    @Published var error: String?
    private let preferences: UserDefaults
    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        if let data = preferences.data(forKey: "orbit.audio.headphoneProfiles"),data.count <= 1_048_576,
           let profiles = try? JSONDecoder().decode([OrbitHeadphoneProfile].self,from: data) {
            var names = Set<String>()
            savedProfiles = Array(profiles.filter { Self.valid($0) && names.insert($0.name).inserted }.prefix(128))
        }
    }
    private static func valid(_ profile: OrbitHeadphoneProfile) -> Bool {
        !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && profile.name.count <= 200
            && profile.preamp.isFinite && (-36...18).contains(profile.preamp)
            && !profile.filters.isEmpty && profile.filters.count <= 32 && profile.filters.allSatisfy(\.isValid)
    }
    func save(_ profile: OrbitHeadphoneProfile) {
        guard Self.valid(profile) else { return }
        if let index = savedProfiles.firstIndex(where: { $0.name == profile.name }) { savedProfiles[index] = profile }
        else if savedProfiles.count < 128 { savedProfiles.append(profile) }
        persist()
    }
    func rename(_ old: String,to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,name.count <= 200,!savedProfiles.contains(where: { $0.name == name }),
              let index = savedProfiles.firstIndex(where: { $0.name == old }) else { return }
        savedProfiles[index].name = name;persist()
        let store = OrbitAudioEffectsStore.shared
        for (source,var settings) in store.sources where settings.headphoneName == old {
            settings.headphoneName = name;store.set(settings,for: source)
        }
    }
    func remove(_ name: String) { savedProfiles.removeAll { $0.name == name };persist() }
    private func persist() {
        if let data = try? JSONEncoder().encode(savedProfiles),data.count <= 1_048_576 { preferences.set(data,forKey: "orbit.audio.headphoneProfiles") }
    }
    func load() {
        guard !loading else { return }; loading = true; error = nil
        Task {
            defer { loading = false }
            do {
                let data = try await OrbitHeadphoneDownload(maximum: 4_194_304).fetch(URL(string: "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/INDEX.md")!)
                guard let text = String(data: data, encoding: .utf8) else { throw OrbitHeadphoneProfileError.invalid("The library is not valid text.") }
                entries = Self.parseIndex(text)
                if entries.isEmpty { throw OrbitHeadphoneProfileError.invalid("The library returned no compatible profiles.") }
            } catch { self.error = error.localizedDescription }
        }
    }
    static func parseIndex(_ text: String) -> [OrbitHeadphoneEntry] {
        let expression = try! NSRegularExpression(pattern: #"^- \[(.+)\]\(\./(.+)\) by (.+)$"#)
        return Array(text.split(separator: "\n").prefix(20000).compactMap { line in
            let line = String(line), ns = line as NSString
            guard let match = expression.firstMatch(in: line, range: NSRange(location: 0,length: ns.length)) else { return nil }
            let entry = OrbitHeadphoneEntry(name: ns.substring(with: match.range(at: 1)),
                measurement: ns.substring(with: match.range(at: 3)),path: ns.substring(with: match.range(at: 2)))
            return entry.name.count <= 200 && entry.path.count <= 2048 && entry.url != nil ? entry : nil
        })
    }
    func apply(_ entry: OrbitHeadphoneEntry, source: String) {
        guard !loading, let url = entry.url else { return }; loading = true; error = nil
        Task {
            defer { loading = false }
            do {
                let data = try await OrbitHeadphoneDownload(maximum: 1_048_576).fetch(url)
                let profile = try OrbitHeadphoneProfile.parse(data, name: String((entry.name + " · " + entry.measurement).prefix(200)))
                Self.apply(profile, source: source)
            } catch { self.error = error.localizedDescription }
        }
    }
    static func apply(_ profile: OrbitHeadphoneProfile, source: String) {
        shared.save(profile)
        let store = OrbitAudioEffectsStore.shared
        var settings = store.settings(for: source)
        settings.headphoneName = profile.name; settings.headphonePreamp = profile.preamp
        settings.headphoneFilters = profile.filters; settings.headphoneEnabled = true
        store.set(settings, for: source)
    }
}
