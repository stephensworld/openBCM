// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

/// The connection log of an AXUDP mailbox, to read and share.
struct LinkLogView: View {
    let log: LinkLog
    @State private var text = ""

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(text.isEmpty ? "Noch nichts aufgezeichnet. Öffne eine Liste dieser Mailbox und schau dann wieder hier." : text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(text.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                Color.clear.frame(height: 1).id("end")
            }
            .onAppear {
                text = log.text
                proxy.scrollTo("end", anchor: .bottom)
            }
            .refreshable { text = log.text }
        }
        .navigationTitle("Verbindungsprotokoll")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    log.clear()
                    text = ""
                } label: {
                    Label("Leeren", systemImage: "trash")
                }
                ShareLink(item: log.text, subject: Text("OpenBCM Verbindungsprotokoll")) {
                    Label("Teilen", systemImage: "square.and.arrow.up")
                }
            }
        }
    }
}
