// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

/// Adds or edits a mailbox profile, with a connection test.
struct BoxEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let profile: BoxProfile?

    @State private var connection: BoxProfile.Connection = .web
    @State private var name = ""
    @State private var address = ""
    @State private var port = "8080"
    @State private var callsign = ""
    @State private var password = ""
    @State private var guest = false
    // AXUDP
    @State private var ownCallsign = ""
    @State private var mailboxCallsign = ""
    @State private var digipeaters = ""
    @State private var udpHost = ""
    @State private var udpPort = String(AXUDPSettings.defaultPort)
    @State private var localPort = "0"
    @State private var promptSuffix = "-->"
    @State private var test: TestState = .idle

    private enum TestState: Equatable {
        case idle, running, ok(Int), failed(String)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Verbindung", selection: $connection) {
                        Text("Internet (Web)").tag(BoxProfile.Connection.web)
                        Text("AXUDP (AX.25)").tag(BoxProfile.Connection.axudp)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    switch connection {
                    case .web:
                        Text("Über die Web-Schnittstelle der Mailbox (http oder https).")
                    case .axudp:
                        Text("Wie ein Packet-Radio-Terminal: eine AX.25-Verbindung zur Mailbox, über UDP zu einem Node oder direkt zur Mailbox.")
                    }
                }

                switch connection {
                case .web: webSections
                case .axudp: axudpSections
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
            .onChange(of: connection) { test = .idle }
            .onChange(of: address) { test = .idle }
            .onChange(of: callsign) { test = .idle }
            .onChange(of: password) { test = .idle }
            .onChange(of: guest) { test = .idle }
            .onChange(of: ownCallsign) { test = .idle }
            .onChange(of: mailboxCallsign) { test = .idle }
            .onChange(of: digipeaters) { test = .idle }
            .onChange(of: udpHost) { test = .idle }
            .onChange(of: udpPort) { test = .idle }
            .onChange(of: localPort) { test = .idle }
        }
    }

    // MARK: Web

    @ViewBuilder private var webSections: some View {
        Section {
            LabeledField("Adresse der Mailbox") { TextField("z. B. db0abc.de oder 44.1.2.3", text: $address) }
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            LabeledContent("Port") {
                TextField("8080", text: $port)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
            }
            LabeledField("Name in der App") { TextField("z. B. DB0FFL", text: $name) }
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
                LabeledField("Rufzeichen") { TextField("z. B. DL1ABC", text: $callsign) }
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                LabeledField("Passwort") { SecureField("TTY-Passwort", text: $password) }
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
    }

    // MARK: AXUDP

    @ViewBuilder private var axudpSections: some View {
        Section {
            LabeledField("Rufzeichen der Mailbox") { TextField("z. B. DB0FFL oder DB0FFL-8", text: $mailboxCallsign) }
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            LabeledField("Name in der App (freiwillig)") { TextField("z. B. DB0FFL Funk", text: $name) }
                .autocorrectionDisabled()
        } header: {
            Text("Mailbox")
        }

        Section {
            LabeledField("Dein Rufzeichen mit SSID") { TextField("z. B. DL1ABC-7", text: $ownCallsign) }
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            LabeledField("Digipeater auf dem Weg (freiwillig)") { TextField("z. B. DB0ABC DB0XYZ-2", text: $digipeaters) }
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
        } header: {
            Text("Eigenes Rufzeichen")
        } footer: {
            Text("Die Mailbox meldet dich mit deinem Rufzeichen ohne SSID an. Digipeater nur angeben, wenn der Weg zur Mailbox über sie führt.")
        }

        Section {
            LabeledField("Adresse des AXUDP-Partners (Node oder Mailbox)") { TextField("z. B. node.example.org oder 44.1.2.3", text: $udpHost) }
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            LabeledContent("UDP-Port") {
                TextField(String(AXUDPSettings.defaultPort), text: $udpPort)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("Eigener Port") {
                TextField("0", text: $localPort)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
            }
        } header: {
            Text("AXUDP")
        } footer: {
            Text("UDP-Port ist der Port des Partners. Eigener Port 0 lässt das System einen freien wählen. Ist dein Rufzeichen beim Partner mit festem Port eingetragen, gib diesen an. Er darf nicht gleichzeitig von einer anderen App (z. B. einem Packet-Terminal) belegt sein.")
        }

        Section {
            LabeledField("Mailbox-Passwort (A PW, freiwillig)") { SecureField("nur falls die Mailbox fragt", text: $password) }
                .textContentType(.password)
            LabeledContent("Prompt endet auf") {
                TextField("-->", text: $promptSuffix)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
            }
        } header: {
            Text("Erweitert")
        } footer: {
            Text("Über Funk fragt die Mailbox meist kein Passwort. Hast du dort eines gesetzt (A PW), beantwortet die App die Zahlenabfrage damit; das Passwort selbst wird nie gesendet. „Prompt endet auf“ ist das Ende der Eingabeaufforderung der Mailbox, bei OpenBCM „-->“; nur ändern, wenn deine Mailbox es anders anzeigt.")
        }

        if let id = profile?.id {
            Section {
                NavigationLink {
                    LinkLogView(log: model.linkLog(for: id))
                } label: {
                    Label("Verbindungsprotokoll", systemImage: "list.bullet.rectangle")
                }
            } footer: {
                Text("Zeigt, was seit dem Start der App über die Verbindung lief, mit Uhrzeit. Hilft, wenn etwas lange dauert oder abbricht.")
            }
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

    /// The AXUDP fields, if they make a usable link.
    private var axudpSettings: AXUDPSettings? {
        let host = udpHost.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !host.contains(" "),
              let port = Int(udpPort.trimmingCharacters(in: .whitespaces)), (1...65535).contains(port),
              let local = Int(localPort.trimmingCharacters(in: .whitespaces).isEmpty ? "0" : localPort.trimmingCharacters(in: .whitespaces)),
              (0...65535).contains(local) else { return nil }
        let settings = AXUDPSettings(
            host: host, port: port, localPort: local,
            ownCallsign: ownCallsign.trimmingCharacters(in: .whitespaces).uppercased(),
            mailboxCallsign: mailboxCallsign.trimmingCharacters(in: .whitespaces).uppercased(),
            digipeaters: AXUDPSettings.digipeaters(from: digipeaters),
            promptSuffix: promptSuffix.trimmingCharacters(in: .whitespaces))
        guard (try? settings.linkAddresses()) != nil else { return nil }
        return settings
    }

    private var isValid: Bool {
        switch connection {
        case .web:
            return parsed != nil && (guest || (!callsign.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty))
        case .axudp:
            return axudpSettings != nil
        }
    }

    private func okText(_ count: Int) -> String {
        if connection == .web, guest { return "Als Gast verbunden. \(count) Rubrikengruppen gefunden." }
        let start = connection == .axudp ? "Verbunden." : "Angemeldet."
        return count == 1 ? "\(start) 1 Nachricht im Postfach." : "\(start) \(count) Nachrichten im Postfach."
    }

    private func makeProfile() -> BoxProfile? {
        var p = profile ?? BoxProfile(name: "", host: "", port: 8080, callsign: "")
        p.name = name.trimmingCharacters(in: .whitespaces)
        p.connection = connection
        switch connection {
        case .web:
            guard let parsed else { return nil }
            p.host = parsed.host
            p.port = parsed.port
            p.secure = parsed.secure
            p.callsign = guest ? "" : callsign.trimmingCharacters(in: .whitespaces).uppercased()
        case .axudp:
            guard let settings = axudpSettings else { return nil }
            p.axudp = settings
            p.host = settings.host
            p.port = settings.port
            p.secure = false
            p.callsign = settings.loginCallsign
        }
        return p
    }

    private func fill() {
        guard let profile else { return }
        connection = profile.connection
        name = profile.name
        password = model.password(for: profile)
        switch profile.connection {
        case .web:
            address = profile.secure ? "https://" + profile.host : profile.host
            port = String(profile.port)
            callsign = profile.callsign
            guest = profile.isGuest
        case .axudp:
            let settings = profile.axudp
            ownCallsign = settings.ownCallsign
            mailboxCallsign = settings.mailboxCallsign
            digipeaters = settings.digipeaters.joined(separator: " ")
            udpHost = settings.host
            udpPort = String(settings.port)
            localPort = String(settings.localPort)
            promptSuffix = settings.promptSuffix
        }
    }

    private func runTest() async {
        guard let p = makeProfile() else { return }
        test = .running
        await model.releaseLink(of: p.id)
        let box = model.client(for: p, password: connection == .web && guest ? "" : password)
        do {
            let count: Int
            if connection == .web, guest {
                count = try await box.verifyReading()
            } else {
                count = try await box.verifyLogin()
            }
            test = .ok(count)
        } catch {
            test = .failed(AppModel.describe(error))
        }
        await model.closeTestLink(box)
    }

    private func save() {
        guard var p = makeProfile() else { return }
        if p.name.isEmpty { p.name = connection == .axudp ? p.axudp.mailboxCallsign : p.host }
        model.save(p, password: connection == .web && guest ? "" : password)
        dismiss()
    }
}

/// A text field with its label always visible above it.
private struct LabeledField<Field: View>: View {
    let label: String
    @ViewBuilder let field: () -> Field

    init(_ label: String, @ViewBuilder field: @escaping () -> Field) {
        self.label = label
        self.field = field
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            field()
        }
        .padding(.vertical, 2)
    }
}
