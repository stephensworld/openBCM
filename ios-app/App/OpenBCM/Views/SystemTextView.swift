// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

/// A system page (`log`, `slog`, `ps`, ...) as the mailbox prints it, in a
/// fixed-width font, scrollable both ways.
struct SystemTextView: View {
    @Environment(AppModel.self) private var model
    let page: SystemPage

    @State private var text: String?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        Group {
            if let text {
                ScrollView([.vertical, .horizontal]) {
                    Text(text.isEmpty ? "(keine Ausgabe)" : text)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .refreshable { await load() }
            } else if let error {
                ContentUnavailableView {
                    Label("Nicht geladen", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Erneut versuchen") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView("\(page.title) wird geladen …")
            }
        }
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if loading && text != nil {
                    ProgressView()
                } else {
                    Button {
                        Task { await load() }
                    } label: {
                        Label("Neu laden", systemImage: "arrow.clockwise")
                    }
                }
            }
            if let text {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: text) {
                        Label("Teilen", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            text = try await model.systemText(page)
            error = nil
        } catch {
            if text == nil { self.error = AppModel.describe(error) }
        }
    }
}
