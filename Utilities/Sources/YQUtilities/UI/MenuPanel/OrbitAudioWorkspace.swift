import AppKit
import SwiftUI

/// A deliberate entry point from Orbit; opening does not enable a feature
/// or start a tap. Only the person's Enable action changes availability.
@MainActor final class OrbitAudioWorkspace: NSObject,NSWindowDelegate {
    static let shared = OrbitAudioWorkspace()
    private var window: NSWindow?
    func show() {
        OrbitMicrophoneMeter.shared.setVisible(true)
        if let window { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 720),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Orbit Audio"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 560, height: 440)
        window.contentView = NSHostingView(rootView: OrbitAudioWorkspaceView())
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func windowWillClose(_ notification: Notification) { OrbitMicrophoneMeter.shared.setVisible(false) }
}

private struct OrbitAudioWorkspaceView: View {
    @ObservedObject private var runtime = FeatureRuntime.shared
    @ObservedObject private var mixer = AppVolumeMixer.shared
    @ObservedObject private var system = OrbitSystemAudioController.shared
    @State private var section = 0
    @State private var source = "*"
    var body: some View {
        VStack(spacing: 0) {
            if AppFeature.mixer.isAvailable {
                Picker("Audio section",selection: $section) {
                    Text("Mixer").tag(0);Text("Effects").tag(1)
                    Text("Devices & automation").tag(2);Text("Output groups").tag(3)
                }.pickerStyle(.segmented).labelsHidden().padding(16)
                Divider()
                if mixer.soundSourceRunning && section != 0 {
                    Text(AppVolumeMixer.soundSourceNotice).font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal,20).padding(.top,10).frame(maxWidth: .infinity,alignment: .leading)
                } else if !mixer.soundSourceRunning && !system.status.isEmpty {
                    Text(system.status).font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal,20).padding(.top,10).frame(maxWidth: .infinity,alignment: .leading)
                }
                ScrollView {
                    VStack(alignment: .leading,spacing: 16) {
                        if section == 0 { MixerSection(collapsible: false,settingsMode: true) }
                        if section == 1 && !mixer.soundSourceRunning {
                            OrbitAudioEffectsPanel(source: $source)
                        }
                        if section == 2 { OrbitAudioControlPanel() }
                        if section == 3 { OrbitAudioGroupsView() }
                        Divider()
                        Button("Turn off audio processing") { runtime.setAvailable([.mixer],false) }.font(.caption)
                    }.padding(20).frame(maxWidth: .infinity,alignment: .leading)
                }
            } else {
                VStack(alignment: .leading,spacing: 16) {
                    Text("Orbit Audio").font(.title2.bold())
                    Text("Control app volumes, route audio, add effects and manage output groups. macOS requests system-audio access when a tap needs it.").foregroundStyle(.secondary)
                    Button("Enable audio workspace") { runtime.setAvailable([.mixer],true) }.buttonStyle(.borderedProminent)
                }.padding(24).frame(maxWidth: .infinity,maxHeight: .infinity,alignment: .topLeading)
            }
        }.frame(minWidth: 540,minHeight: 400)
    }
}
