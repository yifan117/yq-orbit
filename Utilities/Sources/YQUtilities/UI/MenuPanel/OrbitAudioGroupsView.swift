import SwiftUI

struct OrbitAudioGroupsView: View {
    @ObservedObject private var manager = OrbitAudioGroupManager.shared
    @ObservedObject private var mixer = AppVolumeMixer.shared
    @State private var newName = ""
    private var physicalDevices: [MixerOutputDevice] {
        mixer.outputDevices.filter { !OrbitAudioGroupRoutes.isGroupUID($0.uid) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Enable output groups", isOn: Binding(get: { manager.running }, set: manager.setEnabled))
            Text("Play an app or the system through several connected outputs. Device levels below are applied by Orbit’s grouped mixer routes.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(manager.groups) { group in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField("Group name", text: Binding(get: { manager.groups.first(where: { $0.id == group.id })?.name ?? group.name },
                            set: { value in var updated = group; updated.name = String(value.prefix(60)); manager.update(updated) }))
                        Button("Remove") { manager.remove(group.id) }
                    }
                    ForEach(physicalDevices) { device in
                        member(group, uid: device.uid, name: device.name, connected: true)
                    }
                    ForEach(group.members.filter { member in !physicalDevices.contains(where: { $0.uid == member.uid }) }) { member in
                        self.member(group, uid: member.uid, name: "Disconnected device", connected: false)
                    }
                    if let error = manager.errors[group.id] { Text(error).font(.caption).foregroundStyle(.orange) }
                }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            }
            HStack {
                TextField("New group name", text: $newName)
                Button("Add group") {
                    if manager.add(name: newName) != nil { newName = "" }
                }.disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || manager.groups.count >= 16)
            }
            ForEach(Array(manager.errors.filter { entry in !manager.groups.contains(where: { $0.id == entry.key }) }.keys), id: \.self) { id in
                Text(manager.errors[id] ?? "").font(.caption).foregroundStyle(.orange)
            }
            Text("Groups need at least one connected Core Audio output to provide a clock. A connected AirPlay route can join that group; network latency may differ from local speakers.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
    private func member(_ group: OrbitAudioGroup, uid: String, name: String, connected: Bool) -> some View {
        let selected = group.members.first { $0.uid == uid }
        return VStack(alignment: .leading, spacing: 3) {
            Toggle(name, isOn: Binding(get: { selected != nil }, set: { enabled in
                var updated = group
                if enabled { if !updated.members.contains(where: { $0.uid == uid }) { updated.members.append(.init(uid: uid)) } }
                else { updated.members.removeAll { $0.uid == uid } }
                manager.update(updated)
            })).disabled(selected == nil && group.members.count >= 16)
            if let selected {
                HStack {
                    Slider(value: Binding(get: { selected.level }, set: { level in
                        var updated = group
                        if let index = updated.members.firstIndex(where: { $0.uid == uid }) {
                            updated.members[index].level = level; manager.update(updated)
                        }
                    }), in: 0...1).accessibilityLabel(name + " group level")
                    Text("\(Int((selected.level * 100).rounded()))%").monospacedDigit().frame(width: 38)
                    Toggle("Mute", isOn: Binding(get: { selected.muted }, set: { value in
                        var updated = group
                        if let index = updated.members.firstIndex(where: { $0.uid == uid }) {
                            updated.members[index].muted = value; manager.update(updated)
                        }
                    })).toggleStyle(.checkbox)
                }.disabled(!connected)
            }
        }
    }
}
