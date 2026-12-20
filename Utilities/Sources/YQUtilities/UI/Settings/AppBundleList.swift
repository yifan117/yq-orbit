// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import SwiftUI

/// Resolve each display name once. The shared picker uses identity for
/// equal names, while the other lists retain their source order for ties.
@MainActor
enum SettingsAppOrder {
    static func byName<S: Sequence>(_ ids: S, breakTies: Bool = false) -> [String] where S.Element == String {
        let entries = ids.map { (id: $0, title: InstalledApps.name(for: $0)) }
        return entries.sorted { left, right in
            switch left.title.localizedCaseInsensitiveCompare(right.title) {
            case .orderedAscending: return true
            case .orderedSame: return breakTies && left.id < right.id
            case .orderedDescending: return false
            }
        }.map { $0.id }
    }
}

/// The "apps this feature treats differently" block four Settings pages carry:
/// a disclosure row with a count, one line per app with its icon and a minus
/// button, an add button that opens the app picker, and a caption underneath.
///
/// Those pages differ only in where the list is kept, what a row shows next to
/// the name and which apps the picker offers, so that is what they pass in.
/// It stays a single quiet row while nothing is listed and comes up open when
/// the feature already has entries, so a page with several of these never
/// turns into a wall of lists (issues #358, #423).
struct AppBundleList<Accessory: View>: View {
    let title: String
    let symbol: String
    let caption: String
    let addTitle: String
    let removeLabel: String
    /// The listed bundle identifiers in any order; rows are sorted by name.
    let bundleIDs: [String]
    /// Whether the picker reaches every app instead of only the installed
    /// ones: it browses Applications and offers what is running as well.
    let reachesEveryApp: Bool
    /// Whether a program that is not packaged as an app may be added. Only the
    /// lists whose feature can recognize one at runtime pass this (issue #1009).
    let acceptsExecutables: Bool
    let onAdd: (String) -> Void
    let onRemove: (String) -> Void
    let accessory: (String) -> Accessory

    @State private var isExpanded: Bool
    @State private var showingAppPicker = false

    init(symbol: String = "app.dashed", title: String,
         caption: String,
         addTitle: String,
         removeLabel: String,
         bundleIDs: [String],
         reachesEveryApp: Bool = false,
         acceptsExecutables: Bool = false,
         onAdd: @escaping (String) -> Void,
         onRemove: @escaping (String) -> Void,
         @ViewBuilder accessory: @escaping (String) -> Accessory) {
        self.symbol = symbol
        self.title = title
        self.caption = caption
        self.addTitle = addTitle
        self.removeLabel = removeLabel
        self.bundleIDs = bundleIDs
        self.reachesEveryApp = reachesEveryApp
        self.acceptsExecutables = acceptsExecutables
        self.onAdd = onAdd
        self.onRemove = onRemove
        self.accessory = accessory
        _isExpanded = State(initialValue: !bundleIDs.isEmpty)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(sortedBundleIDs, id: \.self) { bundleID in
                HStack(spacing: 9) {
                    Image(nsImage: InstalledApps.icon(for: bundleID))
                        .resizable()
                        .frame(width: 22, height: 22)
                    if let location = InstalledApps.location(for: bundleID) {
                        // Path identities all display the file's own name —
                        // every bundled runtime is "java" (issue #1009) — so
                        // the directory is what tells the rows apart. Sibling
                        // runtimes share a long common prefix and differ in
                        // the middle or tail, so the head is what truncation
                        // must drop: cutting the middle would hide exactly
                        // the component that differs.
                        VStack(alignment: .leading, spacing: 1) {
                            Text(InstalledApps.name(for: bundleID))
                                .lineLimit(1)
                            Text(location)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        .help(bundleID)
                    } else {
                        Text(InstalledApps.name(for: bundleID))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    accessory(bundleID)
                    Button {
                        onRemove(bundleID)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(OrbitPress())
                    .accessibilityLabel(removeLabel)
                }
                .padding(8).orbitPane(radius: 10)
            }

            Button {
                showingAppPicker = true
            } label: {
                Label(addTitle, systemImage: "plus")
            }
            .controlSize(.small)
            // Rows inside a disclosure group center themselves; the button
            // belongs under the list it adds to.
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack {
                OrbitHeading(title: title, symbol: symbol, compact: true)
                Spacer()
                if !bundleIDs.isEmpty { OrbitCount(value: bundleIDs.count) }
            }
        }
        .sheet(isPresented: $showingAppPicker) {
            appPickerSheet
        }
    }

    private var sortedBundleIDs: [String] {
        SettingsAppOrder.byName(bundleIDs, breakTies: true)
    }

    private var appPickerSheet: some View {
        let listed = Set(bundleIDs)
        func dismissPicker() { showingAppPicker = false }

        // A running app may already have an identity. Resolve files only as
        // a fallback and enforce the same policy on both selection paths.
        func select(_ url: URL, explicitIdentity: String? = nil) {
            dismissPicker()
            guard let identity = explicitIdentity ?? MouseAppExceptionSupport.pickedIdentity(for: url),
                  acceptsExecutables || !MouseAppExceptionSupport.isExecutablePathIdentity(identity) else { return }
            onAdd(identity)
        }

        return AppPickerView(canBrowseApplications: reachesEveryApp,
                             acceptsExecutables: acceptsExecutables,
                             onCancel: dismissPicker,
                             onSelect: { select($0) },
                             onSelectApp: { select($0.url, explicitIdentity: $0.explicitIdentity) }) {
            InstalledApps.installedBundleApplications(excluding: listed,
                                                       includeRunningApplications: reachesEveryApp,
                                                       acceptsExecutables: acceptsExecutables)
        }
    }
}

extension AppBundleList where Accessory == EmptyView {
    init(symbol: String = "app.dashed", title: String,
         caption: String,
         addTitle: String,
         removeLabel: String,
         bundleIDs: [String],
         reachesEveryApp: Bool = false,
         acceptsExecutables: Bool = false,
         onAdd: @escaping (String) -> Void,
         onRemove: @escaping (String) -> Void) {
        self.init(symbol: symbol, title: title,
                  caption: caption,
                  addTitle: addTitle,
                  removeLabel: removeLabel,
                  bundleIDs: bundleIDs,
                  reachesEveryApp: reachesEveryApp,
                  acceptsExecutables: acceptsExecutables,
                  onAdd: onAdd,
                  onRemove: onRemove,
                  accessory: { _ in EmptyView() })
    }
}
