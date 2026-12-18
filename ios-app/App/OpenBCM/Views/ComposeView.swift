// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

/// Writes a message. "Senden" puts it into the outbox, which sends it at
/// once or as soon as the mailbox can be reached.
struct ComposeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var draft: Draft
    @State private var lifetime: String
    @State private var confirmClose = false
    @State private var alreadySent = false
    private let original: Draft

    @FocusState private var focus: Field?
    private enum Field { case to, subject, text }

    init(draft: Draft) {
        _draft = State(initialValue: draft)
        _lifetime = State(initialValue: draft.message.lifetime.map(String.init) ?? "")
        original = draft
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("An") {
                        TextField("DL1XYZ oder AMSAT @ DL", text: $draft.message.to)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .focused($focus, equals: .to)
                    }
                    LabeledContent("Titel") {
                        TextField("Worum geht es?", text: $draft.message.subject)
                            .focused($focus, equals: .subject)
                    }
                    if !draft.message.isPersonal && !draft.message.to.isEmpty {
                        LabeledContent("Lebensdauer") {
                            TextField("Tage", text: $lifetime)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                } footer: {
                    Text(hint)
                }

                Section {
                    TextEditor(text: $draft.message.text)
                        .frame(minHeight: 260)
                        .font(.body)
                        .focused($focus, equals: .text)
                } header: {
                    Text("Text")
                }

                if !model.isOnline {
                    Section {
                        Label("Keine Verbindung. Die Nachricht wartet im Postausgang und wird gesendet, sobald die Mailbox erreichbar ist.",
                              systemImage: "wifi.slash")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(draft.message.subject.isEmpty ? "Neue Nachricht" : draft.message.subject)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") {
                        if hasChanges { confirmClose = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        send()
                    } label: {
                        Label("Senden", systemImage: "paperplane.fill")
                    }
                    .disabled(!canSend)
                }
            }
            .confirmationDialog("Nachricht nicht senden?", isPresented: $confirmClose) {
                Button("Als Entwurf sichern") {
                    if !model.saveDraft(prepared(state: .draft)) { alreadySent = true; return }
                    dismiss()
                }
                Button("Verwerfen", role: .destructive) {
                    if model.drafts.contains(where: { $0.id == draft.id && $0.state != .sending && !$0.isSent }) {
                        model.deleteDraft(draft)
                    }
                    dismiss()
                }
            }
            .interactiveDismissDisabled(hasChanges)
            .alert("Schon gesendet", isPresented: $alreadySent) {
                Button("OK") { dismiss() }
            } message: {
                Text("Diese Nachricht wurde inzwischen aus dem Postausgang gesendet. Die Änderungen wurden nicht gesendet.")
            }
            .onDisappear { model.endEditing(draft.id) }
            .onAppear {
                model.beginEditing(draft.id)
                if draft.message.to.isEmpty { focus = .to } else if draft.message.subject.isEmpty { focus = .subject } else { focus = .text }
            }
        }
    }

    private var hint: String {
        if draft.message.to.isEmpty {
            return "Ein Rufzeichen schickt eine persönliche Nachricht, eine Rubrik mit Verteiler (z. B. AMSAT @ DL) ein Bulletin für alle."
        }
        return draft.message.isPersonal
            ? "Persönliche Nachricht an \(draft.message.to.uppercased())."
            : "Bulletin für alle. Ohne Lebensdauer gilt die Vorgabe der Mailbox."
    }

    private var hasChanges: Bool {
        draft.message != original.message || lifetime != (original.message.lifetime.map(String.init) ?? "")
    }

    private var canSend: Bool {
        !draft.message.to.trimmingCharacters(in: .whitespaces).isEmpty
            && !draft.message.subject.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func prepared(state: Draft.State) -> Draft {
        var d = draft
        d.message.to = d.message.to.trimmingCharacters(in: .whitespaces).uppercased()
        d.message.subject = d.message.subject.trimmingCharacters(in: .whitespaces)
        d.message.lifetime = d.message.isPersonal ? nil : Int(lifetime.trimmingCharacters(in: .whitespaces))
        d.state = state
        return d
    }

    private func send() {
        guard model.queue(prepared(state: .queued)) else {
            alreadySent = true
            return
        }
        dismiss()
    }
}
