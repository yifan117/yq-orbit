// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026: refactored panel behaviour.

import AppKit
import SwiftUI

/// The scratchpad card: a slim header, named tabs, the plain-text editor and a
/// quiet footer with an on-demand formatted preview and file actions.
struct ScratchpadView: View {
    @ObservedObject private var service = ScratchpadService.shared
    @ObservedObject private var l10n = L10n.shared
    @AppStorage(DefaultsKey.scratchpadBackgroundOpacity) private var backgroundOpacity = 0.0
    @AppStorage(DefaultsKey.scratchpadTextSize) private var storedTextSize = ScratchpadSupport.defaultTextSize
    @State private var copied = false
    @State private var dialog: ScratchpadDialog?
    @State private var renameDraft = ""

    @State private var hoveredPadID: UUID?

    private var text: ScratchpadFeatureStrings { FeatureStrings.scratchpad(l10n.language) }
    private var isEmpty: Bool { service.text.isEmpty }
    private var textSize: CGFloat { CGFloat(ScratchpadSupport.sanitizedTextSize(storedTextSize)) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                tabBar
            }
            .background(LinearGradient(colors: [UtilityStyle.peach.opacity(0.12), .clear],
                                       startPoint: .leading, endPoint: .trailing))
            if service.saveFailed {
                Label(text.saveFailed, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 6)
            }
            editor
            if service.marksExpanded, !service.isPreviewing { formatBar }
            footer
        }
        .frame(minWidth: 280, minHeight: 220)
        .background {
            ZStack {
                HUDBackdrop(cornerRadius: 14)
                Color(nsColor: .windowBackgroundColor)
                    .opacity(ScratchpadSupport.sanitizedBackgroundOpacity(backgroundOpacity))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .overlay(ScratchpadResizeOverlay())
        .alert(dialogTitle, isPresented: dialogIsPresented) {
            switch dialog {
            case .rename(let pad):
                TextField(pad.name, text: $renameDraft)
                Button(text.cancel, role: .cancel) { dismissDialog() }
                Button(text.saveName) {
                    service.renamePad(pad.id, to: renameDraft)
                    dismissDialog()
                }
            case .close(let pad):
                Button(text.cancel, role: .cancel) { dismissDialog() }
                Button(text.closePad, role: .destructive) {
                    _ = service.closePad(pad.id)
                    dismissDialog()
                }
            case nil:
                EmptyView()
            }
        } message: {
            if case .close(let pad) = dialog {
                Text(String(format: text.deletePadMessageFormat, pad.name))
            }
        }
        .onChange(of: service.keyboardCloseSelectedPadSerial) { _, _ in
            guard let selectedPad else { return }
            requestClose(selectedPad)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(service.pads) { pad in
                            tabButton(pad)
                                .id(pad.id)
                        }
                    }
                    .padding(.vertical, 3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onAppear {
                    guard let selected = service.selectedPadID else { return }
                    proxy.scrollTo(selected, anchor: .center)
                }
                .onChange(of: service.selectedPadID) { _, selected in
                    guard let selected else { return }
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(selected, anchor: .center)
                    }
                }
            }

            Button {
                service.createPad(defaultName: text.pageTitle)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(OrbitPress())
            .disabled(!service.canCreatePad)
            .help(service.canCreatePad
                ? text.newPad
                : String(format: text.padLimitFormat, ScratchpadDocument.maximumPadCount))
            .accessibilityLabel(text.newPad)

            Menu {
                if let selectedPad {
                    Button(text.renamePad) { presentRename(selectedPad) }
                    Button(text.closePad, role: .destructive) { requestClose(selectedPad) }
                        .disabled(!service.canClosePad)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            // A borderless Menu takes every point its row can spare on macOS
            // 15, which left the tab strip beside it stuck at its old width
            // while the window grew and cut tab names for no reason (issue
            // #569). Pinned to its label, the strip gets the rest of the row.
            .fixedSize()
            .help(text.padActions)
            .accessibilityLabel(text.padActions)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.45)
        }
    }

    private func tabButton(_ pad: ScratchpadPad) -> some View {
        let selected = service.selectedPadID == pad.id
        let isHovered = hoveredPadID == pad.id
        let showClose = service.canClosePad && (isHovered || selected)
        return Button {
            service.selectPad(pad.id)
        } label: {
            HStack(spacing: 4) {
                Text(pad.name)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if showClose {
                    Button {
                        requestClose(pad)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.secondary)
                            .frame(width: 14, height: 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(OrbitPress())
                    .help(text.closePad)
                    .accessibilityLabel(text.closePad)
                }
            }
                .padding(.leading, 8)
                .padding(.trailing, showClose ? 4 : 8)
                .frame(minWidth: 46, maxWidth: 130)
                .frame(height: 24)
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected ? UtilityStyle.accent.opacity(0.16) : Color.clear)
                }
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(OrbitPress())
        .onHover { hovering in
            if hovering {
                hoveredPadID = pad.id
            } else if hoveredPadID == pad.id {
                hoveredPadID = nil
            }
        }
        .contextMenu {
            Button(text.renamePad) { presentRename(pad) }
            Button(text.closePad, role: .destructive) { requestClose(pad) }
                .disabled(!service.canClosePad)
        }
        .accessibilityLabel(pad.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var selectedPad: ScratchpadPad? {
        service.pads.first(where: { $0.id == service.selectedPadID })
    }

    private var dialogTitle: String {
        switch dialog {
        case .rename: return text.renamePad
        case .close: return text.closePad
        case nil: return ""
        }
    }

    private var dialogIsPresented: Binding<Bool> {
        Binding(
            get: { dialog != nil },
            set: { if !$0 { dismissDialog() } }
        )
    }

    private func presentRename(_ pad: ScratchpadPad) {
        renameDraft = pad.name
        dialog = .rename(pad)
        service.setModalInteractionActive(true)
    }

    private func requestClose(_ pad: ScratchpadPad) {
        guard service.canClosePad else { return }
        if !ScratchpadSupport.requiresCloseConfirmation(pad) {
            _ = service.closePad(pad.id)
        } else {
            dialog = .close(pad)
            service.setModalInteractionActive(true)
        }
    }

    private func dismissDialog() {
        dialog = nil
        service.setModalInteractionActive(false)
    }

    private var header: some View {
        HStack(spacing: 8) {
            OrbitHeading(title: text.pageTitle, symbol: "square.and.pencil", compact: true)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .overlay(ScratchpadDragHandle())
            Button {
                service.togglePin()
            } label: {
                Image(systemName: service.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(OrbitPress())
            .foregroundStyle(service.isPinned ? UtilityStyle.accent : Color.secondary)
            .help(service.isPinned ? text.closeOnClickOutside : text.keepOpen)
            .accessibilityLabel(service.isPinned ? text.closeOnClickOutside : text.keepOpen)
            Button {
                ScratchpadService.shared.hide()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(OrbitPress())
            .help(l10n.s.menuClose)
            .accessibilityLabel(l10n.s.menuClose)
        }
        .padding(.trailing, 12)
        .frame(height: 34)
    }

    /// The editor's text inset, shared with the placeholder overlay below
    /// so the two cannot be moved independently.
    private static let editorInset = NSSize(width: 7, height: 2)

    private var editor: some View {
        ZStack {
            PlainTextEditor(text: $service.text,
                            fontSize: textSize,
                            textColor: .labelColor,
                            textContainerInset: Self.editorInset,
                            usesFindBar: true,
                            completesTaskBoxes: true,
                            continuesLists: true,
                            onCommandReturn: { service.togglePreview() },
                            isActive: !service.isPreviewing,
                            onCreate: { view in
                                PlainTextEditor.trackDocument(in: view, text: service.$text) { [service] in service.selectedPadID }
                                service.registerTextView(view)
                            })
                .opacity(service.isPreviewing ? 0 : 1)
                .allowsHitTesting(!service.isPreviewing)
                .accessibilityHidden(service.isPreviewing)
                .overlay(alignment: .topLeading) {
                    if isEmpty, !service.isPreviewing {
                        // NSTextView has no placeholder of its own; this sits at
                        // the exact spot of the first line and never takes clicks.
                        Text(text.placeholder)
                            .font(.system(size: textSize))
                            .foregroundStyle(.tertiary)
                            .padding(.leading,
                                     Self.editorInset.width + PlainTextEditor.lineFragmentPadding)
                            .padding(.top, Self.editorInset.height)
                            .allowsHitTesting(false)
                    }
                }

            if service.isPreviewing {
                MarkdownPreview(source: service.text,
                                baseSize: textSize,
                                taskStates: (done: text.taskDone, notDone: text.taskNotDone),
                                document: { [service] in service.previewDocument },
                                isCurrent: { [service, id = service.selectedPadID] in
                                    service.isPreviewing && service.selectedPadID == id
                                },
                                onToggleTask: { service.toggleTask(box: $0) })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var formatBar: some View {
        ScratchpadFormatBar(style: .pad)
            .padding(.horizontal, 12)
            .frame(height: 30)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            // Outside the disabled group below: an empty pad is exactly where
            // someone reaches for a heading, and the chip is how they find one.
            footerButton("textformat", text.formatMarks,
                         tint: service.marksExpanded ? .accentColor : nil) {
                withAnimation(.easeOut(duration: 0.15)) { service.toggleMarks() }
            }
            .disabled(service.isPreviewing)

            Group {
                footerButton(service.isPreviewing ? "pencil" : "eye",
                             service.isPreviewing ? text.editText : text.previewFormatting,
                             tint: service.isPreviewing ? .accentColor : nil) {
                    service.togglePreview()
                }
                footerButton(copied ? "checkmark" : "doc.on.doc",
                         copied ? text.copied : text.copyAll,
                         tint: copied ? .green : nil) {
                service.copyAll()
                withAnimation(.easeOut(duration: 0.15)) { copied = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    withAnimation(.easeOut(duration: 0.2)) { copied = false }
                }
            }
            footerButton("square.and.arrow.down", text.exportAction) {
                service.exportText(suggestedName:
                    ScratchpadSupport.exportFileName(title: service.selectedPadName, date: Date()))
            }
                Spacer()
                footerButton("trash", text.clearAction) {
                    service.clear()
                }
            }
            .disabled(isEmpty)
            .opacity(isEmpty ? 0.5 : 1)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
    }

    private func footerButton(_ symbol: String,
                              _ label: String,
                              tint: Color? = nil,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(OrbitPress())
        .help(label)
        .accessibilityLabel(label)
    }
}

private enum ScratchpadDialog {
    case rename(ScratchpadPad)
    case close(ScratchpadPad)
}

/// A transparent strip over the header that moves the whole panel when
/// dragged; everything below it stays free for text selection.
private struct ScratchpadDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragHandleView {
        DragHandleView()
    }

    func updateNSView(_ nsView: DragHandleView, context: Context) {}

    final class DragHandleView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

/// An invisible border overlay that gives the borderless panel generous resize
/// hitboxes on all four edges and corners, keeps the resize cursors visible,
/// and enforces the minimum pad size during interactive dragging.
private struct ScratchpadResizeOverlay: NSViewRepresentable {
    func makeNSView(context: Context) -> ResizeBorderOverlayView {
        ResizeBorderOverlayView()
    }

    func updateNSView(_ nsView: ResizeBorderOverlayView, context: Context) {}

    final class ResizeBorderOverlayView: NSView {
        private let borderThickness: CGFloat = 6
        private let cornerSize: CGFloat = 12

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            let inner = bounds.insetBy(dx: cornerSize, dy: cornerSize)
            guard bounds.width > 2 * cornerSize, bounds.height > 2 * cornerSize else { return }
            for x in [CGFloat.zero, bounds.maxX - borderThickness] {
                addCursorRect(NSRect(x: x, y: cornerSize, width: borderThickness, height: inner.height),
                              cursor: .resizeLeftRight)
            }
            for y in [bounds.maxY - borderThickness, CGFloat.zero] {
                addCursorRect(NSRect(x: cornerSize, y: y, width: inner.width, height: borderThickness),
                              cursor: .resizeUpDown)
            }
            for y in [bounds.maxY - cornerSize, CGFloat.zero] {
                for x in [CGFloat.zero, bounds.maxX - cornerSize] {
                    addCursorRect(NSRect(x: x, y: y, width: cornerSize, height: cornerSize),
                                  cursor: .resizeLeftRight)
                }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            return bounds.contains(local) && resizeEdge(at: local) != nil ? self : nil
        }

        // A corner simply activates both axes. Resolve the wider corner
        // regions first so a press and the ensuing drag agree at the seams.
        private struct ResizeEdge {
            enum Side { case low, high }
            let horizontal: Side?
            let vertical: Side?

            func frame(from start: NSRect, anchor: NSPoint, mouse: NSPoint) -> NSRect {
                func resize(_ side: Side?, _ origin: inout CGFloat, _ length: inout CGFloat,
                            minimum: CGFloat, delta: CGFloat) {
                    switch side {
                    case .low:
                        let travel = min(length - minimum, delta)
                        origin += travel
                        length -= travel
                    case .high: length = max(minimum, length + delta)
                    case nil: break
                    }
                }
                var origin = start.origin
                var size = start.size
                resize(horizontal, &origin.x, &size.width, minimum: 280, delta: mouse.x - anchor.x)
                resize(vertical, &origin.y, &size.height, minimum: 220, delta: mouse.y - anchor.y)
                return NSRect(origin: origin, size: size)
            }
        }

        private func resizeEdge(at point: NSPoint) -> ResizeEdge? {
            func horizontal(_ margin: CGFloat) -> ResizeEdge.Side? {
                if point.x <= margin { return .low }
                return point.x >= bounds.width - margin ? .high : nil
            }
            func vertical(_ margin: CGFloat) -> ResizeEdge.Side? {
                if point.y >= bounds.height - margin { return .high }
                return point.y <= margin ? .low : nil
            }
            if let x = horizontal(cornerSize), let y = vertical(cornerSize) {
                return ResizeEdge(horizontal: x, vertical: y)
            }
            if let x = horizontal(borderThickness) { return ResizeEdge(horizontal: x, vertical: nil) }
            return vertical(borderThickness).map { ResizeEdge(horizontal: nil, vertical: $0) }
        }

        override func mouseDown(with event: NSEvent) {
            guard let host = window, let edge = resizeEdge(at: convert(event.locationInWindow, from: nil)) else {
                return super.mouseDown(with: event)
            }
            let start = host.frame
            let anchor = NSEvent.mouseLocation
            while let next = host.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]),
                  next.type != .leftMouseUp {
                host.setFrame(edge.frame(from: start, anchor: anchor, mouse: NSEvent.mouseLocation),
                              display: true, animate: false)
            }
        }
    }
}

/// A selectable native preview. NSTextView keeps Markdown links interactive in
/// the nonactivating scratchpad panel, where SwiftUI's Text link handling does
/// not receive clicks reliably.
/// Shared with the island's page, which shows the same formatted reading.
struct MarkdownPreview: NSViewRepresentable {
    let source: String
    var baseSize: CGFloat = PlainTextEditor.defaultFontSize
    /// How a task's checkbox tells VoiceOver it is done or not.
    let taskStates: (done: String, notDone: String)
    var document: () -> (text: String, editor: NSTextView?)
    let isCurrent: () -> Bool
    /// Called with the text offset of the box whose checkbox is clicked; the
    /// owner edits the text, and the preview follows from it.
    var onToggleTask: ((Int) -> Void)?

    func makeNSView(context: Context) -> NSScrollView {
        // The same text view `scrollableTextView()` makes, as the subclass that
        // answers a click on a checkbox and points its cursor at it.
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let textView = TaskPreviewTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        textView.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = textView
        connect(textView, to: context.coordinator)
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isEditable = false
        textView.allowsUndo = true
        textView.isSelectable = true
        textView.isRichText = true
        textView.textContainerInset = NSSize(width: 7, height: 2)
        textView.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor]
        context.coordinator.show(source, base: baseSize, taskStates: taskStates, in: textView)
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? TaskPreviewTextView else { return }
        connect(textView, to: context.coordinator)
        context.coordinator.show(source, base: baseSize, taskStates: taskStates, in: textView)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func connect(_ view: TaskPreviewTextView, to coordinator: Coordinator) {
        coordinator.documentUndo = { [document] in document().editor?.undoManager }
        view.onToggleTask = { [weak view, source, document, isCurrent, onToggleTask] box in
            // Different tabs can have identical text. A pending click belongs
            // only to the note whose preview is still open.
            guard let view, view.window != nil, isCurrent() else { return }
            view.focusForUndo()
            // A tab change or undo can reach the editor before the preview
            // redraws. Only apply offsets to the exact source we rendered.
            let (text, editor) = document()
            guard (source as NSString).isEqual(to: text),
                  (source as NSString).isEqual(to: editor?.string ?? text) else { return }
            onToggleTask?(box)
        }
        coordinator.onToggleTask = view.onToggleTask
    }

    /// Where a list item's text starts, which is where the items nested under
    /// it start. `indented` marks an item placed by paragraph indents, a task
    /// or an item under one, rather than by the leading spaces bullets use.
    private struct ListLevel {
        let column: CGFloat
        let indented: Bool
    }

    private static func rendered(_ blocks: [ScratchpadMarkdownBlock],
                                 base: CGFloat,
                                 taskStates: (done: String, notDone: String)) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var levels = [ListLevel]()
        var previous: ScratchpadMarkdownBlock?
        for block in blocks {
            if let previous {
                let continues = previous.containerID.map { $0 == block.containerID } ?? false
                if !continues { levels.removeAll(keepingCapacity: true) }
                result.append(NSAttributedString(string: continues ? "\n" : "\n\n"))
            }
            result.append(rendered(block, base: base, taskStates: taskStates, levels: &levels))
            previous = block
        }
        return result
    }

    private static func rendered(_ block: ScratchpadMarkdownBlock,
                                 base: CGFloat,
                                 taskStates: (done: String, notDone: String),
                                 levels: inout [ListLevel]) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        var font = NSFont.systemFont(ofSize: base)
        var color = NSColor.labelColor
        var prefix = ""
        var marker = ""
        var listDepth = 0
        var checkbox: (checked: Bool, box: Int)?
        let boxSize = base + 3
        var text = block.text
        text.presentationIntent = nil

        switch block.kind {
        case .heading(let level):
            // Steps above the body rather than fixed points, so the
            // document keeps its shape at whatever size the pad is set to.
            let size: CGFloat = base + (level == 1 ? 5 : (level == 2 ? 3 : 1))
            font = .systemFont(ofSize: size, weight: .semibold)
        case .unorderedListItem(let depth):
            listDepth = depth
            marker = "• "
        case .taskListItem(let depth, let checked, let box):
            listDepth = depth
            checkbox = (checked, box)
            if checked { color = .secondaryLabelColor }
        case .orderedListItem(let ordinal, let depth):
            listDepth = depth
            marker = "\(ordinal). "
        case .quote(let depth):
            prefix = String(repeating: "  ", count: depth - 1) + "▏ "
            color = .secondaryLabelColor
        case .code:
            // A point under the body, as inline code is, since monospace
            // reads larger than the system face at the same size.
            font = .monospacedSystemFont(ofSize: base - 1, weight: .regular)
        case .thematicBreak:
            text = AttributedString(String(repeating: "─", count: 24))
            color = .secondaryLabelColor
        case .paragraph:
            break
        }

        // A list inside a quote keeps the quote's bar and colour ahead of
        // its own marker.
        let quote = block.quoteDepth > 0 ? String(repeating: "  ", count: block.quoteDepth - 1) + "▏ " : ""
        if block.quoteDepth > 0 { color = .secondaryLabelColor }
        var quoteGap: CGFloat = 0
        if listDepth > 0 {
            func width(_ string: String) -> CGFloat { (string as NSString).size(withAttributes: [.font: font]).width }
            let ancestors = listDepth - 1
            let quoteWidth = width(quote)
            // Retain the shared ancestry. Missing parents still contribute
            // a bullet's worth of space when Markdown skips a level.
            if levels.count > ancestors {
                levels.removeLast(levels.count - ancestors)
            } else if levels.count < ancestors {
                let step = width("  ")
                var column = levels.last?.column ?? quoteWidth
                let hanging = levels.last?.indented ?? false
                for _ in levels.count..<ancestors {
                    column += step
                    levels.append(ListLevel(column: column, indented: hanging))
                }
            }

            let hanging = checkbox != nil || levels.last?.indented == true
            let textColumn: CGFloat
            if hanging {
                let start = max(quoteWidth, levels.last?.column ?? 0)
                let advance = checkbox == nil ? width(marker) : boxSize + width(" ")
                textColumn = start + advance
                paragraph.headIndent = checkbox == nil ? start : textColumn
                if quote.isEmpty {
                    paragraph.firstLineHeadIndent = start
                } else {
                    quoteGap = start - quoteWidth
                }
                prefix = quote + marker
            } else {
                prefix = quote + String(repeating: "  ", count: ancestors) + marker
                textColumn = width(prefix)
            }
            levels.append(ListLevel(column: textColumn, indented: hanging))
        }

        let result = NSMutableAttributedString()
        if !prefix.isEmpty {
            result.append(NSAttributedString(string: prefix, attributes: [
                .font: font,
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph
            ]))
            // The quote's bar stays at the line's start, so a nested item
            // in a quote reaches its column by widening the space after it.
            if quoteGap > 0 {
                result.addAttribute(.kern, value: quoteGap,
                                    range: NSRange(location: (quote as NSString).length - 1, length: 1))
            }
        }

        let content = NSMutableAttributedString(attributedString: NSAttributedString(text))
        let fullRange = NSRange(location: 0, length: content.length)
        content.removeAttribute(NSAttributedString.Key("NSPresentationIntent"), range: fullRange)
        content.addAttributes([
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ], range: fullRange)
        if block.kind == .code {
            content.addAttribute(.backgroundColor,
                                 value: NSColor.labelColor.withAlphaComponent(0.07),
                                 range: fullRange)
        }
        if let checkbox {
            // The glyph is a link, so a click on it reaches the coordinator.
            let attachment = TaskBoxAttachment(checked: checkbox.checked, size: boxSize,
                                               description: checkbox.checked ? taskStates.done : taskStates.notDone)
            let box = NSMutableAttributedString(attachment: attachment)
            box.append(NSAttributedString(string: " "))
            box.addAttributes([
                .font: font,
                .paragraphStyle: paragraph,
                .link: URL(string: "\(ScratchpadSupport.taskScheme)://\(checkbox.box)") as Any
            ], range: NSRange(location: 0, length: box.length))
            result.append(box)
            if case .taskListItem(_, true, _) = block.kind {
                content.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: fullRange)
            }
        }
        applyInlineFormatting(to: content, baseFont: font)
        result.append(content)
        return result
    }

    private static func applyInlineFormatting(to content: NSMutableAttributedString,
                                              baseFont: NSFont) {
        // Many runs share the same style. Resolve fonts once per distinct
        // combination and apply all attributes together to each run.
        var styles: [UInt: [NSAttributedString.Key: Any]] = [:]
        let span = NSRange(location: 0, length: content.length)
        content.enumerateAttribute(.inlinePresentationIntent, in: span) { value, range, _ in
            guard let key = (value as? NSNumber)?.uintValue else { return }
            if let cached = styles[key] {
                content.addAttributes(cached, range: range)
                return
            }
            let intent = InlinePresentationIntent(rawValue: key)
            var attributes: [NSAttributedString.Key: Any] = [:]
            var face = baseFont
            if intent.contains(.code) {
                face = .monospacedSystemFont(ofSize: max(9, baseFont.pointSize - 1), weight: .regular)
                attributes[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.07)
            }
            if intent.contains(.stronglyEmphasized) {
                face = NSFontManager.shared.convert(face, toHaveTrait: .boldFontMask)
            }
            if intent.contains(.emphasized) {
                face = NSFontManager.shared.convert(face, toHaveTrait: .italicFontMask)
            }
            attributes[.font] = face
            if intent.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            styles[key] = attributes
            content.addAttributes(attributes, range: range)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onToggleTask: ((Int) -> Void)?
        var documentUndo: (() -> UndoManager?)?

        func undoManager(for view: NSTextView) -> UndoManager? { documentUndo?() }

        /// What the reading was last drawn from. Every render makes new
        /// checkbox attachments, and two attachments never compare equal, so
        /// the drawn text cannot tell an unchanged reading from a new one;
        /// replacing it on every view update would drop its selection.
        private struct Preview: Equatable {
            let blocks: [ScratchpadMarkdownBlock]
            let base: CGFloat
            let done: String
            let notDone: String
        }
        private var lastSource: NSString?
        private var shown: Preview?

        func show(_ source: String, base: CGFloat, taskStates: (done: String, notDone: String),
                  in textView: NSTextView,
                  parse: (String) -> [ScratchpadMarkdownBlock] = ScratchpadSupport.markdownPreview) {
            // Task offsets use UTF-16. Retain the exact spelling even if
            // a new parse produces an identical visual representation.
            let reuse = lastSource?.isEqual(to: source) == true
            let blocks = (reuse ? shown?.blocks : nil) ?? parse(source)
            lastSource = source as NSString
            let next = Preview(blocks: blocks, base: base, done: taskStates.done, notDone: taskStates.notDone)
            let needsRedraw = next != shown
            shown = next
            guard needsRedraw else { return }
            textView.textStorage?.setAttributedString(MarkdownPreview.rendered(blocks, base: base, taskStates: taskStates))
        }

        func textView(_ textView: NSTextView,
                      clickedOnLink link: Any,
                      at charIndex: Int) -> Bool {
            guard let url = link as? URL else { return false }
            if url.scheme == ScratchpadSupport.taskScheme {
                if let box = url.host.flatMap(Int.init) { onToggleTask?(box) }
                return true
            }
            return NSWorkspace.shared.open(url)
        }
    }
}

/// A task's checkbox as Notes draws its checklist: an empty ring, filled
/// with the accent colour and a check once the task is done. The system
/// colours resolve as the box is drawn, so it follows the light or dark
/// appearance, and `description` names which of the two it is.
final class TaskBoxAttachment: NSTextAttachment {
    let checked: Bool

    init(checked: Bool, size: CGFloat, description: String) {
        self.checked = checked
        super.init(data: nil, ofType: nil)
        // A palette lays a colour's alpha over the ring's own, which leaves
        // tertiary label at a faint 7%; hierarchical draws it as Notes does.
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(checked
                ? NSImage.SymbolConfiguration(paletteColors: [.white, .controlAccentColor])
                : NSImage.SymbolConfiguration(hierarchicalColor: .tertiaryLabelColor))
        let symbol = NSImage(systemSymbolName: checked ? "checkmark.circle.fill" : "circle",
                             accessibilityDescription: description)?
            .withSymbolConfiguration(configuration)
        symbol?.isTemplate = false
        image = symbol
        bounds = CGRect(x: 0, y: -(size * 0.2), width: size, height: size)
    }

    required init?(coder: NSCoder) { nil }
}

/// The preview's text view: a click on a checkbox toggles its task, and the
/// pointer over one becomes a hand, as over any button of the island.
final class TaskPreviewTextView: NSTextView {
    var onToggleTask: ((Int) -> Void)?

    // The hidden editor gives up focus when preview opens. Keep Undo and
    // Redo on its document without taking focus from another field.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusForUndo()
    }

    func focusForUndo() {
        guard let window, window.isKeyWindow, window.firstResponder === window else { return }
        window.makeFirstResponder(self)
    }

    private var pointerArea: NSTrackingArea?
    /// Kept while their boxes stay, so the one VoiceOver is on lives on.
    private var boxElements: [Int: BoxElement] = [:]
    /// A link element of the text view asks the view for its children to
    /// answer its own attributes, so that inner call gets the plain list.
    private var listingChildren = false

    /// A task's checkbox as VoiceOver meets it: named by its task, valued by
    /// whether it is done, and pressed as a click on it is.
    private final class BoxElement: NSAccessibilityElement {
        weak var view: TaskPreviewTextView?
        var box = 0
        var character = 0

        init(view: TaskPreviewTextView) {
            self.view = view
            super.init()
            setAccessibilityRole(.checkBox)
            setAccessibilityParent(view)
            setAccessibilityElement(true)
        }

        override func accessibilityFrame() -> NSRect {
            view?.firstRect(forCharacterRange: NSRange(location: character, length: 1), actualRange: nil) ?? .zero
        }

        override func accessibilityPerformPress() -> Bool {
            guard let toggle = view?.onToggleTask else { return false }
            toggle(box)
            return true
        }
    }

    /// The text view offers a box only as a link named by the attachment's
    /// object replacement character, so the box's link leaves the children
    /// and the box stands there as a checkbox of its own.
    override func accessibilityChildren() -> [Any]? {
        let children = super.accessibilityChildren() ?? []
        guard !listingChildren, let storage = textStorage else { return children }
        listingChildren = true
        defer { listingChildren = false }
        let text = storage.string as NSString
        let previous = boxElements
        var live = [Int: BoxElement]()
        var ordered = [BoxElement]()
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let task = value as? TaskBoxAttachment,
                  let offset = Self.taskOffset(in: storage, at: range.location) else { return }
            let element = previous[offset] ?? BoxElement(view: self)
            let end = text.paragraphRange(for: range).upperBound
            let label = text.substring(with: NSRange(range.upperBound..<end))
            element.character = range.location
            element.box = offset
            element.setAccessibilityLabel(label.trimmingCharacters(in: .whitespacesAndNewlines))
            element.setAccessibilityValue(task.checked ? 1 : 0)
            element.setAccessibilityValueDescription(task.image?.accessibilityDescription)
            if live[offset] == nil { live[offset] = element }
            ordered.append(element)
        }
        boxElements = live
        let ordinary = children.filter { child in
            let link = (child as? NSAccessibilityElement)?.accessibilityURL()
            return link?.scheme != ScratchpadSupport.taskScheme
        }
        return ordinary + ordered
    }

    private static func taskOffset(in storage: NSTextStorage, at index: Int) -> Int? {
        guard let url = storage.attribute(.link, at: index, effectiveRange: nil) as? URL,
              url.scheme == ScratchpadSupport.taskScheme else { return nil }
        return url.host.flatMap(Int.init)
    }

    /// The text offset of the box whose checkbox is under `point`.
    private func taskBox(at point: NSPoint) -> Int? {
        guard let layout = layoutManager, let container = textContainer, let storage = textStorage,
              storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let inContainer = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let glyph = layout.glyphIndex(for: inContainer, in: container, fractionOfDistanceThroughGlyph: nil)
        guard glyph < layout.numberOfGlyphs,
              layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(inContainer)
        else { return nil }
        return Self.taskOffset(in: storage, at: layout.characterIndexForGlyph(at: glyph))
    }

    override func mouseDown(with event: NSEvent) {
        if let box = taskBox(at: convert(event.locationInWindow, from: nil)) {
            onToggleTask?(box)
        } else {
            super.mouseDown(with: event)
        }
    }

    /// NSTextView puts its text cursor back on every move over selectable
    /// text, past any cursor rect, so the pointer is set here instead, as the
    /// pointer moves and when it enters.
    private func pointer(for event: NSEvent) -> Bool {
        guard taskBox(at: convert(event.locationInWindow, from: nil)) != nil else { return false }
        NSCursor.pointingHand.set()
        return true
    }

    override func cursorUpdate(with event: NSEvent) {
        if !pointer(for: event) { super.cursorUpdate(with: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        if !pointer(for: event) { super.mouseMoved(with: event) }
    }

    /// AppKit asks again whenever the view's geometry changes, so the area
    /// added last time goes before the next one, or they pile up and each
    /// pointer move runs the hit test once per area.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }
}
