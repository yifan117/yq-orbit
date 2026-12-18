// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

if CommandLine.arguments.contains("--orbit-global-audio-worker") {
    guard OrbitAudioWorkerTrust.acceptsParent(.system) else { exit(77) }
    if #available(macOS 14.4, *) { exit(OrbitSystemAudioWorker.run()) }
    exit(1)
}


// Select backup mode before cleanup and diagnostic arguments can act. Invalid
// backup commands must leave files, input mappings and recovery journals alone.
if let command = SettingsBackupSupport.command(in: CommandLine.arguments) {
    SettingsBackup.runCommandAndExit(command)
}

if CommandLine.arguments.contains("--orbit-catalog") {
    let strings = Strings.enUS
    let hub = FeatureStrings.hub(.enUS)
    let rows = AppFeature.selectable.map { feature in
        ["id": feature.rawValue, "group": feature.group.rawValue,
         "title": feature.hubTitle(strings, hub: hub, language: .enUS),
         "alias": feature.toolCopy.alias, "detail": feature.hubDescription(hub), "symbol": feature.symbolName]
    }
    if let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]) {
        FileHandle.standardOutput.write(data)
    }
    exit(0)
}

SuperKeyMappingGuard.runIfRequestedAndExit()
AppFeature.restrictCompanionFeatures(in: .standard)
Defaults.register()
// Hosted sharing needs a separately reviewed YQ service; never default to uploads.
UserDefaults.standard.register(defaults: [DefaultsKey.screenshotSharingEnabled: false, DefaultsKey.recorderSharingEnabled: false])
let configuredFeatureKeys = SettingsBackup.applyConfigFileAtLaunch()
NotchControlItem.keyboardLightIsSupported = { BrightnessService.keyboardLightIsSupported }
MouseAccelerationGuard.runIfRequestedAndExit()
MouseAccelerationService.recoverPendingAtLaunch()

if CommandLine.arguments.contains("--selftest") {
    SelfTest.runAndExit()
}
if CommandLine.arguments.contains("--sensors") {
    SensorDump.runAndExit()
}
if CommandLine.arguments.contains("--uninstall") {
    Uninstaller.runAndExit()
}

#if YQUTILITIES_DEVELOPMENT
// A probe mode on its own would otherwise launch the whole app, and TCC kills
// that from a shell whose host app lacks a Bluetooth usage description. The
// commands above come first, so `--selftest` beside a probe mode runs the
// selftest, not the probe.
if NotchPresentationProbe.isRequested(by: CommandLine.arguments) {
    NotchPresentationProbe.runAndExit()
}
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
delegate.configuredFeatureKeys = configuredFeatureKeys
app.delegate = delegate
app.run()
