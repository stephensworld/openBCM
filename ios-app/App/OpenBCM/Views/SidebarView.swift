// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: ListKind?
    @State private var showingSettings = false
    @State private var composing: Draft?
    @State private var boardFilter = ""

    private var isGuest: Bool { model.current?.isGuest ?? true }

    var body: some View {
        List(selection: $selection) {
            Section {
                NavigationLink(value: ListKind.new) {
                    Label("Neu", systemImage: "sparkles")
                }
                if !isGuest {
                    NavigationLink(value: ListKind.mailbox) {
                        Label("Postfach", systemImage: "tray.full")
                    }
                    .badge(model.unreadCount)
                    NavigationLink(value: ListKind.outbox) {
                        Label("Postausgang", systemImage: "paperplane")
                    }
                    .badge(model.outboxCount)
                }
                NavigationLink(value: ListKind.search) {
                    Label("Suchen", systemImage: "magnifyingglass")
                }
            } footer: {
                if isGuest {
                    Text("Als Gast kannst du lesen, aber nicht schreiben.")
                }
            }

            Section {
                if model.content.boards.isEmpty {
                    boardsPlaceholder
                } else {
                    ForEach(filteredGroups) { group in
                        if group.boards.isEmpty {
                            boardRow(group.name, systemImage: "number")
                        } else {
                            DisclosureGroup {
                                ForEach(group.boards, id: \.self) { board in
                                    boardRow(board, systemImage: "number")
                                }
                            } label: {
                                Label(group.name, systemImage: "folder")
                            }
                        }
                    }
                }
            } header: {
                Text("Rubriken")
            } footer: {
                if !model.content.boards.isEmpty {
                    Text("Rubrik lange drücken, um sie offline verfügbar zu machen.")
                }
            }

            Section {
                OfflineSyncRow()
            } header: {
                Text("Offline")
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $boardFilter, placement: .sidebar, prompt: "Rubrik suchen")
        .navigationTitle(model.current?.title ?? "OpenBCM")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                boxMenu
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showingSettings = true
                } label: {
                    Label("Einstellungen", systemImage: "gearshape")
                }
                if !isGuest {
                    Button {
                        composing = model.newDraft()
                    } label: {
                        Label("Neue Nachricht", systemImage: "square.and.pencil")
                    }
                }
            }
        }
        .refreshable {
            await model.loadBoards(force: true)
            await model.load(.mailbox, force: true)
            await model.sendQueued()
        }
        .task {
            await model.loadBoards()
            await model.load(.mailbox)
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
        .sheet(item: $composing) { draft in
            ComposeView(draft: draft)
        }
    }

    private func boardRow(_ name: String, systemImage: String) -> some View {
        NavigationLink(value: ListKind.board(name)) {
            HStack {
                Label(name, systemImage: systemImage)
                Spacer()
                if model.isOffline(name) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .font(.footnote)
                        .accessibilityLabel("Offline verfügbar")
                }
            }
        }
        .contextMenu {
            let on = model.isOffline(name)
            Button {
                model.setOffline(name, !on)
            } label: {
                Label(on ? "Nicht mehr offline" : "Offline verfügbar",
                      systemImage: on ? "arrow.down.circle.dotted" : "arrow.down.circle")
            }
        }
    }

    private var filteredGroups: [BoardGroup] {
        let filter = boardFilter.trimmingCharacters(in: .whitespaces).uppercased()
        guard !filter.isEmpty else { return model.content.boards }
        return model.content.boards.compactMap { group in
            if group.name.contains(filter) { return group }
            let boards = group.boards.filter { $0.contains(filter) }
            return boards.isEmpty ? nil : BoardGroup(name: group.name, boards: boards)
        }
    }

    @ViewBuilder private var boardsPlaceholder: some View {
        if model.isLoadingBoards {
            HStack(spacing: 10) {
                ProgressView()
                Text("Rubriken werden geladen …").foregroundStyle(.secondary)
            }
        } else if let error = model.boardsError {
            VStack(alignment: .leading, spacing: 6) {
                Text(error).font(.footnote).foregroundStyle(.secondary)
                Button("Erneut versuchen") {
                    Task { await model.loadBoards(force: true) }
                }
                .font(.footnote)
            }
        } else {
            Text("Keine Rubriken").foregroundStyle(.secondary)
        }
    }

    private var boxMenu: some View {
        Menu {
            ForEach(model.profiles) { profile in
                Button {
                    model.currentID = profile.id
                } label: {
                    if profile.id == model.currentID {
                        Label(profile.title, systemImage: "checkmark")
                    } else {
                        Text(profile.title)
                    }
                }
            }
            Divider()
            Button {
                showingSettings = true
            } label: {
                Label("Mailboxen verwalten", systemImage: "server.rack")
            }
        } label: {
            Label("Mailbox wechseln", systemImage: "antenna.radiowaves.left.and.right")
        }
    }
}

/// Loads the postbox and the boards marked offline, with progress.
struct OfflineSyncRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.isSyncing {
                ProgressView(value: model.syncProgress ?? 0) {
                    Text(model.syncStatus ?? "")
                        .font(.footnote)
                }
                Button("Abbrechen", role: .cancel) { model.cancelSync() }
                    .font(.footnote)
            } else {
                Button {
                    model.startSync()
                } label: {
                    Label("Für offline laden", systemImage: "arrow.down.circle")
                }
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var summary: String {
        var parts: [String] = []
        let boards = model.content.offlineBoards
        let isGuest = model.current?.isGuest ?? true
        if boards.isEmpty {
            parts.append(isGuest ? "Noch keine Rubrik offline verfügbar." : "Lädt dein Postfach. Weitere Rubriken per langem Druck hinzufügen.")
        } else {
            parts.append((isGuest ? "" : "Postfach und ") + boards.joined(separator: ", "))
        }
        if let status = model.syncStatus {
            parts.append(status)
        } else if let last = model.content.lastSync {
            parts.append("Zuletzt \(last.formatted(.relative(presentation: .named))).")
        }
        parts.append("\(model.storedMessageCount) Nachrichten gespeichert.")
        return parts.joined(separator: " ")
    }
}
