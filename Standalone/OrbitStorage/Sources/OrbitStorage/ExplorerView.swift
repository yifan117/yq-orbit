// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import StorageCore

private let palette: [Color] = [
    Color(red: 0.99, green: 0.59, blue: 0.34), Color(red: 0.65, green: 0.58, blue: 1),
    Color(red: 0.31, green: 0.78, blue: 0.75), Color(red: 0.98, green: 0.8, blue: 0.44),
    .pink, .blue, .gray
]

private func size(_ bytes: UInt64) -> String {
    if bytes > UInt64(Int64.max) { return "\(bytes.formatted()) bytes" }
    if bytes == 0 { return "0 bytes" }
    return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

struct ExplorerView: View {
    @Bindable var model: Explorer
    @State private var info = false

    var body: some View {
        VStack(spacing: 0) {
            if let activity = model.activity {
                Spacer()
                ProgressView().padding(.bottom, 18)
                Text(activity).font(.title2.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                if model.discovered > 0 {
                    Text("\(model.discovered.formatted()) items found")
                        .foregroundStyle(.secondary).padding(.top, 6)
                }
                Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction).padding(.top, 20)
                Spacer()
            } else if let tree = model.snapshot, let listing = model.listing {
                results(tree, listing)
            } else {
                Spacer()
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 104, height: 104)
                Text("Where’s the space going?").font(.title.bold()).padding(.top, 12)
                Text("Choose a folder to compare sizes and explore its subfolders.")
                    .foregroundStyle(.secondary).padding(.top, 6)
                chooseButton.buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 22)
                Spacer()
            }
            Divider()
            HStack {
                Label("Read-only", systemImage: "lock").foregroundStyle(.secondary)
                Spacer()
                Button("How sizes are counted", systemImage: "info.circle") { info = true }
                    .buttonStyle(.link)
                    .popover(isPresented: $info) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("About this scan").font(.headline)
                            Text("File size adds the lengths of regular files. On disk adds the blocks they report. Sparse files may use less, and shared blocks or clones can make totals larger than actual disk use.")
                            Text("Hidden items and package contents are included. Hard links count once, at the first path in a depth-first scan sorted by filename bytes. Symbolic links, special files and folder metadata don’t count.")
                            Text("Unavailable entries, detected cloud placeholders, other volumes and scan limits make a result partial. Scans stop at one million items or 192 levels. Rescan to see changes.")
                        }.frame(width: 330).padding(18)
                    }
            }.font(.callout).padding(.horizontal, 22).padding(.vertical, 12)
        }
        .toolbar {
            if let listing = model.listing, !model.busy {
                ToolbarItem(placement: .navigation) {
                    Button("Back", systemImage: "chevron.left") { model.back() }
                        .disabled(listing.folder.parent == nil).help("Back (⌘[)")
                }
                ToolbarItem {
                    Button("Rescan", systemImage: "arrow.clockwise") { model.rescan() }
                        .help("Rescan from the selected folder (⌘R)")
                }
                ToolbarItem { chooseButton }
            }
        }
        .alert("Orbit Storage", isPresented: Binding(get: { model.problem != nil },
                                                      set: { if !$0 { model.problem = nil } })) {
            Button("OK") { model.problem = nil }
        } message: { Text(model.problem ?? "") }
    }

    private var chooseButton: some View {
        Button("Choose Folder…", systemImage: "folder.badge.plus") { model.choose() }
    }

    @ViewBuilder private func results(_ tree: Snapshot, _ listing: Listing) -> some View {
        let folder = listing.folder
        let metric = listing.measure
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "folder.fill").foregroundStyle(palette[0]).font(.title2)
                    .accessibilityHidden(true)
                Text(tree.trail(to: folder.id).map(\.name).joined(separator: "  /  "))
                    .font(.title2.weight(.semibold)).lineLimit(1).truncationMode(.head)
                    .help(folder.name)
                Spacer()
                Picker("Measure", selection: Binding(get: { metric }, set: { model.show(folder.id, by: $0) })) {
                    ForEach(Measure.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 164)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(folder.sizes.overflow ? "Size exceeds range" : size(folder.sizes[metric]))
                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                    .help("\(folder.sizes[metric].formatted()) bytes")
                Spacer()
                Text(folder.children.count == 1 ? "1 item" : "\(folder.children.count.formatted()) items")
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    ForEach(Array(listing.segments.enumerated()), id: \.element.id) { index, part in
                        palette[index].frame(width: geometry.size.width * part.fraction)
                            .help("\(part.name) · \(size(part.bytes))")
                            .accessibilityLabel("\(part.name), \(size(part.bytes)), \(part.shareText)")
                    }
                }
            }
            .frame(height: 24)
            .background(.quaternary)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            if folder.isPartial {
                Label("Partial result · Some items were unavailable, online only or outside scan limits.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
            }
            if let summary = listing.linkSummary {
                Text(summary).foregroundStyle(.secondary).font(.callout)
            }
        }.padding(24)
        Divider()
        if listing.ranked.isEmpty {
            Spacer()
            Text(folder.isPartial ? "No readable items" : "This folder is empty")
                .foregroundStyle(.secondary)
            Spacer()
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(listing.ranked.indices, id: \.self) { i in
                        row(tree.items[listing.ranked[i]], i, metric)
                        Divider()
                    }
                }.padding(.horizontal, 24)
            }.id("\(folder.id)-\(metric.rawValue)-\(tree.root.path)")
        }
    }

    private func row(_ item: Item, _ rank: Int, _ metric: Measure) -> some View {
        let folder = item.kind == .folder
        let normal = folder || item.kind == .file
        let canReveal = normal || item.kind == .duplicate
        let bytes = item.sizes[metric]
        return HStack(spacing: 12) {
            Circle().fill(bytes > 0 ? palette[min(rank, 6)] : Color.secondary.opacity(0.2))
                .frame(width: 10, height: 10)
            Button {
                if folder { model.show(item.id) }
                else if canReveal { model.reveal(item) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: folder ? "folder" : (canReveal ? "doc" : "minus.circle"))
                        .foregroundStyle(.secondary).frame(width: 16)
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    if item.isPartial && folder { Text("Partial").font(.caption).foregroundStyle(.orange) }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!canReveal).help(item.name)
                .accessibilityLabel(Text(item.name))
                .accessibilityValue(rowValue(item, metric))
                .accessibilityHint(folder ? "Explore folder" : (canReveal ? "Reveal in Finder" : ""))
            Text(normal ? size(bytes) : item.kind.rawValue)
                .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                .help(normal ? "\(bytes.formatted()) bytes" : item.kind.rawValue)
                .accessibilityHidden(true)
            Button("Reveal in Finder", systemImage: "magnifyingglass") { model.reveal(item) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(!canReveal)
                .accessibilityLabel("Reveal \(item.name) in Finder")
                .help("Reveal in Finder")
            Group {
                if folder {
                    Button("Explore") { model.show(item.id) }.controlSize(.small)
                        .accessibilityLabel("Explore \(item.name)")
                }
                else { Color.clear.frame(height: 1) }
            }.frame(width: 68)
        }.frame(height: 44)
    }

    private func rowValue(_ item: Item, _ metric: Measure) -> String {
        guard item.kind == .file || item.kind == .folder else { return item.kind.rawValue }
        let status = item.isPartial ? "Partial result, " : ""
        return "\(status)\(metric.rawValue), \(size(item.sizes[metric]))"
    }
}
