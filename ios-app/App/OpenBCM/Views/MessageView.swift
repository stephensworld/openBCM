// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

/// How the text of a message is set.
enum TextFont: String, CaseIterable, Identifiable {
    case automatic, proportional, monospaced
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "Automatisch"
        case .proportional: return "Normal"
        case .monospaced: return "Festbreite"
        }
    }
}

struct MessageView: View {
    @Environment(AppModel.self) private var model
    let ref: MessageRef
    var onErased: () -> Void = {}
    /// Opens a list: the board or the distribution area of this message.
    var onOpen: (ListKind) -> Void = { _ in }

    @State private var message: Message?
    @State private var composing: Draft?
    @State private var confirmErase = false
    @State private var eraseError: String?
    @State private var error: String?
    @State private var loading = false
    @AppStorage("textFont") private var textFont = TextFont.automatic
    @AppStorage("textSize") private var textSize = 16.0
    @AppStorage("wrapLines") private var wrapLines = true
    @AppStorage("classicView") private var classicView = false
    /// Technical details open by default; folding is remembered.
    @AppStorage("detailsOpen") private var detailsOpen = true

    var body: some View {
        Group {
            if let message {
                content(message)
            } else if let error {
                ContentUnavailableView {
                    Label("Nicht geladen", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Erneut versuchen") { Task { await load(force: true) } }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView("Nachricht wird geladen …")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task { await load(force: false) }
        .sheet(item: $composing) { draft in
            ComposeView(draft: draft)
        }
        .confirmationDialog("Nachricht löschen", isPresented: $confirmErase, titleVisibility: .visible) {
            if let message, model.mayErase(message) {
                Button("Auf der Mailbox löschen", role: .destructive) {
                    Task { await erase() }
                }
            }
            Button("Nur auf diesem Gerät ausblenden") {
                model.hide(ref)
                onErased()
            }
        } message: {
            Text(eraseHint)
        }
        .alert("Löschen fehlgeschlagen", isPresented: Binding(get: { eraseError != nil }, set: { if !$0 { eraseError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(eraseError ?? "")
        }
    }

    private var eraseHint: String {
        if let message, model.canErase(message) {
            return "Auf der Mailbox gelöscht ist sie für niemanden mehr lesbar. Ausgeblendet verschwindet sie nur bei dir."
        }
        if model.hasSysop {
            return "Als Sysop löschst du sie auf der Mailbox für alle. Ausgeblendet verschwindet sie nur bei dir."
        }
        return "Fremde Nachrichten kannst du nur ausblenden. Auf der Mailbox löschen geht mit einem Sysop-Passwort (Einstellungen)."
    }

    private func erase() async {
        do {
            _ = try await model.erase(ref)
            onErased()
        } catch {
            eraseError = AppModel.describe(error)
        }
    }

    private func answer(_ message: OutgoingMessage) {
        composing = model.newDraft(message)
    }

    private func load(force: Bool) async {
        if !force, let cached = model.cachedMessage(ref) {
            message = cached
            // Stored by offline sync: it is read now. Messages stored
            // without attachment information are looked at again.
            if cached.attachments == nil, model.isOnline {
                if let fresh = try? await model.message(ref) { message = fresh }
            } else {
                model.opened(ref)
            }
            return
        }
        loading = true
        defer { loading = false }
        do {
            message = try await model.message(ref, force: force)
            error = nil
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    // MARK: Content

    private func content(_ m: Message) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if classicView {
                    classicHeader(m)
                } else {
                    Text(m.subject.isEmpty ? "(ohne Titel)" : m.subject)
                        .font(.title2.bold())
                        .textSelection(.enabled)

                    header(m)
                    details(m)
                }

                Divider()

                if !m.body.isEmpty || m.files.isEmpty {
                    bodyText(m)
                }

                ForEach(m.files, id: \.path) { file in
                    AttachmentView(file: file, message: m)
                }


            }
            .padding()
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .refreshable { await load(force: true) }
    }

    private func header(_ m: Message) -> some View {
        HStack(alignment: .center, spacing: 14) {
            CallsignAvatar(callsign: m.from, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(m.from).font(.headline)
                    if let name = m.senderName, !name.isEmpty {
                        Text(name).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 6) {
                    Text("an")
                        .foregroundStyle(.secondary)
                    if let target = target(of: m) {
                        Button {
                            onOpen(target)
                        } label: {
                            BoardTag(name: m.to)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(target == .mailbox ? "Öffnet dein Postfach" : "Öffnet die Rubrik \(m.to)")
                    } else {
                        BoardTag(name: m.to)
                    }
                    if !m.at.isEmpty && !isDistributionArea(m) {
                        Text("@\(m.at)").foregroundStyle(.secondary)
                    } else if !m.at.isEmpty {
                        Button {
                            onOpen(.distribution(m.at.uppercased()))
                        } label: {
                            Text("@\(m.at)").foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Zeigt alle Nachrichten mit dem Verteiler \(m.at)")
                    }
                }
                .font(.subheadline)
                Text("Eingespielt: \(ShortDate.stored(m))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func bodyText(_ m: Message) -> some View {
        let mono = classicView || textFont == .monospaced || (textFont == .automatic && m.prefersMonospace)
        let text = Text(m.body.isEmpty ? " " : m.body)
            .font(.system(size: mono ? textSize * 0.9 : textSize, design: mono ? .monospaced : .default))
            .lineSpacing(mono ? 1 : 3)
            .textSelection(.enabled)
        if mono && !wrapLines {
            ScrollView(.horizontal) {
                text.fixedSize(horizontal: true, vertical: false)
            }
        } else {
            text.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func details(_ m: Message) -> some View {
        // Above the text, open by default; can be folded, and stays so.
        DisclosureGroup(isExpanded: $detailsOpen) {
            VStack(alignment: .leading, spacing: 8) {
                detailRow("Nummer", "\(m.ref.board) \(m.ref.number)")
                detailRow("Eingespielt (Ortszeit)", ShortDate.stored(m))
                if let lines = m.lines, let bytes = m.bytes {
                    detailRow("Umfang", "\(lines) Zeilen, \(bytes) Bytes")
                }
                if let lifetime = m.lifetime {
                    detailRow("Lebensdauer", "\(lifetime) Tage")
                }
                ForEach(Array(m.headers.enumerated()), id: \.offset) { _, field in
                    detailRow(field.name, field.value)
                }
                if !m.routing.isEmpty {
                    detailRow("Weiterleitung", m.routing.joined(separator: "\n"))
                }
            }
            .padding(.top, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Technische Angaben")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
        }
        .tint(.secondary)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .font(.subheadline)
    }

    private func detailRow(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if loading && message != nil {
                ProgressView()
            }
            Menu {
                Picker("Schrift", selection: $textFont) {
                    ForEach(TextFont.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Zeilen umbrechen", isOn: $wrapLines)
                ControlGroup {
                    Button {
                        textSize = max(11, textSize - 1)
                    } label: {
                        Label("Kleiner", systemImage: "textformat.size.smaller")
                    }
                    Button {
                        textSize = min(30, textSize + 1)
                    } label: {
                        Label("Größer", systemImage: "textformat.size.larger")
                    }
                }
            } label: {
                Label("Darstellung", systemImage: "textformat.size")
            }
            if message != nil {
                Button(role: .destructive) {
                    confirmErase = true
                } label: {
                    Label("Löschen", systemImage: "trash")
                }
            }
            if let message {
                ShareLink(item: shareText(message), subject: Text(message.subject)) {
                    Label("Teilen", systemImage: "square.and.arrow.up")
                }
                if model.current?.isGuest == false {
                    Menu {
                        Button {
                            answer(.reply(to: message, quote: true))
                        } label: {
                            Label("Antworten mit Zitat", systemImage: "arrowshape.turn.up.left")
                        }
                        Button {
                            answer(.reply(to: message, quote: false))
                        } label: {
                            Label("Antworten", systemImage: "arrowshape.turn.up.left")
                        }
                        if message.ref.board != model.current?.callsign {
                            Button {
                                answer(.comment(on: message, quote: false))
                            } label: {
                                Label("In \(message.to) kommentieren", systemImage: "text.bubble")
                            }
                        }
                        if model.canErase(message) {
                            Divider()
                            Button(role: .destructive) {
                                confirmErase = true
                            } label: {
                                Label("Löschen", systemImage: "trash")
                            }
                        }
                    } label: {
                        Label("Antworten", systemImage: "arrowshape.turn.up.left")
                    } primaryAction: {
                        answer(.reply(to: message, quote: true))
                    }
                }
            }
        }
    }

    /// The header as the terminal shows it: the mailbox's first line with the
    /// time it stored the message, every field it sent and the forwarding
    /// lines, in a fixed-width font.
    private func classicHeader(_ m: Message) -> some View {
        var lines = m.headers.map { "\($0.name): \($0.value)" }
        if lines.isEmpty {
            lines = ["From: \(m.from)", "To  : \(m.to) @ \(m.at)", "Title: \(m.subject)"]
        }
        lines.insert(m.titleLine, at: 0)
        // The first line is in UTC there: add the local time.
        if m.storedAt != nil {
            lines.insert("Eingespielt: \(ShortDate.stored(m)) (Ortszeit)", at: 1)
        }
        lines += m.routing
        return VStack(alignment: .leading, spacing: 6) {
            callButton(m.from)
            Text(lines.joined(separator: "\n"))
                .font(.system(size: max(11, textSize - 3), design: .monospaced))
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The sender's callsign on blue, as in the mailbox's web view; a tap
    /// offers to write to them.
    @ViewBuilder
    private func callButton(_ call: String) -> some View {
        let label = Text(call)
            .font(.system(size: max(12, textSize - 2), weight: .semibold, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(Color.accentColor)
        if model.current?.isGuest == false, !call.isEmpty {
            Menu {
                Button {
                    composing = model.newDraft(OutgoingMessage(to: call, subject: "", text: ""))
                } label: {
                    Label("Nachricht an \(call) schreiben", systemImage: "square.and.pencil")
                }
            } label: {
                label
            }
            .accessibilityHint("Nachricht an \(call) schreiben")
        } else {
            label
        }
    }

    /// Where a tap on the recipient leads: the board of a bulletin, the
    /// own mailbox for own mail, nothing for mail to someone else.
    private func target(of m: Message) -> ListKind? {
        let to = m.to.uppercased()
        if to == model.current?.callsign.uppercased() { return .mailbox }
        return model.isBoard(to) ? .board(to) : nil
    }

    /// `@FFL` of a bulletin is a distribution area; `@DB0FFL.#BAY.DEU` of
    /// personal mail is the recipient's home mailbox.
    private func isDistributionArea(_ m: Message) -> Bool {
        model.isBoard(m.to) && (try? BoxClient.checkedName(m.at)) != nil
    }

    private func shareText(_ m: Message) -> String {
        "\(m.from) > \(m.to) @ \(m.at)\n\(ShortDate.stored(m))\n\(m.subject)\n\n\(m.body)"
    }
}
