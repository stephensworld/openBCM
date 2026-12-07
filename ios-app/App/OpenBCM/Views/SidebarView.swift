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
    @State private var sysopError: String?
    /// The list of all boards, open by default; can be folded.
    @AppStorage("boardsOpen") private var boardsExpanded = true
    @AppStorage("systemOpen") private var systemExpanded = false

    private var isGuest: Bool { model.current?.isGuest ?? true }

    var body: some View {
        List(selection: $selection) {
            Section {
                if !isGuest {
                    NavigationLink(value: ListKind.mailbox) {
                        Label("Mein Postfach", systemImage: "tray.full")
                    }
                    .badge(model.unreadCount)
                    Button {
                        composing = model.newDraft()
                    } label: {
                        Label("Neue Nachricht schreiben", systemImage: "square.and.pencil")
                    }
                }
                NavigationLink(value: ListKind.new) {
                    Label("Neueste Bulletins", systemImage: "sparkles")
                }
                if !isGuest {
                    NavigationLink(value: ListKind.outbox) {
                        Label("Postausgang", systemImage: "paperplane")
                    }
                    .badge(model.outboxCount)
                }
                NavigationLink(value: ListKind.search) {
                    Label("Nachrichten suchen", systemImage: "magnifyingglass")
                }
                if !isGuest {
                    Button {
                        Task { await contactSysop() }
                    } label: {
                        Label("Sysop kontaktieren", systemImage: "person.crop.circle.badge.questionmark")
                    }
                }
            } footer: {
                if isGuest {
                    Text(model.content.sysopCall.map { "Als Gast kannst du lesen, aber nicht schreiben. Ein Konto bekommst du beim Sysop \($0)." }
                         ?? "Als Gast kannst du lesen, aber nicht schreiben.")
                } else if let sysopError {
                    Text(sysopError).foregroundStyle(.red)
                }
            }

            if !model.content.favorites.isEmpty && filter.isEmpty {
                Section {
                    ForEach(model.content.favorites, id: \.self) { key in
                        if key.hasPrefix("@") {
                            distributionRow(String(key.dropFirst()))
                        } else {
                            boardRow(key, systemImage: "star.fill")
                        }
                    }
                    .onMove { model.moveFavorites(from: $0, to: $1) }
                } header: {
                    Text("Favoriten")
                }
            } else if filter.isEmpty && !model.content.boards.isEmpty {
                Section {
                    Text("Öffne eine Rubrik und tippe oben auf den Stern, dann steht sie hier.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Favoriten")
                }
            }

            Section(isExpanded: Binding(get: { boardsExpanded || !filter.isEmpty },
                                        set: { boardsExpanded = $0 })) {
                if model.content.boards.isEmpty {
                    boardsPlaceholder
                } else if !filter.isEmpty {
                    let hits = matchingBoards
                    if hits.isEmpty {
                        Text("Keine passende Rubrik").foregroundStyle(.secondary)
                    }
                    ForEach(hits, id: \.self) { board in
                        boardRow(board, systemImage: "number")
                    }
                } else {
                    ForEach(model.content.boards) { group in
                        if group.boards.isEmpty {
                            boardRow(group.name, systemImage: "number")
                        } else {
                            DisclosureGroup {
                                boardRow(group.name, systemImage: "number")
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
                Text("Bulletins nach Rubrik (d b)")
            }

            if model.hasSysop {
                Section {
                    NavigationLink(value: ListKind.sysop) {
                        Label("Sysop-Bereich", systemImage: model.isSysopVerified ? "checkmark.shield.fill" : "shield")
                    }
                } header: {
                    Text("Sysop")
                }
            }

            Section(isExpanded: $systemExpanded) {
                ForEach(SystemPage.allCases) { page in
                    NavigationLink(value: ListKind.system(page)) {
                        Label(page.title, systemImage: page.symbol)
                    }
                }
            } header: {
                Text("System")
            }

            Section {
                OfflineSyncRow()
            } header: {
                Text("Offline")
            }
        }
        .listStyle(.sidebar)
        // Room for the search field at the bottom (iPhone), so it does not
        // cover the last row.
        .contentMargins(.bottom, 80, for: .scrollContent)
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
            _ = try? await model.loadSysopCall()
            await model.verifyStoredSysop()
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
        .sheet(item: $composing) { draft in
            ComposeView(draft: draft)
        }
    }

    private func contactSysop() async {
        do {
            let call = try await model.loadSysopCall()
            composing = model.newDraft(OutgoingMessage(to: call, subject: "", text: ""))
            sysopError = nil
        } catch {
            sysopError = AppModel.describe(error)
        }
    }

    private func distributionRow(_ area: String) -> some View {
        NavigationLink(value: ListKind.distribution(area)) {
            Label("@" + area, systemImage: "star.fill")
        }
        .contextMenu {
            Button {
                model.setFavorite("@" + area, false)
            } label: {
                Label("Aus Favoriten entfernen", systemImage: "star.slash")
            }
        }
    }

    private func boardRow(_ name: String, systemImage: String) -> some View {
        NavigationLink(value: ListKind.board(name)) {
            HStack {
                Label(name, systemImage: systemImage)
                Spacer()
                if let stat = model.content.boardStats[name], stat.count > 0 {
                    Text(stat.age.isEmpty ? "\(stat.count)" : "\(stat.count) · \(stat.age)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("\(stat.count) Nachrichten, neueste vor \(stat.age)")
                }
                if model.isOffline(name) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .font(.footnote)
                        .accessibilityLabel("Offline verfügbar")
                }
            }
        }
        .contextMenu {
            let favorite = model.isFavorite(name)
            Button {
                model.setFavorite(name, !favorite)
            } label: {
                Label(favorite ? "Aus Favoriten entfernen" : "Zu Favoriten",
                      systemImage: favorite ? "star.slash" : "star")
            }
            let on = model.isOffline(name)
            Button {
                model.setOffline(name, !on)
            } label: {
                Label(on ? "Nicht mehr offline" : "Offline verfügbar",
                      systemImage: on ? "arrow.down.circle.dotted" : "arrow.down.circle")
            }
        }
    }

    private var filter: String {
        boardFilter.trimmingCharacters(in: .whitespaces).uppercased()
    }

    /// Every board whose name contains the search text, groups included,
    /// as one flat list: exact match first, then names starting with it.
    private var matchingBoards: [String] {
        let all = model.content.boards.flatMap { [$0.name] + $0.boards }
        var seen = Set<String>()
        let hits = all.filter { $0.contains(filter) && seen.insert($0).inserted }
        return hits.sorted { a, b in
            let ra = a == filter ? 0 : a.hasPrefix(filter) ? 1 : 2
            let rb = b == filter ? 0 : b.hasPrefix(filter) ? 1 : 2
            return ra != rb ? ra < rb : a < b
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
