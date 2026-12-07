// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

struct MessageListView: View {
    @Environment(AppModel.self) private var model
    let kind: ListKind
    @Binding var selection: MessageRef?
    @State private var search = ""
    @State private var pendingErase: MessageSummary?
    @State private var confirmEraseRead = false
    @State private var eraseError: String?
    @State private var composing: Draft?
    @AppStorage("classicView") private var classicView = false

    var body: some View {
        let items = filtered
        List(selection: $selection) {
            if let error = model.error(kind), !items.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            ForEach(items) { item in
                NavigationLink(value: item.ref) {
                    if classicView {
                        ClassicRow(item: item, unread: model.isUnread(item))
                    } else {
                        MessageRow(item: item, showBoard: showsBoard, unread: model.isUnread(item))
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        pendingErase = item
                    } label: {
                        Label("Löschen", systemImage: "trash")
                    }
                }
                .contextMenu {
                    Button(role: .destructive) {
                        pendingErase = item
                    } label: {
                        Label("Löschen", systemImage: "trash")
                    }
                }
            }
            if !items.isEmpty {
                UpdatedFooter(date: model.updated(kind))
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, classicView ? 22 : 44)
        .overlay { placeholder(isEmpty: items.isEmpty) }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .contentMargins(.bottom, 80, for: .scrollContent)
        .searchable(text: $search, prompt: "Titel oder Rufzeichen")
        .refreshable { await model.load(kind, force: true) }
        .task(id: kind) { await model.load(kind) }
        .confirmationDialog("Nachricht löschen",
                            isPresented: Binding(get: { pendingErase != nil }, set: { if !$0 { pendingErase = nil } }),
                            titleVisibility: .visible, presenting: pendingErase) { item in
            if model.mayErase(item) {
                Button("Auf der Mailbox löschen", role: .destructive) {
                    Task { await erase(item) }
                }
            }
            Button("Nur auf diesem Gerät ausblenden") {
                model.hide(item.ref)
                if selection == item.ref { selection = nil }
            }
        } message: { item in
            Text(model.canErase(item)
                 ? "„\(item.subject)“"
                 : model.hasSysop
                 ? "„\(item.subject)“: Auf der Mailbox löschst du sie als Sysop."
                 : "„\(item.subject)“: Fremde Nachrichten auf der Mailbox löschen geht nur mit Sysop-Passwort (Einstellungen).")
        }
        .confirmationDialog("Gelesene Nachrichten löschen?", isPresented: $confirmEraseRead, titleVisibility: .visible) {
            Button("\(model.readMails.count) gelesene löschen", role: .destructive) {
                Task { await eraseRead() }
            }
        } message: {
            Text("Alle schon gelesenen Nachrichten in deinem Postfach werden auf der Mailbox gelöscht.")
        }
        .alert("Löschen fehlgeschlagen", isPresented: Binding(get: { eraseError != nil }, set: { if !$0 { eraseError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(eraseError ?? "")
        }
        .sheet(item: $composing) { draft in
            ComposeView(draft: draft)
        }
        .toolbar {
            if let recipient = composeRecipient {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        composing = model.newDraft(OutgoingMessage(to: recipient, subject: "", text: ""))
                    } label: {
                        Label("Neue Nachricht", systemImage: "square.and.pencil")
                    }
                }
            }
            if kind == .mailbox && !model.readMails.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        confirmEraseRead = true
                    } label: {
                        Label("Gelesene löschen", systemImage: "trash")
                    }
                }
            }
            if model.isLoading(kind) {
                ToolbarItem(placement: .topBarTrailing) { ProgressView() }
            }
            if let key = favoriteKey {
                ToolbarItem(placement: .topBarTrailing) {
                    let favorite = model.isFavorite(key)
                    Button {
                        model.setFavorite(key, !favorite)
                    } label: {
                        Label(favorite ? "Aus Favoriten entfernen" : "Zu Favoriten",
                              systemImage: favorite ? "star.fill" : "star")
                    }
                }
            }
            if case .board(let name) = kind {
                ToolbarItem(placement: .topBarTrailing) {
                    let on = model.isOffline(name)
                    Button {
                        model.setOffline(name, !on)
                    } label: {
                        Label(on ? "Nicht mehr offline" : "Offline verfügbar",
                              systemImage: on ? "arrow.down.circle.fill" : "arrow.down.circle")
                    }
                }
            }
        }
    }

    private func erase(_ item: MessageSummary) async {
        do {
            _ = try await model.erase(item.ref)
            if selection == item.ref { selection = nil }
        } catch {
            eraseError = AppModel.describe(error)
        }
    }

    private func eraseRead() async {
        do {
            _ = try await model.eraseReadMails()
            selection = nil
        } catch {
            eraseError = AppModel.describe(error)
        }
    }

    /// Writing is offered in the own mailbox (empty recipient) and in a
    /// board (to that board); not for guests.
    private var composeRecipient: String? {
        guard model.current?.isGuest == false else { return nil }
        switch kind {
        case .mailbox: return ""
        case .board(let name): return name
        default: return nil
        }
    }

    private var showsBoard: Bool {
        switch kind {
        case .new, .distribution: return true
        default: return false
        }
    }

    /// What the star pins: `WXCAM` or `@FFL`.
    private var favoriteKey: String? {
        switch kind {
        case .board(let name): return name
        case .distribution(let area): return "@" + area
        default: return nil
        }
    }

    private var title: String {
        switch kind {
        case .new: return "Neueste Bulletins"
        case .mailbox: return "Postfach"
        case .board(let name): return name
        case .distribution(let area): return "@" + area
        case .outbox: return "Postausgang"
        case .search: return "Suchen"
        case .system(let page): return page.title
        case .sysop: return "Sysop"
        }
    }

    private var filtered: [MessageSummary] {
        let all = model.list(kind)
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.subject.localizedCaseInsensitiveContains(query)
                || $0.from.localizedCaseInsensitiveContains(query)
                || $0.to.localizedCaseInsensitiveContains(query)
        }
    }

    @ViewBuilder private func placeholder(isEmpty: Bool) -> some View {
        if isEmpty {
            if model.isLoading(kind) {
                ProgressView("Wird geladen …")
            } else if let error = model.error(kind) {
                ContentUnavailableView {
                    Label("Nicht geladen", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Erneut versuchen") {
                        Task { await model.load(kind, force: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if !search.isEmpty {
                ContentUnavailableView.search(text: search)
            } else if model.updated(kind) != nil {
                ContentUnavailableView("Keine Nachrichten", systemImage: "tray",
                                       description: Text(kind == .mailbox
                                                         ? "Dein Postfach ist leer."
                                                         : "Hier liegt gerade nichts."))
            }
        }
    }
}

struct MessageRow: View {
    let item: MessageSummary
    let showBoard: Bool
    var unread = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CallsignAvatar(callsign: item.from)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    if unread {
                        Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                            .accessibilityLabel("Ungelesen")
                    }
                    Text(item.from)
                        .font(.headline)
                    Spacer(minLength: 8)
                    Text(ShortDate.text(item.date, time: item.time))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(displaySubject)
                    .font(.subheadline)
                    .fontWeight(unread ? .semibold : .regular)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if showBoard {
                        BoardTag(name: item.ref.board)
                    }
                    if !item.at.isEmpty {
                        Text("@\(item.at)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if item.hasAttachment {
                        Image(systemName: "paperclip")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Anhang")
                    }
                    Spacer()
                    if let size = sizeText {
                        Text(size)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var displaySubject: String {
        var s = item.subject
        for prefix in ["(BIN) ", "(7+) "] where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
        return s.isEmpty ? "(ohne Titel)" : s
    }

    private var sizeText: String? {
        if let lines = item.lines { return lines == 1 ? "1 Zeile" : "\(lines) Zeilen" }
        if let size = item.size {
            if let bytes = Int(size) { return bytes >= 1024 ? "\(bytes / 1024) kB" : "\(bytes) B" }
            return size.uppercased().hasSuffix("K") ? "\(size.dropLast()) kB" : size
        }
        return nil
    }
}

/// One message as the mailbox lists it in the terminal:
/// `  96  DF4JH  > BILDER   04.05.26    2 #999 @DB0FFL WWA 2026 Hunter`
struct ClassicRow: View {
    let item: MessageSummary
    var unread = false

    var body: some View {
        Text(Self.styled(item, unread: unread))
            .font(.system(.footnote, design: .monospaced))
            .fontWeight(unread ? .semibold : .regular)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.vertical, 1)
            .accessibilityLabel("\(item.from) an \(item.to), \(item.subject)")
    }

    /// The line with the sender's callsign on a blue background, as in the
    /// mailbox's web view.
    static func styled(_ item: MessageSummary, unread: Bool) -> AttributedString {
        var text = AttributedString(line(item, unread: unread))
        let call = item.from.trimmingCharacters(in: .whitespaces)
        if !call.isEmpty, let range = text.range(of: call) {
            text[range].backgroundColor = Color.accentColor.opacity(0.18)
            text[range].foregroundColor = Color.accentColor
        }
        return text
    }

    static func line(_ item: MessageSummary, unread: Bool) -> String {
        func pad(_ s: String, _ n: Int) -> String {
            s.count >= n ? s : s + String(repeating: " ", count: n - s.count)
        }
        func left(_ s: String, _ n: Int) -> String {
            s.count >= n ? s : String(repeating: " ", count: n - s.count) + s
        }
        let number = left(String(item.ref.number), 5) + (unread ? ")" : " ")
        let date = item.date.map(ClassicRow.formatter.string(from:)) ?? pad("", 8)
        let size = left(item.size ?? item.lines.map(String.init) ?? "", 5)
        let life = item.lifetime.map { " #\($0)" } ?? ""
        let at = item.at.isEmpty ? "" : " @" + item.at
        return "\(number) \(pad(item.from, 6)) > \(pad(item.to, 8)) \(date) \(size)\(life)\(at) \(item.subject)"
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "dd.MM.yy"
        return f
    }()
}
