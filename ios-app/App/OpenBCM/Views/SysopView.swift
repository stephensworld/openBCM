// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

/// Sysop work at the mailbox, as at its terminal: boards, users and their
/// passwords, any command. Each action asks the mailbox for sysop rights
/// first (password from the Keychain) and shows the mailbox's answer.
struct SysopView: View {
    @Environment(AppModel.self) private var model

    @State private var output: String?
    @State private var error: String?
    @State private var working = false

    @State private var newBoard = ""
    @State private var parentBoard = ""
    @State private var lifetime = ""
    @State private var boardToRemove = ""
    @State private var lifetimeBoard = ""
    @State private var maxLifetime = ""
    @State private var minLifetime = ""


    @State private var freeCommand = ""
    @State private var confirm: Pending?

    private struct Pending: Identifiable {
        let id = UUID()
        let title: String
        let commands: [String]
    }

    var body: some View {
        Form {
            Section {
                if model.isSysopVerified {
                    Label("Als Sysop angemeldet", systemImage: "checkmark.shield.fill")
                        .foregroundStyle(.green)
                } else {
                    Button {
                        Task { await verify() }
                    } label: {
                        Label("Sysop-Passwort prüfen", systemImage: "shield")
                    }
                    .disabled(working)
                }
            } footer: {
                Text(model.current?.isTerminal == true
                     ? "Die App meldet sich über AXUDP mit \(methodName) als Sysop an, wie am Terminal. Die Mailbox prüft das Passwort bei jedem Befehl."
                     : "Die App meldet sich bei jedem Befehl über das Web mit \(methodName) als Sysop an. Ältere Mailboxen können das nicht; dann zeigt die App, was dort einzustellen ist, oder nimmt das gewählte AXUDP-Profil\(viaName).")
            }

            if working {
                Section { ProgressView("Mailbox arbeitet …") }
            }
            if let current = model.current, model.sysopNeedsSetup.contains(current.id) {
                Section {
                    Text(model.sysopSetupHint(for: current)).textSelection(.enabled)
                } header: {
                    Label("Einstellung an der Mailbox nötig", systemImage: "info.circle")
                }
            } else if let error {
                Section("Fehler") {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                }
            }
            if let output {
                Section("Antwort der Mailbox") {
                    Text(output.isEmpty ? "(keine Ausgabe)" : output)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                }
            }

            Section {
                TextField("Hauptrubrik (leer = neue Hauptrubrik)", text: $parentBoard)
                TextField("Name der neuen Rubrik", text: $newBoard)
                TextField("Lebensdauer in Tagen (optional)", text: $lifetime)
                    .keyboardType(.numberPad)
                Button("Rubrik anlegen") {
                    let name = clean(newBoard)
                    var commands = ["MKBOARD \(clean(parentBoard).isEmpty ? "/" : clean(parentBoard)) \(name)"]
                    if let days = Int(lifetime), (1...999).contains(days) { commands.append("LIFETIME \(name) \(days)") }
                    run(commands)
                }
                .disabled(clean(newBoard).isEmpty || working)
            } header: {
                Text("Rubrik anlegen")
            }

            Section {
                TextField("Rubrik", text: $lifetimeBoard)
                TextField("Höchste Lebensdauer (1–999)", text: $maxLifetime).keyboardType(.numberPad)
                TextField("Mindeste Lebensdauer (optional)", text: $minLifetime).keyboardType(.numberPad)
                Button("Lebensdauer setzen") {
                    var command = "LIFETIME \(clean(lifetimeBoard)) \(Int(maxLifetime) ?? 0)"
                    if let min = Int(minLifetime) { command += " \(min)" }
                    run([command])
                }
                .disabled(clean(lifetimeBoard).isEmpty || !(1...999).contains(Int(maxLifetime) ?? 0) || working)
            } header: {
                Text("Lebensdauer einer Rubrik")
            }

            Section {
                TextField("Rubrik", text: $boardToRemove)
                Button("Rubrik löschen", role: .destructive) {
                    let name = clean(boardToRemove)
                    confirm = Pending(title: "Rubrik \(name) löschen?", commands: ["RMBOARD \(fullName(of: name))"])
                }
                .disabled(clean(boardToRemove).isEmpty || working)
            } header: {
                Text("Rubrik löschen")
            } footer: {
                Text("Die Mailbox löscht nur leere Rubriken.")
            }

            Section {
                NavigationLink {
                    SysopUsersView()
                } label: {
                    Label("Benutzerverwaltung", systemImage: "person.2")
                }
            } header: {
                Text("Benutzer")
            } footer: {
                Text("Benutzer suchen, ansehen, anlegen, ändern und löschen.")
            }

            Section {
                TextField("Befehl, z. B. PS -B", text: $freeCommand)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Button("Als Sysop ausführen") { run([freeCommand.trimmingCharacters(in: .whitespaces)]) }
                    .disabled(freeCommand.trimmingCharacters(in: .whitespaces).isEmpty || working)
            } header: {
                Text("Befehl")
            }
        }
        .navigationTitle("Sysop")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(confirm?.title ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible, presenting: confirm) { pending in
            Button("Löschen", role: .destructive) { run(pending.commands) }
        } message: { _ in
            Text("Das lässt sich nicht rückgängig machen.")
        }
        .task {
            if !model.isSysopVerified { await verify() }
        }
    }

    private var viaName: String {
        guard let current = model.current, !current.isTerminal,
              let link = model.sysopLink(for: current) else { return "" }
        return " (Profil \(link.title))"
    }

    private var methodName: String {
        switch model.current?.sysopMethod ?? .baycom {
        case .baycom: return "SYSOP"
        case .md2: return "MD2"
        case .md5: return "MD5"
        }
    }

    /// Board names and callsigns as the mailbox takes them.
    private func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces).uppercased()
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    /// `FFL` → `VEREINE FFL`: RMBOARD needs the full name.
    private func fullName(of board: String) -> String {
        if let group = model.content.boards.first(where: { $0.boards.contains(board) }) {
            return "\(group.name) \(board)"
        }
        return board
    }

    private func verify() async {
        working = true
        defer { working = false }
        do {
            try await model.verifySysop()
            error = nil
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    private func run(_ commands: [String]) {
        Task {
            working = true
            defer { working = false }
            var texts: [String] = []
            do {
                for command in commands {
                    let text = try await model.sysop(command)
                    texts.append("> \(command)\n\(text.trimmingCharacters(in: .whitespacesAndNewlines))")
                }
                error = nil
            } catch {
                self.error = AppModel.describe(error)
            }
            output = texts.isEmpty ? nil : texts.joined(separator: "\n\n")
            if commands.contains(where: { $0.hasPrefix("MKBOARD") || $0.hasPrefix("RMBOARD") }) {
                await model.loadBoards(force: true)
            }
        }
    }
}

/// The sysop password and how the mailbox checks it, for one profile.
struct SysopSettingsView: View {
    @Environment(AppModel.self) private var model
    @State var profile: BoxProfile
    @State private var password = ""
    @State private var checking = false
    @State private var result: String?
    @State private var accepted = false

    var body: some View {
        Form {
            Section {
                SecureField("Sysop-Passwort", text: $password)
                    .textContentType(.password)
                Picker("Verfahren", selection: $profile.sysopMethod) {
                    Text("SYSOP (Zahlen)").tag(SysopMethod.baycom)
                    Text("MD2").tag(SysopMethod.md2)
                    Text("MD5").tag(SysopMethod.md5)
                }
            } header: {
                Text("Sysop-Passwort")
            } footer: {
                Text("Wie in passwd.bcm der Mailbox: Zeile 1 für SYSOP, Zeile 2 für MD2, Zeile 3 für MD5. Das Passwort bleibt im Schlüsselbund dieses Geräts. Ohne Passwort zeigt die App keine Sysop-Funktionen.")
            }
            if !profile.isTerminal {
                Section {
                    if model.axudpProfiles.isEmpty {
                        Text("Lege zuerst unter „Mailboxen“ ein AXUDP-Profil für diese Mailbox an.")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("AXUDP-Profil", selection: $profile.sysopVia) {
                            Text("Keins").tag(UUID?.none)
                            ForEach(model.axudpProfiles) { p in
                                Text(p.title).tag(UUID?.some(p.id))
                            }
                        }
                    }
                } header: {
                    Text("Ausweichweg über AXUDP")
                } footer: {
                    Text("Sysop-Befehle laufen über das Web. Nur wenn eine ältere Mailbox das nicht kann und dort nichts eingestellt ist, nimmt die App dieses AXUDP-Profil derselben Mailbox.")
                }
            }
            Section {
                Button {
                    Task { await check() }
                } label: {
                    if checking { ProgressView() } else { Text("Speichern und prüfen") }
                }
                .disabled(checking)
                if let result {
                    Label(result, systemImage: accepted ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(accepted ? .green : .red)
                }
            }
        }
        .navigationTitle("Sysop")
        .onAppear {
            password = model.sysopPassword(for: profile)
        }
        .onDisappear {
            // Only the way to the mailbox is kept without a check; the
            // password only once the mailbox has taken it.
            let saved = model.profiles.first { $0.id == profile.id }
            if saved?.sysopMethod != profile.sysopMethod || saved?.sysopVia != profile.sysopVia {
                model.saveSysop(profile, password: model.sysopPassword(for: profile))
            }
        }
    }

    private func check() async {
        result = nil
        accepted = false
        guard !password.isEmpty else {
            model.saveSysop(profile, password: "")
            checking = true
            await model.verifyStoredSysop()
            checking = false
            if model.hasSysop {
                accepted = true
                result = "Die Mailbox gibt deinem Rufzeichen ohne Passwort Sysop-Rechte (asysop.bcm). Der Sysop-Bereich ist da."
            } else {
                result = "Kein Sysop-Passwort: Sysop-Funktionen bleiben aus."
            }
            return
        }
        checking = true
        defer { checking = false }
        do {
            try await model.checkSysop(profile, password: password)
            accepted = true
            result = model.sysopByAsysop.contains(profile.id)
                ? "Diese ältere Mailbox gibt deinem Rufzeichen über asysop.bcm Sysop-Rechte. Das Passwort prüft sie dabei nicht."
                : "Die Mailbox hat das Sysop-Passwort angenommen. Der Sysop-Bereich ist jetzt da."
        } catch {
            let text = AppModel.describe(error)
            if text == AppModel.sysopRejected {
                password = ""
                result = "Falsches Sysop-Passwort: Die Mailbox hat es abgelehnt. Es wurde nicht gespeichert, die Sysop-Funktionen bleiben aus."
            } else {
                result = text
            }
        }
    }
}
