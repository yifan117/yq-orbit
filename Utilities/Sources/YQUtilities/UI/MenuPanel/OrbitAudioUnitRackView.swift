import SwiftUI
import AudioToolbox

struct OrbitAudioUnitRackView: View {
    let sourceID: String
    @ObservedObject private var rack = OrbitAudioUnitRack.shared
    @State private var query = ""
    @State private var expanded = Set<UUID>()
    private var rows: [OrbitAudioUnitSetting] { rack.settings(sourceID: sourceID) }
    private var choices: [OrbitAudioUnitDescriptor] {
        rack.catalog.filter { query.isEmpty || ($0.name + " " + $0.vendor).localizedCaseInsensitiveContains(query) }
            .sorted { a, b in
                if rack.favourites.contains(a.id) != rack.favourites.contains(b.id) { return rack.favourites.contains(a.id) }
                return (a.vendor, a.name) < (b.vendor, b.name)
            }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Audio Units", systemImage: "waveform.path")
                Spacer()
                Text("\(rows.count)/8").foregroundStyle(.secondary)
            }
            if rows.isEmpty { Text("Add an installed Audio Unit effect.").font(.caption).foregroundStyle(.secondary) }
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Toggle(row.descriptor.name, isOn: Binding(get: { !row.bypassed }, set: { rack.bypass(row.id, sourceID: sourceID, enabled: $0) }))
                            .toggleStyle(.switch).controlSize(.small)
                        Spacer()
                        Menu {
                            Button("Parameters") { if expanded.contains(row.id) { expanded.remove(row.id) } else { expanded.insert(row.id) } }
                            Button("Custom interface…") { rack.showCustomUI(row.id) }
                            if !rack.factoryPresets(row.id).isEmpty {
                                Menu("Factory presets") {
                                    ForEach(rack.factoryPresets(row.id)) { preset in
                                        Button(preset.name) { rack.applyFactoryPreset(preset.number,setting: row,sourceID: sourceID) }
                                    }
                                }
                            }
                            Button("Import preset…") { rack.importPreset(row, sourceID: sourceID) }
                            Button("Export preset…") { rack.exportPreset(row) }.disabled(!rack.canExport(row.id))
                            Divider()
                            Button("Remove") { rack.remove(row.id, sourceID: sourceID) }
                        } label: { Text("Actions") }.accessibilityLabel("Manage " + row.descriptor.name).menuStyle(.borderlessButton)
                            .fixedSize()
                    }
                    if expanded.contains(row.id) {
                        if !rack.parameterInfos(row.id).isEmpty {
                            let parameters = rack.parameterInfos(row.id)
                            ForEach(Array(parameters.prefix(128)), id: \.address) { parameter in
                                parameterView(parameter, setting: row)
                            }
                        } else {
                            Text("Start audio from this source to prepare its parameter controls.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.padding(10).background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            }
            TextField("Find an Audio Unit", text: $query).textFieldStyle(.roundedBorder)
            Menu {
                ForEach(choices) { descriptor in
                    Button((rack.favourites.contains(descriptor.id) ? "★ " : "") + descriptor.name + " · " + descriptor.vendor) {
                        rack.add(descriptor, sourceID: sourceID)
                    }
                }
            } label: { Label(rack.loading ? "Loading…" : "Add effect", systemImage: "plus") }
                .disabled(rack.loading || rows.count >= 8 || choices.isEmpty)
            if !choices.isEmpty {
                Menu("Favourites") {
                    ForEach(choices) { descriptor in
                        Button((rack.favourites.contains(descriptor.id) ? "✓ " : "") + descriptor.name) { rack.favourite(descriptor) }
                    }
                }
            }
            if !rack.status.isEmpty { Text(rack.status).font(.caption).foregroundStyle(.secondary) }
        }.onAppear { rack.discover() }
    }
    @ViewBuilder private func parameterView(_ parameter: OrbitAudioUnitParameterInfo, setting: OrbitAudioUnitSetting) -> some View {
        if parameter.minimum.isFinite, parameter.maximum.isFinite, parameter.maximum > parameter.minimum {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(parameter.name).lineLimit(1)
                    Spacer()
                    Text(String(format: "%.3g", locale: MetricFormat.locale, setting.parameters[String(parameter.address)] ?? parameter.value)).foregroundStyle(.secondary).lineLimit(1)
                }.font(.caption)
                Slider(value: Binding(get: {
                    Double(setting.parameters[String(parameter.address)] ?? parameter.value)
                }, set: { rack.parameter(parameter.address, value: Float($0), id: setting.id, sourceID: sourceID) }),
                    in: Double(parameter.minimum)...Double(parameter.maximum))
                    .accessibilityLabel(parameter.name)
            }
        }
    }
}
