// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import SwiftUI

@MainActor
private final class DiscoverLibrary: ObservableObject {
    static let shared = DiscoverLibrary()
    @Published var shortcuts = DiscoverShortcuts(defaults: .standard)

    func open(_ route: DiscoverRoute) async throws {
        guard let app = OrbitIslandLink.host(for: Bundle.main.bundleURL) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [
                NSLocalizedDescriptionKey: "Open Utilities from its containing Orbit app to use this shortcut."
            ])
        }
        _ = try await NSWorkspace.shared.open([route.url], withApplicationAt: app, configuration: .init())
    }
}

@MainActor
struct DiscoverView: View {
    @ObservedObject var navigation: UtilityNavigation
    @ObservedObject private var installs = DiscoverInstallStore.shared
    @FocusState private var searching: Bool
    @State private var query = ""
    @State private var filter = DiscoverFilter.all
    @State private var expanded: String?
    @State private var compare = false

    var body: some View {
        let found = DiscoverEntry.results(query: query, filter: filter, available: installs.isAvailable)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { navigation.open(.mine) } label: {
                    Label("My tools", systemImage: "square.grid.2x2")
                }.buttonStyle(.plain)
                Label("Discover", systemImage: "safari").fontWeight(.semibold)
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityAddTraits([.isHeader, .isSelected])
                Spacer(minLength: 0)
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search tools or apps", text: $query)
                        .textFieldStyle(.plain).focused($searching)
                        .onExitCommand { if query.isEmpty { searching = false } else { query = "" } }
                    if query.isEmpty {
                        Text("⌘K").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button { query = ""; searching = true } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 10).frame(maxWidth: 260, minHeight: 32)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(searching ? UtilityStyle.accent : .secondary.opacity(0.3)))
            }.padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    if query.isEmpty { DiscoverBanner() }
                    HStack(spacing: 6) {
                        ForEach(DiscoverFilter.allCases, id: \.self) { kind in
                            Button { filter = kind } label: {
                                Text(kind.rawValue).fontWeight(.medium)
                                    .padding(.horizontal, 10).frame(height: 30)
                                    .foregroundStyle(kind == filter ? UtilityStyle.accent : .secondary)
                                    .background(kind == filter ? UtilityStyle.peach.opacity(0.16) : .clear,
                                                in: RoundedRectangle(cornerRadius: 9))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityAddTraits(kind == filter ? .isSelected : [])
                        }
                        Spacer(minLength: 0)
                        Text(found.count == 1 ? "1 tool" : "\(found.count) tools")
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    if found.isEmpty {
                        if filter == .standalone && query.isEmpty {
                            ContentUnavailableView("No standalone apps available", systemImage: "shippingbox",
                                                   description: Text("Choose All to see built-in tools."))
                        } else {
                            ContentUnavailableView("No matching tools", systemImage: "magnifyingglass",
                                                   description: Text("Try another search or choose All."))
                        }
                        Button("Show all tools") { query = ""; filter = .all }
                            .frame(maxWidth: .infinity)
                    }
                    group(found.filter(\.standalone), standalone: true)
                    group(found.filter { !$0.standalone }, standalone: false)
                    HStack {
                        Link("Utilities credits ↗", destination: DiscoverRow.credits)
                        Spacer()
                        Button(compare ? "Collapse details" : "Compare features →") {
                            expanded = nil
                            compare.toggle()
                        }.buttonStyle(.plain).foregroundStyle(UtilityStyle.accent)
                    }
                    Text("Product names identify similar tasks. No affiliation or endorsement is implied.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(22).frame(maxWidth: 980).frame(maxWidth: .infinity)
            }
            .onChange(of: filter) { _, _ in expanded = nil }
            .onChange(of: query) { _, _ in expanded = nil }
        }
        .onChange(of: navigation.discoverSearch) { _, _ in searching = true }
    }

    @ViewBuilder private func group(_ items: [DiscoverEntry], standalone: Bool) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline) {
                    Text(standalone ? "Standalone apps" : "Built into Orbit")
                        .font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    Text(standalone ? "Installed separately on your Mac" : "Enable adds a shortcut to My tools")
                        .foregroundStyle(.secondary).font(.callout)
                }
                DiscoverRows(items: items, expanded: $expanded, compare: $compare)
            }
        }
    }
}

@MainActor
struct DiscoverMyTools: View {
    @ObservedObject var navigation: UtilityNavigation
    @ObservedObject private var library = DiscoverLibrary.shared
    @ObservedObject private var installs = DiscoverInstallStore.shared
    @State private var expanded: String?
    @State private var query = ""

    var body: some View {
        let items = library.shortcuts.mine { installs.isAvailable($0) && installs.isInstalled($0) }
        if !items.isEmpty {
            HStack {
                Text("Orbit shortcuts and apps").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                TextField("Search shortcuts", text: $query).frame(maxWidth: 165)
                Button("Discover") { navigation.open(.discover) }
            }
            let matches = items.filter { $0.matches(query) }
            if matches.isEmpty {
                Text("No matching shortcuts").foregroundStyle(.secondary)
            } else {
                DiscoverRows(items: matches, expanded: $expanded, compare: .constant(false))
            }
            Divider()
        }
    }
}

private struct DiscoverRows: View {
    let items: [DiscoverEntry]
    @Binding var expanded: String?
    @Binding var compare: Bool

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items) { entry in
                if entry.id != items.first?.id { Divider() }
                DiscoverRow(entry: entry, expanded: compare || expanded == entry.id) {
                    let close = compare || expanded == entry.id
                    compare = false
                    expanded = close ? nil : entry.id
                }
            }
        }
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.primary.opacity(0.10)))
    }
}

@MainActor
private struct DiscoverRow: View {
    static let credits = URL(string: "https://github.com/yifan117/yq-orbit/blob/main/Utilities/UPSTREAM.md")!
    let entry: DiscoverEntry
    let expanded: Bool
    let toggle: () -> Void
    @ObservedObject private var library = DiscoverLibrary.shared
    @State private var confirming = false
    @State private var failure: String?
    private var enabled: Bool { library.shortcuts.ids.contains(entry.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Button(action: toggle) {
                    HStack(spacing: 12) {
                        Image(systemName: entry.symbol).font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white).frame(width: 38, height: 38)
                            .background(LinearGradient(colors: [tint, tint.opacity(0.72)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                                        in: RoundedRectangle(cornerRadius: 11))
                            .overlay(RoundedRectangle(cornerRadius: 11).stroke(.white.opacity(0.2)))
                            .accessibilityHidden(true)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                description.frame(minWidth: 272, maxWidth: .infinity, alignment: .leading)
                                alternative.frame(width: 116, alignment: .leading)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                description
                                Text("Alternative to \(entry.alternative)").font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                    }.multilineTextAlignment(.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(expanded ? "Expanded" : "Collapsed")
                if case .feature(let tool) = entry, let route = DiscoverRoute(rawValue: tool.id) {
                    action(route, tool: tool)
                } else if entry.standalone {
                    DiscoverInstallControl(appID: entry.id).fixedSize(horizontal: true, vertical: false)
                }
            }
            if expanded {
                Text(entry.details).fixedSize(horizontal: false, vertical: true)
                if case .feature(let tool) = entry {
                    Text(tool.enableHint).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 15) {
                        if let source = URL(string: "https://github.com/yifan117/yq-orbit/blob/main/" + tool.sourcePath) {
                            Link("View source on GitHub ↗", destination: source)
                        }
                        if tool.id == "audio" { Link("Utilities credits ↗", destination: Self.credits) }
                        Spacer(minLength: 0)
                        if enabled {
                            Button("Remove shortcut") { confirming = true }
                                .accessibilityLabel("Remove \(entry.title) shortcut")
                        }
                    }
                }
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle").fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.horizontal, 15).padding(.vertical, 13)
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(entry.title).font(.system(size: 14, weight: .bold))
            Text(entry.summary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var alternative: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Alternative to").foregroundStyle(.secondary)
            Text(entry.alternative)
        }.font(.callout)
    }

    private func action(_ route: DiscoverRoute, tool: DiscoverBuiltIn) -> some View {
        Button {
            if enabled {
                failure = nil
                Task {
                    do { try await library.open(route) }
                    catch { failure = error.localizedDescription }
                }
            } else { confirming = true }
        } label: {
            Text(enabled ? "Open" : "Enable").fontWeight(.semibold)
                .foregroundStyle(enabled ? UtilityStyle.accent : Color.black)
                .frame(width: 82, height: 32)
                .background(enabled ? UtilityStyle.peach.opacity(0.16) : Color(red: 1, green: 0.71, blue: 0.49),
                            in: Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain)
        .accessibilityLabel((enabled ? "Open " : "Enable ") + entry.title)
        .alert(enabled ? "Remove \(entry.title)?" : "Enable \(entry.title)?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button(enabled ? "Remove" : "Enable") {
                failure = nil
                library.shortcuts.set(route, enabled: !enabled)
            }
        } message: {
            Text(enabled ? "Remove this shortcut from My tools. Your settings stay in place." : tool.enableHint)
        }
    }

    private var tint: Color {
        switch entry.id {
        case "audio": Color(red: 0.85, green: 0.23, blue: 0.39)
        case "tiling": Color(red: 0.10, green: 0.63, blue: 0.60)
        case "bar", "storage": Color(red: 0.83, green: 0.39, blue: 0.20)
        case "capture", "markup": Color(red: 0.56, green: 0.38, blue: 0.85)
        default: Color(red: 0.17, green: 0.45, blue: 0.89)
        }
    }
}
