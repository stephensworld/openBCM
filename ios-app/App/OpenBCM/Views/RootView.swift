// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.current == nil {
            WelcomeView()
        } else {
            MainView()
                .id(model.currentID)
        }
    }
}

/// Sidebar (lists and boards), message list, message – three columns on
/// the iPad, a stack on the iPhone.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var list: ListKind? = .new
    @State private var message: MessageRef?
    @State private var columns = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(selection: $list)
        } content: {
            if let list {
                MessageListView(kind: list, selection: $message)
            } else {
                ContentUnavailableView("Liste wählen", systemImage: "tray.2",
                                       description: Text("Wähle links „Neu“, dein Postfach oder eine Rubrik."))
            }
        } detail: {
            if let message {
                MessageView(ref: message)
                    .id(message)
            } else {
                ContentUnavailableView("Keine Nachricht ausgewählt", systemImage: "envelope.open",
                                       description: Text("Tippe auf eine Nachricht, um sie zu lesen."))
            }
        }
        .onChange(of: list) { message = nil }
    }
}

struct WelcomeView: View {
    @State private var addingBox = false

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.22, green: 0.58, blue: 1.0),
                                                  Color(red: 0.09, green: 0.28, blue: 0.77)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 120, height: 120)
                    .shadow(color: .accentColor.opacity(0.35), radius: 16, y: 8)
                Image(systemName: "envelope.badge")
                    .font(.system(size: 52, weight: .medium))
                    .foregroundStyle(.white)
            }
            VStack(spacing: 10) {
                Text("Willkommen bei OpenBCM")
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                Text("Lies die Rubriken und dein Postfach deiner Packet-Radio-Mailbox – übersichtlich und auch unterwegs.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32)
            Spacer()
            Button {
                addingBox = true
            } label: {
                Label("Mailbox hinzufügen", systemImage: "plus")
                    .font(.headline)
                    .frame(maxWidth: 360)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Text("Du brauchst ein Rufzeichen mit Zugang zu einer OpenBCM-Mailbox.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.bottom, 24)
        }
        .padding()
        .sheet(isPresented: $addingBox) {
            BoxEditorView(profile: nil)
        }
    }
}
