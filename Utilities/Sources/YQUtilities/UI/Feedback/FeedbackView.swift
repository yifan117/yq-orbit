// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026: refactored panel behaviour.

import SwiftUI

struct FeedbackView: View {
    let onClose: () -> Void

    @ObservedObject private var l10n = L10n.shared
    @State private var kind: FeedbackKind
    @State private var message = ""
    @State private var includeDiagnostics = false
    @State private var isSending = false
    @State private var wasSent = false
    @State private var errorMessage: String?

    private let diagnostics = FeedbackDiagnostics.current()

    init(initialKind: FeedbackKind = .bug, onClose: @escaping () -> Void) {
        _kind = State(initialValue: initialKind)
        self.onClose = onClose
    }

    private var strings: FeedbackStrings { FeatureStrings.feedback(l10n.language) }
    private var count: Int { message.utf16.count }
    private var canSend: Bool {
        let trimmedCount = message.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
        return trimmedCount >= 10 && count <= 2_000 && !isSending
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if wasSent {
                sentView
            } else {
                form
            }
        }
        .frame(width: 600, height: 650)
        .tint(UtilityStyle.accent)
    }

    private var header: some View {
        HStack(spacing: 12) {
            UtilityLogo().frame(width: 32, height: 32)
            Text(strings.windowTitle)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
            Spacer()
            Button(strings.done, action: onClose)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(UtilityStyle.peach.opacity(0.07))
    }

    private func category(_ choice: FeedbackKind, title: String, symbol: String) -> some View {
        Button {
            kind = choice
        } label: {
            HStack {
                OrbitHeading(title: title, symbol: symbol, compact: true, active: choice == kind)
                Spacer(minLength: 0)
                if choice == kind {
                    Image(systemName: "checkmark").foregroundStyle(UtilityStyle.accent)
                }
            }
            .padding(10)
            .orbitSelection(kind == choice)
        }
        .buttonStyle(OrbitPress())
        .accessibilityAddTraits(kind == choice ? .isSelected : [])
    }

    private var form: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 10) {
                        category(.bug, title: strings.bugTitle, symbol: "ladybug")
                        category(.feature, title: strings.featureTitle, symbol: "lightbulb")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(strings.messageLabel).font(.headline)
                            Spacer()
                            Text(String(format: strings.charactersFormat, count))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(count > 2_000 ? .red : .secondary)
                        }
                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $message)
                                .font(.body)
                                .scrollContentBackground(.hidden)
                                .padding(6)
                            if message.isEmpty {
                                Text(kind == .bug ? strings.bugPlaceholder : strings.featurePlaceholder)
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 11)
                                    .padding(.top, 6)
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(minHeight: 145)
                        .orbitPane()
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        OrbitHeading(title: strings.whatSentTitle, symbol: "eye", compact: true)
                        Label(strings.whatSentBasic, systemImage: "text.alignleft")
                        Toggle(strings.includeDiagnostics, isOn: $includeDiagnostics)
                            .toggleStyle(OrbitPreferenceSwitch())
                        Text(strings.includeDiagnosticsCaption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if includeDiagnostics {
                            Label(strings.whatSentDiagnostics, systemImage: "info.circle")
                            diagnosticsPreview
                                .padding(.leading, 26)
                        }
                        Divider()
                        Label(strings.privacyNote, systemImage: "hand.raised")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Label(strings.retentionNote, systemImage: "clock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .orbitPane()
                }
                .padding(24)
            }

            Divider()
            HStack(spacing: 12) {
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                Spacer()
                if isSending {
                    ProgressView()
                        .controlSize(.small)
                    Text(strings.sending)
                        .foregroundStyle(.secondary)
                }
                Button(strings.sendButton) { send() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!canSend)
                    .keyboardShortcut(.return, modifiers: [.command])
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .onChange(of: message) { oldValue, newValue in
            let limited = Self.limit(newValue, fallback: oldValue)
            if newValue.utf16.count > 2_000 { message = limited }
            if errorMessage != nil { errorMessage = nil }
        }
    }

    private var diagnosticsPreview: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
            diagnosticRow(AppInfo.name, "\(diagnostics.appVersion) (\(diagnostics.appBuild))")
            diagnosticRow("macOS", diagnostics.macOS)
            if let model = diagnostics.macModel { diagnosticRow("Mac", model) }
            diagnosticRow(l10n.s.languageLabel, diagnostics.language)
            diagnosticRow(l10n.s.betaBadgeLabel, diagnostics.isBeta ? "✓" : "○")
            diagnosticRow(strings.diagnosticsChannelLabel,
                          diagnostics.updateChannel.replacingOccurrences(of: "-", with: " ").capitalized)
        }
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
    }

    private func diagnosticRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.tertiary)
            Text(value).textSelection(.enabled)
        }
    }

    private var sentView: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 54))
                .foregroundStyle(.green)
            Text(strings.sentTitle)
                .font(.title2.weight(.semibold))
            Text(strings.sentCaption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
            Button(strings.done, action: onClose)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    // The server counts UTF-16 units. Back up to the preceding Character
    // boundary when the limit falls inside an emoji or a combining sequence.
    private static func limit(_ value: String, fallback: String) -> String {
        let units = value.utf16
        guard var end = units.index(units.startIndex, offsetBy: 2_000, limitedBy: units.endIndex),
              end != units.endIndex else { return value }
        while end != units.startIndex {
            if let boundary = end.samePosition(in: value) { return String(value[..<boundary]) }
            units.formIndex(before: &end)
        }
        return fallback
    }

    private func send() {
        guard canSend else { return }
        isSending = true
        errorMessage = nil
        Task {
            defer { isSending = false }
            do {
                let report = includeDiagnostics ? diagnostics : nil
                try await FeedbackService.shared.submit(kind: kind, message: message, diagnostics: report)
            } catch {
                errorMessage = submissionErrorText(error)
                return
            }
            wasSent = true
            message = ""
        }
    }

    private func submissionErrorText(_ error: Error) -> String {
        switch error {
        case FeedbackError.rateLimited: return strings.rateLimitError
        case FeedbackError.unavailable: return strings.unavailableError
        default: return strings.genericError
        }
    }
}
