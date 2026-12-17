import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct OrbitAudioEffectsPanel: View {
    @Binding var source: String
    @ObservedObject private var store = OrbitAudioEffectsStore.shared
    @ObservedObject private var mixer = AppVolumeMixer.shared
    @ObservedObject private var library = OrbitHeadphoneLibrary.shared
    @ObservedObject private var rack = OrbitAudioUnitRack.shared
    @State private var presetName = ""
    @State private var search = ""
    @State private var error: String?
    @State private var renamedProfile: String?
    @State private var profileName = ""
    private var settings: OrbitAudioEffectSettings { store.settings(for: source) }
    private func binding<T>(_ path: WritableKeyPath<OrbitAudioEffectSettings,T>) -> Binding<T> {
        Binding(get: { settings[keyPath: path] }, set: { value in
            var next = settings; next[keyPath: path] = value; store.set(next, for: source)
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("Process", selection: $source) {
                Text("System output").tag("*")
                ForEach(mixer.apps.filter { !$0.isBypassed }) { app in Text(app.name).tag(app.persistenceID ?? app.id) }
            }
            Text(source == "*" ? "Processes the current system output after apps are mixed. Separately routed devices keep their own app effects." : "Effects and meters apply to this app’s captured audio.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Toggle("Bypass effects", isOn: binding(\.bypass))
                Spacer()
                Toggle("Live meter", isOn: binding(\.metering))
            }
            if settings.metering { OrbitAudioLevelView(source: source) }
            DisclosureGroup("Processing order") {
                let units = rack.settings(sourceID: source)
                let order = OrbitAudioEffectOrder.resolve(settings.processingOrder,units: units.map(\.id))
                VStack(spacing: 8) {
                    ForEach(Array(order.enumerated()),id: \.element) { index,id in
                        HStack {
                            Text(effectName(id,units: units));Spacer()
                            Button { moveEffect(order,from: index,offset: -1) } label: { Image(systemName: "arrow.up") }.disabled(index == 0).accessibilityLabel("Move effect earlier")
                            Button { moveEffect(order,from: index,offset: 1) } label: { Image(systemName: "arrow.down") }.disabled(index == order.count-1).accessibilityLabel("Move effect later")
                        }
                    }
                    Button("Reset processing order") { var next = settings;next.processingOrder = nil;store.set(next,for: source) }
                    Text("Audio flows from top to bottom. The final output limiter stays last for protection.").font(.caption).foregroundStyle(.secondary)
                }.padding(.top,8)
            }
            GroupBox("10-band equalizer") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Enable equalizer", isOn: binding(\.eqEnabled))
                    HStack(spacing: 5) {
                        ForEach(0..<10, id: \.self) { index in
                            VStack(spacing: 4) {
                                Text(String(format: "%+.0f", locale: MetricFormat.locale, settings.bands[index])).font(.caption.monospacedDigit())
                                Slider(value: Binding(get: { settings.bands[index] }, set: { value in
                                    var next = settings; next.bands[index] = value; store.set(next, for: source)
                                }), in: -24...24).rotationEffect(.degrees(-90)).frame(width: 94,height: 28)
                                    .frame(width: 38,height: 100)
                                    .accessibilityLabel("EQ \(Int(OrbitAudioEffectSettings.frequencies[index])) hertz")
                                Text(index < 5 ? String(Int(OrbitAudioEffectSettings.frequencies[index])) : String(format: "%.0fk", locale: MetricFormat.locale, OrbitAudioEffectSettings.frequencies[index]/1000)).font(.caption2)
                            }.frame(maxWidth: .infinity)
                        }
                    }.disabled(!settings.eqEnabled)
                    labeledSlider("Preamp", value: binding(\.preamp), range: -36...18, suffix: "dB").disabled(!settings.eqEnabled)
                    HStack {
                        Menu("Factory presets") {
                            Button("Flat") { applyBands([Double](repeating: 0,count: 10)) }
                            Button("Bass lift") { applyBands([5,4,3,1,0,0,0,0,0,0]) }
                            Button("Speech clarity") { applyBands([-4,-3,-2,0,2,3,3,1,0,-2]) }
                            Button("Gentle V") { applyBands([3,2,1,0,-1,-1,0,1,2,3]) }
                        }
                        Spacer()
                        Button("Reset EQ") { var next = settings;next.bands = .init(repeating: 0,count: 10);next.preamp = 0;store.set(next,for: source) }
                    }
                }.padding(8)
            }
            GroupBox("Boost & stereo") {
                VStack(spacing: 10) {
                    labeledSlider("Adaptive boost",value: binding(\.smartBoost),range: 0...1,suffix: "")
                    labeledSlider("Overdrive",value: binding(\.overdrive),range: 1...4,suffix: "×")
                    labeledSlider("Balance",value: binding(\.balance),range: -1...1,suffix: "")
                    Toggle("Pan audio across channels instead of attenuating",isOn: binding(\.pan))
                    Text("Adaptive boost raises quiet passages; the final peak limiter protects the output. Pan preserves both stereo channels when moving them to one side.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(8)
            }
            headphonePanel
            OrbitAudioUnitRackView(sourceID: source)
            GroupBox("Saved effects") {
                VStack(alignment: .leading,spacing: 8) {
                    HStack {
                        TextField("Preset name",text: $presetName)
                        Button("Save") { store.savePreset(name: presetName,source: source);presetName = "" }
                            .disabled(presetName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    ForEach(store.presets) { preset in
                        HStack {
                            Button(preset.name) { store.set(preset.settings,for: source) }
                            Spacer()
                            Button { store.movePreset(preset.id,offset: -1) } label: { Image(systemName: "arrow.up") }.accessibilityLabel("Move preset up")
                            Button { store.movePreset(preset.id,offset: 1) } label: { Image(systemName: "arrow.down") }.accessibilityLabel("Move preset down")
                            Button { store.removePreset(preset.id) } label: { Image(systemName: "trash") }.accessibilityLabel("Delete preset")
                        }
                    }
                }.padding(8)
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        }
    }
    private func effectName(_ id: String,units: [OrbitAudioUnitSetting]) -> String {
        ["equalizer":"Equalizer","headphones":"Headphone correction","boost":"Boost & overdrive","stereo":"Balance & pan"][id]
            ?? units.first(where: { "unit:"+$0.id.uuidString == id })?.descriptor.name ?? "Audio Unit"
    }
    private func moveEffect(_ order: [String],from: Int,offset: Int) {
        guard order.indices.contains(from+offset) else { return }
        var next = settings,order = order;order.swapAt(from,from+offset);next.processingOrder = order;store.set(next,for: source)
    }
    private func labeledSlider(_ title: String,value: Binding<Double>,range: ClosedRange<Double>,suffix: String) -> some View {
        HStack {
            Text(title).frame(width: 110,alignment: .leading)
            Slider(value: value,in: range).accessibilityLabel(title)
            Text(String(format: "%.1f%@", locale: MetricFormat.locale, value.wrappedValue,suffix)).monospacedDigit().frame(width: 62,alignment: .trailing)
        }
    }
    private func applyBands(_ bands: [Double]) {
        var next = settings;next.bands = bands;next.eqEnabled = true;next.preamp = -max(0,bands.max() ?? 0)
        store.set(next,for: source)
    }
    private var headphonePanel: some View {
        GroupBox("Headphone correction") {
            VStack(alignment: .leading,spacing: 10) {
                Toggle(settings.headphoneName ?? "Enable headphone profile",isOn: binding(\.headphoneEnabled)).disabled(settings.headphoneFilters.isEmpty)
                HStack {
                    Button("Import parametric EQ…") { importProfile() }
                    Button(library.entries.isEmpty ? "Browse AutoEq library" : "Refresh library") { library.load() }.disabled(library.loading)
                    if library.loading { ProgressView().controlSize(.small) }
                }
                if !library.savedProfiles.isEmpty {
                    HStack {
                        Menu("Saved profiles") {
                            ForEach(library.savedProfiles,id: \.name) { profile in
                                Button(profile.name) { OrbitHeadphoneLibrary.apply(profile,source: source) }
                            }
                        }
                        Menu("Manage profiles") {
                            ForEach(library.savedProfiles,id: \.name) { profile in
                                Menu(profile.name) {
                                    Button("Rename…") { profileName = profile.name;renamedProfile = profile.name }
                                    Button("Remove saved profile") { library.remove(profile.name) }
                                }
                            }
                        }
                    }
                }
                if !library.entries.isEmpty {
                    TextField("Search headphone model",text: $search)
                    if search.count >= 2 {
                        ForEach(library.entries.filter { $0.name.localizedCaseInsensitiveContains(search) }.prefix(20)) { entry in
                            Button { library.apply(entry,source: source) } label: {
                                VStack(alignment: .leading) { Text(entry.name);Text(entry.measurement).font(.caption).foregroundStyle(.secondary) }
                            }.disabled(library.loading)
                        }
                    }
                }
                if let message = library.error { Text(message).font(.caption).foregroundStyle(.red) }
                Link("AutoEq · Jaakko Pasanen · MIT licence",destination: URL(string: "https://github.com/jaakkopasanen/AutoEq")!).font(.caption)
            }.padding(8)
        }.alert("Rename headphone profile",isPresented: Binding(get: { renamedProfile != nil },set: { if !$0 { renamedProfile = nil } })) {
            TextField("Profile name",text: $profileName)
            Button("Save") { if let old = renamedProfile { library.rename(old,to: profileName) };renamedProfile = nil }
            Button("Cancel",role: .cancel) { renamedProfile = nil }
        }
    }
    private func importProfile() {
        let panel = NSOpenPanel();panel.allowedContentTypes = [.plainText];panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK,let url = panel.url else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= 1_048_576 else { throw OrbitHeadphoneProfileError.invalid("Use a profile smaller than 1 MB.") }
            let profile = try OrbitHeadphoneProfile.parse(Data(contentsOf: url),name: url.deletingPathExtension().lastPathComponent)
            OrbitHeadphoneLibrary.apply(profile,source: source);error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private struct OrbitAudioLevelView: View {
    let source: String
    @ObservedObject private var system = OrbitSystemAudioController.shared
    var body: some View {
        TimelineView(.periodic(from: .now,by: 0.1)) { _ in
            let meter = OrbitAudioEffectsStore.shared.meter(for: source)
            let peak = source == "*" ? system.peak : meter.peak.value
            HStack {
                ProgressView(value: min(1,Double(peak))).tint(peak > 1 ? .orange : .green)
                Text(peak > 0.00001 ? String(format: "%.1f dBFS", locale: MetricFormat.locale, 20*log10(peak)) : "−∞ dBFS")
                    .font(.caption.monospacedDigit()).frame(width: 84)
            }
        }
    }
}
