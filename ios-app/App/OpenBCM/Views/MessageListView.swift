// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

struct MessageListView: View {
    @Environment(AppModel.self) private var model
    let kind: ListKind
    @Binding var selection: MessageRef?
    @State private var search = ""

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
                    MessageRow(item: item, showBoard: showsBoard, unread: model.isUnread(item))
                }
            }
            if !items.isEmpty {
                UpdatedFooter(date: model.updated(kind))
            }
        }
        .listStyle(.plain)
        .overlay { placeholder(isEmpty: items.isEmpty) }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Titel oder Rufzeichen")
        .refreshable { await model.load(kind, force: true) }
        .task(id: kind) { await model.load(kind) }
        .toolbar {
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
        case .new: return "Neu"
        case .mailbox: return "Postfach"
        case .board(let name): return name
        case .distribution(let area): return "@" + area
        case .outbox: return "Postausgang"
        case .search: return "Suchen"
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
