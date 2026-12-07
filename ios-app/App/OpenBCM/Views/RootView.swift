// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI
import UIKit

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.current == nil {
                WelcomeView()
            } else {
                MainView()
                    .id(model.currentID)
            }
        }
        .onChange(of: scenePhase) {
            // Send what waits in the outbox whenever the app comes back.
            if scenePhase == .active {
                Task { await model.sendQueued() }
            }
            // Radio links are not kept open in the background; the mailbox
            // gets a proper disconnect while iOS still lets the app run.
            if scenePhase == .background {
                let task = UIApplication.shared.beginBackgroundTask(withName: "Verbindungen trennen")
                Task {
                    await model.closeLinks()
                    UIApplication.shared.endBackgroundTask(task)
                }
            }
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
            switch list {
            case .outbox?:
                OutboxView()
            case .search?:
                SearchView(selection: $message)
            case .sysop?:
                SysopView()
            case .system(let page)?:
                SystemTextView(page: page)
                    .id(page)
            case let list?:
                MessageListView(kind: list, selection: $message)
            case nil:
                ContentUnavailableView("Liste wählen", systemImage: "tray.2",
                                       description: Text("Wähle links „Neu“, dein Postfach oder eine Rubrik."))
            }
        } detail: {
            if let message {
                MessageView(ref: message, onErased: { self.message = nil },
                            onOpen: { list = $0 })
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
            Text("Mit Rufzeichen liest und schreibst du, ohne Rufzeichen liest du als Gast, wenn die Mailbox das erlaubt.")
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
