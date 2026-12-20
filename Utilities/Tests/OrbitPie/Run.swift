// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

let suite = TestSuite()
OrbitPieRegressionTests.run(suite)
NowPlayingOpenContract.run(suite)
let monitors = Monitors()
monitors.check(suite)
Icons.check(suite)
MainActor.assumeIsolated {
    var editor = Editor()
    editor.check(suite)
}
let navigation = MouseNavigationService()
navigation.check(suite)
Panel.check(suite)
Keyboard.check(suite)
Hover().check(suite)
for failure in suite.failures { print(failure) }
print("OrbitPie: \(suite.checks) checks, \(suite.failures.count) failures")
if !suite.failures.isEmpty { exit(1) }
