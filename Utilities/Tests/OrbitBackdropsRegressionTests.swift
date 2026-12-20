// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

enum OrbitBackdropsRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Tool = ScreenshotSupport.Tool
        let raw = "crop=option:123,text=option:123,arrow=option:123,arrow=control:124,arrow=bad,image=control:124"
        let assignments = Tool.bindings(from: raw)
        suite.expect(Tool.bindingsStorage(assignments) == "arrow=control:124,crop=option:123",
                     "a reassignment frees the old key for the first remaining rail owner")
        let key = GlobalShortcut(keyCode: 123, modifiers: .option)
        suite.expect(Tool.shortcutTool(keyCode: key.keyCode, modifiers: key.modifiers, number: 2,
                                       orderRaw: nil, bindingsRaw: raw, enabled: true) == .crop,
                     "a primary modifier routes the binding even when the event supplies a digit")
        var checks = [String]()
        func conflict(excluding tool: Tool) -> Tool.BindingRejection? {
            Tool.bindingRejection(for: key, excluding: tool, bindingsRaw: raw,
                roleConflict: { _ in checks.append("role"); return nil },
                windowLayoutConflict: { _ in checks.append("layout"); return "Left" },
                systemConflict: { _ in checks.append("system"); return true })
        }
        suite.expect(conflict(excluding: .text) == .tool(.crop) && checks.isEmpty,
                     "a competing local tool avoids all external shortcut queries")
        suite.expect(conflict(excluding: .crop) == .windowLayout("Left") && checks == ["role", "layout"],
                     "the owner's own key checks roles then layouts and stops before the system query")
    }
}
