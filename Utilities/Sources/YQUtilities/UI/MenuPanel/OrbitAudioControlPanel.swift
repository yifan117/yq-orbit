import AppKit
import SwiftUI
import Carbon.HIToolbox
import UniformTypeIdentifiers


struct OrbitAudioControlPanel: View {
    @ObservedObject private var center = OrbitAudioControlCenter.shared
    @ObservedObject private var mixer = AppVolumeMixer.shared
    @ObservedObject private var runtime = FeatureRuntime.shared
    @ObservedObject private var input = AudioInputDeviceManager.shared
    @ObservedObject private var microphone = OrbitMicrophoneMeter.shared
    @State private var name = ""
    @State private var source = "output"
    @State private var seconds = 300.0
    @State private var shortcutAction = "mute"
    @State private var keyCode = UInt32(kVK_ANSI_M)
    @State private var useCommand = true
    @State private var useOption = true
    @State private var useControl = false
    @State private var useShift = false
    @State private var renameID: UUID?
    @State private var renameText = ""
    @State private var importing = false
    @State private var error: String?
    @AppStorage(OrbitSoftwareVolumeKeys.preferenceKey) private var softwareKeys = false
    var body: some View {
        VStack(alignment: .leading,spacing: 14) {
            DisclosureGroup("Microphone meters") {
                VStack(alignment: .leading,spacing: 8) {
                    Picker("Input metering",selection: Binding(get: { microphone.mode },set: microphone.select)) {
                        Text("Off").tag(OrbitMicrophoneMode.off);Text("Passive").tag(OrbitMicrophoneMode.passive);Text("Active").tag(OrbitMicrophoneMode.active)
                    }.disabled(microphone.requesting)
                    Text(microphone.status).font(.caption).foregroundStyle(.secondary)
                    if microphone.mode != .off {
                        TimelineView(.periodic(from: .now,by: 0.1)) { _ in
                            let peak = microphone.meter.peak.value
                            HStack {
                                ProgressView(value: min(1,Double(peak)))
                                Text(peak > 0.00001 ? String(format: "%.1f dBFS", locale: MetricFormat.locale, 20*log10(peak)) : "−∞ dBFS").font(.caption.monospacedDigit())
                            }
                        }
                    }
                    Text("Passive waits for another app to use the selected microphone. Active checks levels while this workspace or its pinned input meter is displayed. Both require microphone permission and show macOS’s microphone indicator. Audio is reduced to levels locally and discarded.").font(.caption).foregroundStyle(.secondary)
                }.padding(.top,8)
            }
            DisclosureGroup("Sound-effects device levels") {
                VStack(alignment: .leading,spacing: 8) {
                    if let level = center.soundVolume {
                        HStack {
                            Slider(value: Binding(get: { center.soundVolume ?? level },set: { value in perform { try center.setVolume(value,source: "sound") } }),in: 0...1).accessibilityLabel("Sound-effects device volume")
                            Text("\(Int(((center.soundVolume ?? level)*100).rounded()))%").monospacedDigit()
                            Button("Mute") { perform { try center.setMuted(true,source: "sound") } }
                            Button("Unmute") { perform { try center.setMuted(false,source: "sound") } }
                        }
                    } else { Text("This device has no writable hardware level control.").foregroundStyle(.secondary) }
                    Text(mixer.currentSystemSoundOutputDeviceUID == mixer.currentOutputDeviceUID ? "Sound effects and system audio use the same device, so its hardware level is shared." : "Adjusts the selected sound-effects device independently of the system-output device.").font(.caption).foregroundStyle(.secondary)
                }.padding(.top,8)
            }
            DisclosureGroup("Device sample rates") {
                VStack(spacing: 10) {
                    if let uid = mixer.currentOutputDeviceUID { OrbitAudioControlRatePicker(uid: uid,title: "Output") }
                    if let uid = input.effectiveInputDeviceUID { OrbitAudioControlRatePicker(uid: uid,title: "Input") }
                    if let uid = mixer.currentSystemSoundOutputDeviceUID,uid != mixer.currentOutputDeviceUID { OrbitAudioControlRatePicker(uid: uid,title: "Sound effects") }
                }.padding(.top,8)
            }
            DisclosureGroup("Device priority and volume keys") {
                VStack(alignment: .leading,spacing: 9) {
                    if mixer.systemOutputVolume == nil,let uid = mixer.currentOutputDeviceUID,let level = center.softwareVolume(uid) {
                        HStack {
                            Text("Output software volume")
                            Slider(value: Binding(get: { center.softwareVolume(uid) ?? level },set: { value in perform { try center.setVolume(value,source: "output") } }),in: 0...1)
                            Text("\(Int((center.softwareVolume(uid) ?? level)*100))%").monospacedDigit()
                        }
                        Text("This output has no hardware volume control. Orbit applies volume to the actual audio stream while audio control is enabled.").font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("Use volume keys for fixed-volume outputs",isOn: $softwareKeys)
                        .onChange(of: softwareKeys) { _ in OrbitAudioIntegration.sync();PreciseVolumeRollerService.shared.syncWithPreferences() }
                    Text("Optional. Uses Accessibility access for the volume and mute keys; audio capture is still required for software volume.").font(.caption).foregroundStyle(.secondary)
                    Toggle("Automatic device priorities",isOn: Binding(get: { AppFeature.audioPriority.isAvailable },set: { runtime.setAvailable([.audioPriority],$0) }))
                    if AppFeature.audioPriority.isAvailable { AudioPriorityDisclosure(initiallyExpanded: true,showsHeader: false) }
                    Toggle("Output switching shortcut",isOn: Binding(get: { AppFeature.soundOutputSwitcher.isAvailable },set: { runtime.setAvailable([.soundOutputSwitcher],$0) }))
                    if AppFeature.soundOutputSwitcher.isAvailable {
                        Button("Switch to next output") { _ = SoundOutputSwitcher.shared.switchToNextOutput() }
                        Text("Uses the saved output-switching shortcut and device cycle from Settings.").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.top,8)
            }
            DisclosureGroup("Saved audio configurations") {
                VStack(alignment: .leading,spacing: 9) {
                    Text("Save devices, levels, app routes, favourites and effects together.").font(.caption).foregroundStyle(.secondary)
                    Toggle("Show configurations in the menu bar",isOn: Binding(get: { center.configurationMenuEnabled },set: center.setConfigurationMenuEnabled))
                    HStack { TextField("Configuration name",text: $name);Button("Save") { perform { try center.saveConfiguration(name: name);name = "" } }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                    Button("Import configuration…") {
                        let panel = NSOpenPanel();panel.allowedContentTypes = [.json];panel.canChooseDirectories = false
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        importing = true
                        Task { @MainActor in
                            defer { importing = false }
                            let row = await Task.detached(priority: .userInitiated) {
                                OrbitAudioConfiguration.read(from: url)
                            }.value
                            perform {
                                guard let row else { throw OrbitAudioControlError.invalid }
                                try center.importConfiguration(row)
                            }
                        }
                    }.disabled(importing)
                    ForEach(center.configurations) { row in
                        HStack {
                            Button { perform { try center.applyConfiguration(row.id) } } label: { Label(row.name,systemImage: row.symbol) }
                            if center.activeConfiguration == row.id { Image(systemName: "checkmark") }
                            Spacer()
                            Menu {
                                Button("Update with current settings") { perform { try center.saveConfiguration(name: row.name,replacing: row.id) } }
                                Button("Rename…") { renameID = row.id;renameText = row.name }
                                Button("Export…") {
                                    let panel = NSSavePanel();panel.allowedContentTypes = [.json];panel.nameFieldStringValue = "Orbit audio configuration.json"
                                    if panel.runModal() == .OK,let url = panel.url { perform { try center.exportConfiguration(row.id).write(to: url,options: .atomic) } }
                                }
                                Button("Remove") { center.removeConfiguration(row.id) }
                            } label: { Text("Manage…") }.accessibilityLabel("Manage " + row.name)
                        }
                    }
                }.padding(.top,8)
            }
            DisclosureGroup("Mute timers and menu bar controls") {
                VStack(alignment: .leading,spacing: 10) {
                    sourcePicker
                    HStack {
                        Picker("Mute duration",selection: $seconds) {
                            Text("1 minute").tag(60.0);Text("5 minutes").tag(300.0);Text("15 minutes").tag(900.0);Text("30 minutes").tag(1800.0);Text("1 hour").tag(3600.0)
                        }
                        Button("Mute for timer") { perform { try center.timedMute(source,seconds: seconds) } }.disabled(center.reading(source).volume == nil)
                    }
                    Toggle("Show this source in the menu bar",isOn: Binding(get: { center.pins.contains(source) },set: { center.setPinned(source,$0) }))
                    Toggle("Show meters in pinned menu items",isOn: Binding(get: { center.metersEnabled },set: center.setMetersEnabled))
                    ForEach(Array(center.muteLeases.keys).sorted(),id: \.self) { key in
                        if let lease = center.muteLeases[key] {
                            HStack {
                                Text(center.sources.first(where: { $0.id == key })?.name ?? key)
                                Text(lease.deadline,style: .timer).monospacedDigit()
                                Spacer()
                                Button("Unmute now") { center.cancelMute(key,restoring: true) }
                                Button("Cancel timer, stay muted") { center.cancelMute(key,restoring: false) }
                            }.font(.caption)
                        }
                    }
                    Text("A timer gives up control when the device changes or you manually unmute. It never moves audio to another device.").font(.caption).foregroundStyle(.secondary)
                }.padding(.top,8)
            }
            DisclosureGroup("Audio keyboard shortcuts") {
                VStack(alignment: .leading,spacing: 9) {
                    sourcePicker
                    Picker("Action",selection: $shortcutAction) {
                        Text("Volume up").tag("up");Text("Volume down").tag("down");Text("Mute / unmute").tag("mute")
                    }
                    HStack {
                        Picker("Key",selection: $keyCode) {
                            Text("M").tag(UInt32(kVK_ANSI_M));Text("U").tag(UInt32(kVK_ANSI_U));Text("D").tag(UInt32(kVK_ANSI_D));Text("P").tag(UInt32(kVK_ANSI_P));Text("1").tag(UInt32(kVK_ANSI_1));Text("2").tag(UInt32(kVK_ANSI_2));Text("3").tag(UInt32(kVK_ANSI_3));Text("4").tag(UInt32(kVK_ANSI_4));Text("5").tag(UInt32(kVK_ANSI_5))
                        }
                        Toggle("⌘",isOn: $useCommand);Toggle("⌥",isOn: $useOption);Toggle("⌃",isOn: $useControl);Toggle("⇧",isOn: $useShift)
                    }
                    Button("Add shortcut") {
                        var modifiers: UInt32 = 0
                        if useCommand { modifiers |= UInt32(cmdKey) };if useOption { modifiers |= UInt32(optionKey) };if useControl { modifiers |= UInt32(controlKey) };if useShift { modifiers |= UInt32(shiftKey) }
                        perform { try center.addHotkey(.init(source: source,action: shortcutAction,keyCode: keyCode,modifiers: modifiers)) }
                    }
                    ForEach(center.hotkeys) { key in
                        HStack {
                            Text((center.sources.first(where: { $0.id == key.source })?.name ?? "Saved configuration")+" · "+key.action)
                            Spacer();Text(shortcutLabel(key)).font(.caption).foregroundStyle(.secondary)
                            Button("Remove") { center.removeHotkey(key.id) }
                        }
                    }
                }.padding(.top,8)
            }
            if let error = error ?? center.error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .textFieldStyle(.roundedBorder)
        .alert("Rename configuration",isPresented: Binding(get: { renameID != nil },set: { if !$0 { renameID = nil } })) {
            TextField("Name",text: $renameText)
            Button("Save") { if let id = renameID { center.renameConfiguration(id,name: renameText) };renameID = nil }
            Button("Cancel",role: .cancel) { renameID = nil }
        }
    }
    private func shortcutLabel(_ key: OrbitAudioHotkey) -> String {
        let letters: [UInt32:String] = [46:"M",32:"U",2:"D",35:"P",18:"1",19:"2",20:"3",21:"4",23:"5"]
        var label = ""
        if key.modifiers & UInt32(controlKey) != 0 { label += "⌃" }
        if key.modifiers & UInt32(optionKey) != 0 { label += "⌥" }
        if key.modifiers & UInt32(shiftKey) != 0 { label += "⇧" }
        if key.modifiers & UInt32(cmdKey) != 0 { label += "⌘" }
        return label + (letters[key.keyCode] ?? "Key")
    }
    private var sourcePicker: some View {
        Picker("Source",selection: $source) { ForEach(center.sources,id: \.id) { Text($0.name).tag($0.id) } }
    }
    private func perform(_ work: () throws -> Void) { do { try work();error = nil } catch { self.error = error.localizedDescription } }
}

private struct OrbitAudioControlRatePicker: View {
    let uid: String
    let title: String
    @State private var current: Double?
    @State private var rates: [Double] = []
    @State private var changing = false
    var body: some View {
        HStack {
            Text(title)
            if let current {
                Picker("Sample rate",selection: Binding(get: { current },set: { value in
                    changing = true
                    Task { await OrbitAudioControlCenter.shared.setRate(uid,rate: value);await refresh();changing = false }
                })) { ForEach(rates,id: \.self) { rate in Text(String(format: "%.1f kHz", locale: MetricFormat.locale, rate/1000)).tag(rate) } }
                .disabled(changing || rates.count < 2)
            } else { Text("Sample rate unavailable").foregroundStyle(.secondary) }
        }.task(id: uid) { await refresh() }
    }
    private func refresh() async { let snapshot = await OrbitAudioControlCenter.shared.availableRates(uid);current = snapshot.0;rates = snapshot.1 }
}
