import Foundation

enum OrbitAudioRequestTests {
    static func run(_ suite: TestSuite) {
        for address in ["yqutilities://audio", "yqutilities://audio/"] {
            suite.expect(OrbitAudioRequest.accepts(URL(string: address)!), "valid audio workspace URL")
        }
        for address in ["yqutilities://tools","yqutilities://tools/"] {
            suite.expect(OrbitAudioRequest.acceptsTools(URL(string: address)!),"valid tools workspace URL")
        }
        for address in ["yqutilities://tools?enable=all","yqutilities://user@tools","yqutilities://tools:42","yqutilities://tools/settings"] {
            suite.expect(!OrbitAudioRequest.acceptsTools(URL(string: address)!),"tools route rejects extra authority or commands")
        }
        for address in ["https://audio", "yqutilities://other", "yqutilities://audio.example.com",
                        "yqutilities://audio/settings", "yqutilities://audio?enable=all",
                        "yqutilities://audio#enable", "yqutilities://user@audio", "yqutilities://audio:42",
                        "yqutilities-new-file://audio", "file:///audio"] {
            suite.expect(!OrbitAudioRequest.accepts(URL(string: address)!), "reject unexpected route: " + address)
        }
    }
}
