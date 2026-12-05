// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

/// Adds or edits a mailbox profile, with a connection test.
struct BoxEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let profile: BoxProfile?

    @State private var name = ""
    @State private var address = ""
    @State private var port = "8080"
    @State private var callsign = ""
    @State private var password = ""
    @State private var guest = false
    @State private var test: TestState = .idle

    private enum TestState: Equatable {
        case idle, running, ok(Int), failed(String)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Adresse, z. B. db0abc.de oder 44.1.2.3", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    LabeledContent("Port") {
                        TextField("8080", text: $port)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    TextField("Name, z. B. DB0FFL", text: $name)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                } header: {
                    Text("Mailbox")
                } footer: {
                    Text("Die Web-Schnittstelle von OpenBCM läuft meist auf Port 8080. Steht die Mailbox hinter einem Webserver mit Zertifikat, schreibe https:// vor die Adresse.")
                }

                Section {
                    Toggle("Als Gast lesen", isOn: $guest)
                    if !guest {
                        TextField("Rufzeichen", text: $callsign)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .textContentType(.username)
                        SecureField("Passwort", text: $password)
                            .textContentType(.password)
                    }
                } header: {
                    Text("Anmeldung")
                } footer: {
                    if guest {
                        Text("Ohne Anmeldung liest du die Rubriken als Gast, sofern die Mailbox einen Gastzugang hat. Postfach und Schreiben brauchen ein Rufzeichen.")
                    } else {
                        Text("Über das Internet gilt dein TTY-Passwort der Mailbox (einrichten mit „A TTYPW“). Über HAMNET (44er-Adressen) fragen viele Mailboxen stattdessen deinen dort eingetragenen Vornamen ab. Das Passwort wird unverschlüsselt übertragen und nur auf diesem Gerät im Schlüsselbund gespeichert.")
                    }
                }

                Section {
                    Button {
                        Task { await runTest() }
                    } label: {
                        HStack {
                            Label("Verbindung prüfen", systemImage: "checkmark.shield")
                            Spacer()
                            testBadge
                        }
                    }
                    .disabled(!isValid || test == .running)
                    if case .failed(let text) = test {
                        Text(text).font(.footnote).foregroundStyle(.red)
                    }
                    if case .ok(let count) = test {
                        Text(okText(count))
                            .font(.footnote).foregroundStyle(.green)
                    }
                }
            }
            .navigationTitle(profile == nil ? "Neue Mailbox" : "Mailbox bearbeiten")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") { save() }
                        .disabled(!isValid)
                }
            }
            .onAppear(perform: fill)
            .onChange(of: address) { test = .idle }
            .onChange(of: callsign) { test = .idle }
            .onChange(of: password) { test = .idle }
            .onChange(of: guest) { test = .idle }
        }
    }

    @ViewBuilder private var testBadge: some View {
        switch test {
        case .idle: EmptyView()
        case .running: ProgressView()
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    // MARK: Input

    /// Host, port and https from the address field; accepts
    /// `host`, `host:port`, `http://host:port/` and `https://host`.
    private var parsed: (host: String, port: Int, secure: Bool)? {
        var text = address.trimmingCharacters(in: .whitespaces)
        var secure = false
        if text.lowercased().hasPrefix("https://") {
            secure = true
            text.removeFirst(8)
        } else if text.lowercased().hasPrefix("http://") {
            text.removeFirst(7)
        }
        if let slash = text.firstIndex(of: "/") { text = String(text[..<slash]) }
        let typedPort = Int(port.trimmingCharacters(in: .whitespaces))
        var portNumber = secure ? (typedPort == 8080 || typedPort == nil ? 443 : typedPort!) : (typedPort ?? 8080)
        if let colon = text.lastIndex(of: ":"), let p = Int(text[text.index(after: colon)...]) {
            portNumber = p
            text = String(text[..<colon])
        }
        guard !text.isEmpty, !text.contains(" "), (1...65535).contains(portNumber) else { return nil }
        return (text.lowercased(), portNumber, secure)
    }

    private var isValid: Bool {
        parsed != nil && (guest || (!callsign.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty))
    }

    private func okText(_ count: Int) -> String {
        if guest { return "Als Gast verbunden. \(count) Rubrikengruppen gefunden." }
        return count == 1 ? "Angemeldet. 1 Nachricht im Postfach." : "Angemeldet. \(count) Nachrichten im Postfach."
    }

    private func makeProfile() -> BoxProfile? {
        guard let parsed else { return nil }
        var p = profile ?? BoxProfile(name: "", host: "", port: 8080, callsign: "")
        p.name = name.trimmingCharacters(in: .whitespaces)
        p.host = parsed.host
        p.port = parsed.port
        p.secure = parsed.secure
        p.callsign = guest ? "" : callsign.trimmingCharacters(in: .whitespaces).uppercased()
        return p
    }

    private func fill() {
        guard let profile else { return }
        name = profile.name
        address = profile.secure ? "https://" + profile.host : profile.host
        port = String(profile.port)
        callsign = profile.callsign
        guest = profile.isGuest
        password = model.password(for: profile)
    }

    private func runTest() async {
        guard let p = makeProfile() else { return }
        test = .running
        do {
            let box = model.client(for: p, password: guest ? "" : password)
            let count: Int
            if guest {
                count = try await box.verifyReading()
            } else {
                count = try await box.verifyLogin()
            }
            test = .ok(count)
        } catch {
            test = .failed(AppModel.describe(error))
        }
    }

    private func save() {
        guard var p = makeProfile() else { return }
        if p.name.isEmpty { p.name = p.host }
        model.save(p, password: password)
        dismiss()
    }
}
