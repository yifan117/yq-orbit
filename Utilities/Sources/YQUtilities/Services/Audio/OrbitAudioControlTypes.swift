import Foundation
import Darwin

struct OrbitAudioConfiguration: Codable, Identifiable, Equatable {
    // Validate the opened file itself. A path check followed by an unrestricted
    // read could load a different file or wait indefinitely on a pipe.
    static func read(from url: URL) -> Self? {
        guard url.isFileURL else { return nil }
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        let maximum = 8_388_608
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= maximum,
              let data = try? file.read(upToCount: maximum + 1),
              data.count == info.st_size, data.count <= maximum,
              let row = try? JSONDecoder().decode(Self.self, from: data), row.valid else { return nil }
        return row
    }

    var id = UUID()
    var name: String
    var symbol = "slider.horizontal.3"
    var outputUID: String?
    var inputUID: String?
    var soundUID: String?
    var outputVolume: Double?
    var inputVolume: Double?
    var soundVolume: Double?
    var outputMuted: Bool?
    var volumes: [String: Double]
    var routes: [String: String]
    var arrangement: String
    var effects: Data?
    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 80
        && symbol.count <= 80 && [outputUID,inputUID,soundUID].allSatisfy { ($0?.count ?? 0) <= 1024 }
        && [outputVolume,inputVolume,soundVolume].allSatisfy { $0 == nil || ($0!.isFinite && (0...1).contains($0!)) }
        && volumes.count <= 512 && volumes.allSatisfy { !$0.key.isEmpty && $0.key.count <= 1024 && $0.value.isFinite && (0...2).contains($0.value) }
        && routes.count <= 512 && routes.allSatisfy { !$0.key.isEmpty && $0.key.count <= 1024 && !$0.value.isEmpty && $0.value.count <= 1024 }
        && arrangement.utf8.count <= 65536 && (effects?.count ?? 0) <= 4_194_304
    }
}

struct OrbitAudioHotkey: Codable, Identifiable, Equatable {
    var id = UUID()
    var source: String
    var action: String
    var keyCode: UInt32
    var modifiers: UInt32
    var valid: Bool {
        !source.isEmpty && source.count <= 1024 && ["up","down","mute","configuration"].contains(action)
        && keyCode <= 126 && modifiers & ~UInt32(0x1B00) == 0 && modifiers & UInt32(0x1900) != 0
    }
}

struct OrbitAudioMuteLease: Equatable {
    let source: String
    let deviceUID: String?
    let originalVolume: Double
    let deadline: Date
    func stillOwns(volume: Double?, deviceUID: String?) -> Bool {
        guard let volume, volume.isFinite else { return false }
        return self.deviceUID == deviceUID && abs(volume) < 0.0001
    }
}

struct OrbitAudioGroupMember: Codable, Equatable, Identifiable {
    var uid: String
    var level: Double = 1
    var muted = false
    var id: String { uid }
    var gain: Float { muted ? 0 : Float(level) }
    var isValid: Bool { !uid.isEmpty && uid.count <= 1024 && level.isFinite && (0...1).contains(level) }
}

struct OrbitAudioGroup: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var members: [OrbitAudioGroupMember]
    var uid: String { "com.yqsoftware.orbit.output-group." + id.uuidString.lowercased() }
    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 60
            && members.count <= 16 && members.allSatisfy(\.isValid)
            && Set(members.map(\.uid)).count == members.count
            && members.allSatisfy { !$0.uid.hasPrefix("com.yqsoftware.orbit.output-group.") }
    }
}
