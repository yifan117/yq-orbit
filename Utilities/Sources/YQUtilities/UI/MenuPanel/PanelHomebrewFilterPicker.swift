// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: use one sizing decision for measurement and focus transfer.

import AppKit
import SwiftUI

enum PanelHomebrewFilter: Int, CaseIterable {
    case all, cask, formula
}

struct PanelHomebrewFilterPicker: View {
    @Binding var selection: PanelHomebrewFilter
    let strings: Strings
    let totalCount: Int
    let caskCount: Int
    let formulaCount: Int

    var body: some View {
        let labels = PanelHomebrewFilter.allCases.map { filter in
            switch filter {
            case .all: return "\(strings.homebrewAll) \(totalCount)"
            case .cask: return "\(strings.homebrewCasks) \(caskCount)"
            case .formula: return "\(strings.homebrewFormulas) \(formulaCount)"
            }
        }
        FilterControl(labels: labels, title: strings.homebrewInstalled, selection: $selection)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FilterControl: NSViewRepresentable {
    let labels: [String]
    let title: String
    @Binding var selection: PanelHomebrewFilter

    func makeNSView(context: Context) -> Control {
        Control(labels: labels, selection: $selection)
    }

    func updateNSView(_ control: Control, context: Context) {
        control.update(labels: labels, title: title, selection: $selection,
                       enabled: context.environment.isEnabled)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Control, context: Context) -> CGSize? {
        nsView.size(forWidth: proposal.width)
    }

    final class Control: NSView {
        private let segments: NSSegmentedControl
        private let radios: NSStackView
        private let buttons: [NSButton]
        private var labels: [String]
        private var segmentSize: CGSize
        private var selection: Binding<PanelHomebrewFilter>

        private static func makeSegments(_ labels: [String]) -> NSSegmentedControl {
            let control = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: nil, action: nil)
            control.controlSize = .small
            control.segmentDistribution = .fit
            control.selectedSegmentBezelColor = NSColor(UtilityStyle.peach)
            control.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            return control
        }

        init(labels: [String], selection: Binding<PanelHomebrewFilter>) {
            self.labels = labels
            self.selection = selection
            segments = Self.makeSegments(labels)
            segmentSize = segments.intrinsicContentSize
            buttons = labels.map { title in
                let button = NSButton(radioButtonWithTitle: title, target: nil, action: nil)
                button.controlSize = .small
                return button
            }
            radios = NSStackView(views: buttons)
            super.init(frame: .zero)
            radios.orientation = .vertical
            radios.alignment = .leading
            radios.spacing = 2
            radios.setAccessibilityElement(true)
            radios.setAccessibilityRole(.radioGroup)
            segments.target = self
            segments.action = #selector(chooseSegment)
            for (index, button) in buttons.enumerated() {
                button.tag = index
                button.target = self
                button.action = #selector(chooseRadio(_:))
            }
        }

        required init?(coder: NSCoder) { nil }

        func update(labels: [String], title: String, selection: Binding<PanelHomebrewFilter>, enabled: Bool) {
            self.selection = selection
            if self.labels != labels {
                self.labels = labels
                // The mounted control can report its previous intrinsic width after setLabel.
                segmentSize = Self.makeSegments(labels).intrinsicContentSize
                for (index, label) in labels.enumerated() {
                    segments.setLabel(label, forSegment: index)
                    buttons[index].title = label
                }
                needsLayout = true
            }
            segments.setAccessibilityLabel(title)
            radios.setAccessibilityLabel(title)
            let selected = selection.wrappedValue.rawValue
            if segments.selectedSegment != selected { segments.selectedSegment = selected }
            segments.isEnabled = enabled
            for button in buttons {
                button.state = button.tag == selected ? .on : .off
                button.isEnabled = enabled
            }
        }

        private func fits(_ width: CGFloat) -> Bool { width >= segmentSize.width }

        func size(forWidth proposed: CGFloat?) -> CGSize {
            guard let width = proposed, width.isFinite else { return segmentSize }
            let content = fits(width) ? segmentSize : radios.fittingSize
            return CGSize(width: width, height: content.height)
        }

        override func layout() {
            super.layout()
            if fits(bounds.width) {
                display(segments, size: segmentSize, replacing: radios, focus: segments)
            } else {
                let selected = buttons[selection.wrappedValue.rawValue]
                display(radios, size: bounds.size, replacing: segments, focus: selected)
            }
        }

        private func display(_ view: NSView, size: CGSize, replacing previous: NSView, focus: NSView) {
            view.frame = NSRect(origin: .zero, size: size)
            guard view.superview == nil else { return }
            addSubview(view)
            // Transfer focus only when the outgoing control owns it.
            if previous.superview === self, let responder = window?.firstResponder as? NSView,
               responder === previous || responder.isDescendant(of: previous) {
                window?.makeFirstResponder(focus)
            }
            previous.removeFromSuperview()
            if let window, !window.autorecalculatesKeyViewLoop { window.recalculateKeyViewLoop() }
        }

        @objc private func chooseSegment() {
            if let filter = PanelHomebrewFilter(rawValue: segments.selectedSegment) { selection.wrappedValue = filter }
        }

        @objc private func chooseRadio(_ button: NSButton) {
            if let filter = PanelHomebrewFilter(rawValue: button.tag) { selection.wrappedValue = filter }
        }
    }
}
