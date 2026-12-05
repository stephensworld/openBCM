// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

/// Drafts, messages waiting to be sent, failed and recently sent ones.
struct OutboxView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: Draft?

    var body: some View {
        let all = model.currentDrafts
        let waiting = all.filter { if case .queued = $0.state { return true }; if case .sending = $0.state { return true }; return false }
        let failed = all.filter { if case .failed = $0.state { return true }; return false }
        let unclear = all.filter { if case .unclear = $0.state { return true }; return false }
        let drafts = all.filter { $0.state == .draft }
        let sent = all.filter(\.isSent)

        List {
            if !waiting.isEmpty {
                Section {
                    ForEach(waiting) { row($0) }
                } header: {
                    Text("Wird gesendet")
                } footer: {
                    Text(model.isOnline ? "Wird gesendet, sobald die Mailbox erreichbar ist." : "Keine Verbindung. Wird gesendet, sobald du wieder online bist.")
                }
            }
            if !unclear.isEmpty {
                Section {
                    ForEach(unclear) { row($0) }
                } header: {
                    Text("Unklar")
                } footer: {
                    Text("Die Antwort der Mailbox war nicht eindeutig. Bitte dort nachsehen und dann als gesendet markieren oder erneut senden. Die App sendet diese Nachrichten nicht von selbst noch einmal.")
                }
            }
            if !failed.isEmpty {
                Section("Nicht angenommen") {
                    ForEach(failed) { row($0) }
                }
            }
            if !drafts.isEmpty {
                Section("Entwürfe") {
                    ForEach(drafts) { row($0) }
                }
            }
            if !sent.isEmpty {
                Section("Gesendet (letzte 7 Tage)") {
                    ForEach(sent) { row($0) }
                }
            }
        }
        .overlay {
            if all.isEmpty {
                ContentUnavailableView("Postausgang leer", systemImage: "paperplane",
                                       description: Text("Neue Nachrichten schreibst du mit dem Stift oben in der Seitenleiste."))
            }
        }
        .navigationTitle("Postausgang")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.sendQueued() }
        .toolbar {
            if !waiting.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await model.sendQueued() }
                    } label: {
                        Label("Jetzt senden", systemImage: "arrow.up.circle")
                    }
                }
            }
        }
        .sheet(item: $editing) { draft in
            ComposeView(draft: draft)
        }
    }

    private func row(_ draft: Draft) -> some View {
        Button {
            if !draft.isSent, draft.state != .sending { editing = draft }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                statusIcon(draft.state)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(draft.message.to.isEmpty ? "(kein Empfänger)" : draft.message.to)
                            .font(.headline)
                        Spacer()
                        Text(draft.updated.formatted(date: .omitted, time: .shortened))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Text(draft.message.subject.isEmpty ? "(ohne Titel)" : draft.message.subject)
                        .font(.subheadline)
                        .lineLimit(1)
                    if case .failed(let text) = draft.state {
                        Text(text).font(.caption).foregroundStyle(.red)
                    }
                    if case .unclear(let text) = draft.state {
                        Text(text).font(.caption).foregroundStyle(.secondary)
                    }
                    if case .sent(let number, _) = draft.state, let number {
                        Text("Auf der Mailbox als Nummer \(number) gespeichert.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .foregroundStyle(.primary)
        }
        .contextMenu {
            if case .unclear = draft.state {
                Button {
                    model.markSent(draft)
                } label: {
                    Label("Als gesendet markieren", systemImage: "checkmark.circle")
                }
            }
            if draft.state.canResend {
                Button {
                    model.queue(draft)
                } label: {
                    Label("Erneut senden", systemImage: "arrow.clockwise")
                }
            }
            if draft.state != .sending {
                Button(role: .destructive) {
                    model.deleteDraft(draft)
                } label: {
                    Label("Löschen", systemImage: "trash")
                }
            }
        }
        .swipeActions {
            if draft.state != .sending {
                Button(role: .destructive) {
                    model.deleteDraft(draft)
                } label: {
                    Label("Löschen", systemImage: "trash")
                }
            }
            if case .unclear = draft.state {
                Button {
                    model.markSent(draft)
                } label: {
                    Label("Gesendet", systemImage: "checkmark")
                }
                .tint(.green)
            }
            if draft.state.canResend {
                Button {
                    model.queue(draft)
                } label: {
                    Label("Erneut", systemImage: "arrow.clockwise")
                }
                .tint(.accentColor)
            }
        }
    }

    @ViewBuilder private func statusIcon(_ state: Draft.State) -> some View {
        switch state {
        case .draft:
            Image(systemName: "doc.text").foregroundStyle(.secondary)
        case .queued:
            Image(systemName: "clock").foregroundStyle(.orange)
        case .sending:
            ProgressView()
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .unclear:
            Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
        case .sent:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        }
    }
}

/// Searches all messages stored on this device.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: MessageRef?
    @State private var query = ""

    var body: some View {
        let results = model.search(query)
        List(selection: $selection) {
            ForEach(results, id: \.ref) { message in
                NavigationLink(value: message.ref) {
                    MessageRow(item: MessageSummary(ref: message.ref, from: message.from, to: message.to,
                                                    at: message.at, date: message.date, subject: message.subject,
                                                    lines: message.lines),
                               showBoard: true)
                }
            }
        }
        .listStyle(.plain)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Titel, Rufzeichen oder Text")
        .overlay {
            if query.trimmingCharacters(in: .whitespaces).count < 2 {
                ContentUnavailableView("Gespeicherte Nachrichten durchsuchen", systemImage: "magnifyingglass",
                                       description: Text("Gesucht wird in den \(model.storedMessageCount) Nachrichten auf diesem Gerät, auch ohne Verbindung."))
            } else if results.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationTitle("Suchen")
        .navigationBarTitleDisplayMode(.inline)
    }
}
