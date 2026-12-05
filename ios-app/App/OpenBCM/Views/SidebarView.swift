// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: ListKind?
    @State private var showingSettings = false
    @State private var boardFilter = ""

    var body: some View {
        List(selection: $selection) {
            Section {
                NavigationLink(value: ListKind.new) {
                    Label("Neu", systemImage: "sparkles")
                }
                NavigationLink(value: ListKind.mailbox) {
                    Label("Postfach", systemImage: "tray.full")
                }
                .badge(model.unreadCount)
            }

            Section {
                if model.content.boards.isEmpty {
                    boardsPlaceholder
                } else {
                    ForEach(filteredGroups) { group in
                        if group.boards.isEmpty {
                            NavigationLink(value: ListKind.board(group.name)) {
                                Label(group.name, systemImage: "number")
                            }
                        } else {
                            DisclosureGroup {
                                ForEach(group.boards, id: \.self) { board in
                                    NavigationLink(value: ListKind.board(board)) {
                                        Label(board, systemImage: "number")
                                    }
                                }
                            } label: {
                                Label(group.name, systemImage: "folder")
                            }
                        }
                    }
                }
            } header: {
                Text("Rubriken")
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $boardFilter, placement: .sidebar, prompt: "Rubrik suchen")
        .navigationTitle(model.current?.title ?? "OpenBCM")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                boxMenu
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingSettings = true
                } label: {
                    Label("Einstellungen", systemImage: "gearshape")
                }
            }
        }
        .refreshable {
            await model.loadBoards(force: true)
            await model.load(.mailbox, force: true)
        }
        .task {
            await model.loadBoards()
            await model.load(.mailbox)
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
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
