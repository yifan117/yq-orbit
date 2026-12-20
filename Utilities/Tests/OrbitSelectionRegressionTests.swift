// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import Foundation

enum OrbitSelectionRegressionTests {
    static func run(_ suite: TestSuite) {
        func read<T: Decodable>(_ type: T.Type, _ json: String) -> T? {
            try? JSONDecoder().decode(type, from: Data(json.utf8))
        }

        typealias Style = ScreenshotSupport.BackdropStyle
        let legacy = #"{"kind":"solid","colors":[[2,-1,0.25]],"padding":1.5,"cornerRadius":0.2}"#
        let decoded = read(Style.self, legacy)
        suite.expect(decoded == Style(kind: .solid, colors: [[2, -1, 0.25]], padding: 1.5, cornerRadius: 0.2),
                     "Legacy backdrop decoding preserves raw values until sanitization and defaults blur")
        suite.expect(read(Style.self, #"{"kind":"none","padding":0,"cornerRadius":0,"blur":null}"#)?.blur == 0,
                     "A null blur also uses the legacy default")
        let style = Style(kind: .image, presetID: "sunset", colors: [[0, 1, 0]], imagePath: "/fixture",
                          padding: 0.75, cornerRadius: 0.4, blur: 0.6)
        suite.expect(read(Style.self, style.encoded()) == style, "Backdrop metadata survives a round trip")
        for invalid in [#"{"kind":"none","padding":0}"#, #"{"kind":"none","cornerRadius":0}"#,
                        #"{"padding":0,"cornerRadius":0}"#, #"{"kind":"none","padding":0,"cornerRadius":0,"blur":false}"#] {
            suite.expect(read(Style.self, invalid) == nil, "Backdrop rejects malformed or missing fields in \(invalid)")
        }

        let old = read(RadialMenuProfile.self, #"{"id":null,"items":null,"mouseButton":null,"trackpadTap":null}"#)
        if let old {
            suite.expect(old == RadialMenuProfile(id: old.id), "Legacy wheel inherits new profile defaults")
            suite.expect(read(RadialMenuProfile.self, "{}")?.id != old.id, "Wheels receive distinct generated IDs")
        } else {
            suite.expect(false, "Legacy wheel must decode")
        }
        let mixed = #"""
        {"id":"00000000-0000-0000-0000-000000000001","name":"Tools","color":"mint","shortcut":"saved",
         "mouseButton":"button:7","preset":"custom","trackpadTap":true,
         "items":[null,{},{"kind":"future"},{"kind":"submenu","children":[
             {"kind":"app","name":"A","children":null},null,{"kind":"unknown"},
             {"kind":"url","customIconData":"!"},{"kind":"file","children":{}},
             {"kind":"tool","payload":"shelf","symbolName":"tray","customIconData":"AQI="}]},
             {"kind":"url","id":"00000000-0000-0000-0000-000000000002"}]}
        """#
        guard let wheel = read(RadialMenuProfile.self, mixed) else {
            suite.expect(false, "Unknown actions must not discard a wheel")
            return
        }
        suite.expect(wheel.id.uuidString == "00000000-0000-0000-0000-000000000001"
                     && wheel.name == "Tools" && wheel.color == .mint && wheel.shortcut == "saved"
                     && wheel.mouseButton == "button:7" && wheel.preset == "custom" && wheel.trackpadTap,
                     "Profile decoding preserves saved triggers and metadata")
        suite.expect(wheel.items.map(\.kind) == [.submenu, .url]
                     && wheel.items.last?.id.uuidString == "00000000-0000-0000-0000-000000000002",
                     "Invalid top-level entries drop individually, preserving order and identity")
        let children = wheel.items.first?.children ?? []
        suite.expect(children.map(\.kind) == [.app, .tool] && children.first?.name == "A"
                     && children.last?.customIconData == Data([1, 2]) && children.last?.symbolName == "tray"
                     && children.last?.payload == "shelf", "Submenus recover after corrupt or unknown children")
        for invalid in [#"{"items":{}}"#, #"{"color":"future"}"#, #"{"id":"invalid"}"#, #"{"trackpadTap":1}"#] {
            suite.expect(read(RadialMenuProfile.self, invalid) == nil, "Malformed wheel must fail for \(invalid)")
        }
    }
}
