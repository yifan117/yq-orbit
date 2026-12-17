import Foundation

enum OrbitAudioControlTests {
    static func run(_ suite: TestSuite) {
        let original = OrbitAudioConfiguration(name: "Desk",outputUID: "speakers",inputUID: "microphone",soundUID: "alerts",outputVolume: 0.4,inputVolume: 0.6,soundVolume: 0.3,outputMuted: false,volumes: ["app.example":0.75],routes: ["app.example":"speakers"],arrangement: "{\"pinned\":[\"app.example\"]}",effects: Data([1,2,3]))
        suite.expect(original.valid,"a complete bounded snapshot is valid")
        let data = try! JSONEncoder().encode(original)
        suite.expect(try! JSONDecoder().decode(OrbitAudioConfiguration.self,from: data) == original,"configuration roundtrip retains device, app, favourite and effect state")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("settings.json")
        try! data.write(to: file)
        suite.expect(OrbitAudioConfiguration.read(from: file) == original, "reads a complete local configuration")
        suite.expect(OrbitAudioConfiguration.read(from: root) == nil, "rejects a directory")
        let alias = root.appendingPathComponent("linked.json")
        try! FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        suite.expect(OrbitAudioConfiguration.read(from: alias) == nil, "rejects a symbolic link")
        try! Data("{}".utf8).write(to: file)
        suite.expect(OrbitAudioConfiguration.read(from: file) == nil, "rejects missing fields")
        try! Data(count: 8_388_609).write(to: file)
        suite.expect(OrbitAudioConfiguration.read(from: file) == nil, "rejects oversized files")
        var bad = original;bad.name = "  ";suite.expect(!bad.valid,"blank configuration name rejected")
        bad = original;bad.effects = Data(count:4_194_305);suite.expect(!bad.valid,"unbounded plugin snapshot rejected")
        bad = original;bad.outputUID = String(repeating:"x",count:1025);suite.expect(!bad.valid,"unbounded hardware identity rejected")
        for volume in [Double.nan,.infinity,-0.1,2.1] {
            bad = original;bad.volumes = ["app.example":volume];suite.expect(!bad.valid,"invalid app levels rejected")
        }
        for volume in [Double.nan,.infinity,-0.1,1.1] {
            bad = original;bad.outputVolume = volume;suite.expect(!bad.valid,"invalid device levels rejected")
            bad = original;bad.soundVolume = volume;suite.expect(!bad.valid,"invalid independent sound-effects levels rejected")
        }
        var legacy = try! JSONSerialization.jsonObject(with: data) as! [String:Any];legacy.removeValue(forKey: "soundVolume")
        suite.expect(try! JSONDecoder().decode(OrbitAudioConfiguration.self,from: JSONSerialization.data(withJSONObject: legacy)).soundVolume == nil,"older configurations remain readable without sound-effects levels")
        let lease = OrbitAudioMuteLease(source:"output",deviceUID:"speaker",originalVolume:0.4,deadline: Date().addingTimeInterval(30))
        suite.expect(lease.stillOwns(volume:0,deviceUID:"speaker"),"an owned mute may restore its original level")
        suite.expect(!lease.stillOwns(volume:0.5,deviceUID:"speaker"),"manual unmute revokes ownership")
        suite.expect(!lease.stillOwns(volume:0,deviceUID:"headphones"),"device replacement revokes ownership")
        suite.expect(!lease.stillOwns(volume:nil,deviceUID:"speaker"),"unavailable source cannot be restored")
        suite.expect(!lease.stillOwns(volume:.nan,deviceUID:"speaker"),"invalid source cannot be restored")
        var key = OrbitAudioHotkey(source:"output",action:"mute",keyCode:46,modifiers:0x900)
        suite.expect(key.valid,"a modified mute shortcut is accepted")
        key.modifiers = 0;suite.expect(!key.valid,"bare keys cannot hijack typing")
        key.modifiers = 0x400;suite.expect(!key.valid,"caps lock is not accepted as a shortcut modifier")
        key.modifiers = 0x900;key.keyCode = 500;suite.expect(!key.valid,"out of range key code rejected")
        key.keyCode = 46;key.action = "execute";suite.expect(!key.valid,"arbitrary actions rejected")
        key.action = "mute";key.source = String(repeating:"x",count:1025);suite.expect(!key.valid,"unbounded source rejected")
    }
}
