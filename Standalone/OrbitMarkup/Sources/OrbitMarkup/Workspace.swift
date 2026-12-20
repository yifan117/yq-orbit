// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

private let iris = Color(red: 0.49, green: 0.33, blue: 0.9)

struct Workspace: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(spacing: 0) {
            if let file = editor.file {
                toolbar
                Divider()
                GeometryReader { area in
                    let zoom =
                        editor.zoom
                        ?? editor.fitScale(in: CGSize(width: area.size.width, height: area.size.height - 40))
                    VStack(spacing: 0) {
                        ScrollView([.horizontal, .vertical]) {
                            Artwork(editor: editor, file: file, zoom: zoom)
                                .frame(width: file.size.width * zoom, height: file.size.height * zoom)
                                .clipped()
                                .shadow(color: .black.opacity(0.17), radius: 11, y: 4)
                                .padding(28)
                                .frame(minWidth: area.size.width, minHeight: area.size.height - 40)
                        }
                        .background(Color.primary.opacity(0.055))
                        controls(zoom).padding(.vertical, 4).frame(maxWidth: .infinity)
                    }
                }
                Divider()
                HStack(spacing: 12) {
                    Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Text("\(file.pixels.width) × \(file.pixels.height) px")
                        .foregroundStyle(.secondary).fixedSize()
                    Spacer()
                    if editor.busy {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(editor.message ?? hint).foregroundStyle(.secondary)
                            .lineLimit(1).layoutPriority(1)
                    }
                }
                .font(.callout).padding(.horizontal, 18).frame(height: 40)
            } else {
                welcome
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(iris)
        .disabled(editor.busy)
    }

    private var hint: String {
        switch editor.tool {
        case .select:
            editor.selected == nil
                ? "Select a mark to edit it." : "Drag to move or resize. Delete removes the mark."
        case .highlight: "Drag over the detail you want to highlight."
        case .outline: "Drag a frame around a detail."
        case .redact: "Cover private details fully. Check the edges before export."
        }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 108, height: 108)
            Text("Review a screenshot").font(.system(size: 29, weight: .bold))
            Text(
                "Highlight details, outline an area or hide private text.\nExport a flattened PNG and keep your original intact."
            )
            .font(.system(size: 15)).foregroundStyle(.secondary)
            .multilineTextAlignment(.center).lineSpacing(4)
            if editor.busy {
                ProgressView().frame(height: 40)
            } else {
                Button(action: editor.choose) {
                    Label("Open image…", systemImage: "folder").padding(.horizontal, 10)
                }
                .controlSize(.large).buttonStyle(.borderedProminent).padding(.top, 5)
            }
            Text("PNG, JPEG or TIFF   ·   ⌘O").font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RadialGradient(
                colors: [iris.opacity(0.09), .clear], center: .center,
                startRadius: 0, endRadius: 390))
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button(action: editor.choose) {
                Image(systemName: "folder").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .accessibilityLabel("Open image")
            .help("Open image (⌘O)")
            Spacer()
            HStack(spacing: 2) {
                ForEach(Tool.allCases, id: \.self) { tool in
                    Button {
                        editor.tool = tool
                        editor.message = nil
                        if tool != .select { editor.selection = nil }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tool.symbol)
                                .foregroundStyle(color(tool))
                            Text(tool.rawValue)
                        }
                        .padding(.horizontal, 9).frame(height: 30)
                        .background(
                            editor.tool == tool ? iris.opacity(0.16) : .clear,
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(tool == editor.tool ? .isSelected : [])
                }
            }
            Divider().frame(height: 22)
            Button(action: editor.undo) { Image(systemName: "arrow.uturn.backward") }
                .disabled(!editor.history.canUndo).help("Undo (⌘Z)")
            Button(action: editor.redo) { Image(systemName: "arrow.uturn.forward") }
                .disabled(!editor.history.canRedo).help("Redo (⇧⌘Z)")
            Button(action: editor.delete) { Image(systemName: "trash") }
                .disabled(editor.selection == nil).help("Remove selected mark")
            Spacer()
            Button("Export copy…", action: editor.save).buttonStyle(.borderedProminent)
                .help("Export a flattened PNG (⌘S)")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18).frame(height: 60)
    }

    private func color(_ tool: Tool) -> Color {
        switch tool {
        case .select: iris
        case .outline: .orange
        case .highlight: .yellow
        case .redact: .primary
        }
    }

    private func controls(_ zoom: CGFloat) -> some View {
        HStack(spacing: 12) {
            Button(action: editor.zoomOut) {
                Image(systemName: "minus").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .accessibilityLabel("Zoom out")
            .help("Zoom out")
            Button {
                editor.zoom = 1
            } label: {
                Text(zoom, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }.help("Actual size")
            Button(action: editor.zoomIn) {
                Image(systemName: "plus").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .accessibilityLabel("Zoom in")
            .help("Zoom in")
            Divider().frame(height: 15)
            Button("Fit", action: editor.fit)
        }
        .buttonStyle(.plain).padding(.horizontal, 13).frame(height: 32)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
    }
}
