// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

/// One user as the mailbox stores it, every setting changeable (`SETU`).
struct SysopUserView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let call: String

    @State private var user: UserDetails?
    @State private var unknown = false
    @State private var error: String?
    @State private var answer: String?
    @State private var working = false
    @State private var editing: Editable?
    @State private var settingTTY = false
    @State private var confirmDelete = false
    @State private var confirmResetPW = false

    /// A setting with how the app lets one change it.
    struct Option: Hashable {
        let value: String
        let title: String
        init(_ value: String, _ title: String) { self.value = value; self.title = title }
    }

    struct Editable: Identifiable {
        enum Kind {
            case text(hint: String?)
            case number(ClosedRange<Int>)
            case choice([Option])
            case toggle
        }
        let code: String
        let title: String
        let kind: Kind
        var id: String { code }
    }

    /// The settings shown at the top, with readable names and fitting controls.
    static let main: [Editable] = [
        Editable(code: "N", title: "Name", kind: .text(hint: "Im HamNet zugleich das Web-Passwort, wenn die Mailbox nicht httpttypw 1 hat.")),
        Editable(code: "F", title: "Heimatmailbox", kind: .text(hint: "Rufzeichen der Mailbox, z. B. DB0FFL")),
        Editable(code: "QT", title: "QTH", kind: .text(hint: nil)),
        Editable(code: "Z", title: "PLZ", kind: .text(hint: nil)),
        Editable(code: "ST", title: "Status", kind: .choice([Option("0", "Normal"), Option("1", "Ohne Quota"), Option("2", "Gesperrt")])),
        Editable(code: "S", title: "Sprache", kind: .text(hint: "Kürzel wie DL, GB, F, I")),
    ]

    static let more: [Editable] = [
        Editable(code: "H", title: "Hilfestufe", kind: .choice([Option("0", "0 – Experte"), Option("1", "1"), Option("2", "2 – ausführlich")])),
        Editable(code: "L", title: "Zeilen pro Seite", kind: .number(0...99)),
        Editable(code: "C", title: "Befehl nach dem Login", kind: .text(hint: "z. B. D oder CHECK")),
        Editable(code: "P", title: "Prompt", kind: .text(hint: nil)),
        Editable(code: "R", title: "Ausgeblendete Rubriken", kind: .text(hint: nil)),
        Editable(code: "NO", title: "Nachrichten nicht löschen (NOPURGE)", kind: .toggle),
        Editable(code: "FH", title: "Weiterleitung anhalten (FHOLD)", kind: .toggle),
        Editable(code: "REA", title: "Lesesperre", kind: .choice([Option("0", "Alle lesbar"), Option("1", "Nur gelesene"), Option("2", "Gar nicht")])),
        Editable(code: "NE", title: "Neues Rufzeichen", kind: .text(hint: "Nach Lizenzwechsel")),
        Editable(code: "NOT", title: "Benachrichtigung", kind: .text(hint: "Rufzeichen oder off")),
        Editable(code: "FD", title: "Weiterleitung verzögern (min)", kind: .number(0...999)),
        Editable(code: "B", title: "Binärmodus", kind: .text(hint: "z. B. AutoBIN, YAPP, DIDADIT")),
        Editable(code: "UF", title: "Benutzer-Weiterleitung", kind: .text(hint: nil)),
        Editable(code: "A", title: "Abwesend", kind: .text(hint: "Wie ALTER AWAY")),
    ]

    private static let handled: Set<String> = Set((main + more).map(\.code)).union(["PW", "TTY"])

    var body: some View {
        Form {
            if working && user == nil {
                Section { ProgressView("Lade \(call) …") }
            }
            if unknown {
                Section { Text("\(call) gibt es auf der Mailbox nicht.").foregroundStyle(.secondary) }
            }
            if let error {
                Section { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
            if let answer {
                Section("Antwort der Mailbox") {
                    Text(answer).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                }
            }
            if let user {
                Section {
                    ForEach(Self.main) { row($0, user) }
                } header: {
                    Text(user.call)
                }

                Section("Passwörter") {
                    LabeledContent("Benutzerpasswort", value: passwordText(user.value("PW")))
                    LabeledContent("TTY-/Web-Passwort", value: lengthText(user.value("TTY")))
                    Button("TTY-Passwort setzen") { settingTTY = true }
                    if let pw = Int(user.value("PW") ?? ""), pw > 0 {
                        Button("Benutzerpasswort abschalten", role: .destructive) { confirmResetPW = true }
                    }
                }

                Section {
                    DisclosureGroup("Weitere Einstellungen") {
                        ForEach(Self.more.filter { user.value($0.code) != nil }) { row($0, user) }
                        ForEach(user.settings.filter { !Self.handled.contains($0.code) }) { setting in
                            row(Editable(code: setting.code, title: setting.label, kind: .text(hint: nil)), user)
                        }
                    }
                }

                if !user.info.isEmpty {
                    Section("Anmeldungen") {
                        ForEach(user.info, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                    }
                }

                Section {
                    Button("Benutzer löschen", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .navigationTitle(call)
        .navigationBarTitleDisplayMode(.inline)
        .disabled(working && user != nil)
        .overlay { if working && user != nil { ProgressView() } }
        .refreshable { await load() }
        .task { if user == nil { await load() } }
        .sheet(item: $editing) { item in
            NavigationStack {
                EditSettingView(item: item, current: display(item.code, user?.value(item.code) ?? "")) { value in
                    await set(item.code, value)
                }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $settingTTY) {
            NavigationStack { TTYPasswordView(call: call) { pw in await set("TTYPW", pw) } }
                .presentationDetents([.medium])
        }
        .confirmationDialog("\(call) löschen?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Löschen", role: .destructive) {
                Task {
                    await set("DELETE", "")
                    if error == nil { dismiss() }
                }
            }
        } message: {
            Text("Alle Einstellungen von \(call) werden auf der Mailbox gelöscht. Das lässt sich nicht rückgängig machen.")
        }
        .confirmationDialog("Benutzerpasswort von \(call) abschalten?", isPresented: $confirmResetPW, titleVisibility: .visible) {
            Button("Abschalten", role: .destructive) { Task { await set("PW", "DISABLE") } }
        }
    }

    @ViewBuilder
    private func row(_ item: Editable, _ user: UserDetails) -> some View {
        Button {
            editing = item
        } label: {
            LabeledContent(item.title) {
                Text(shown(item, user.value(item.code) ?? "")).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
        }
        .tint(.primary)
    }

    /// The value as shown: choices by name, MYBBS without the date.
    private func shown(_ item: Editable, _ raw: String) -> String {
        let value = display(item.code, raw)
        switch item.kind {
        case .choice(let options):
            return options.first { $0.value == value }?.title ?? value
        case .toggle:
            return value == "0" || value.lowercased() == "off" ? "Aus" : (value.isEmpty ? "–" : "An")
        default:
            return value.isEmpty ? "–" : value
        }
    }

    /// The value to edit: MYBBS `@DB0TST.#BAY.DEU.EU (05.12.2026 …)` → `DB0TST.#BAY.DEU.EU`.
    private func display(_ code: String, _ raw: String) -> String {
        guard code == "F" else { return raw }
        var value = raw
        if let paren = value.firstIndex(of: "(") { value = String(value[..<paren]) }
        return value.trimmingCharacters(in: CharacterSet(charactersIn: "@? ")).trimmingCharacters(in: .whitespaces)
    }

    private func passwordText(_ value: String?) -> String {
        guard let n = Int(value ?? "") else { return value ?? "–" }
        if n < 0 { return "abgeschaltet" }
        return n == 0 ? "keins" : "gesetzt (\(n) Zeichen)"
    }

    private func lengthText(_ value: String?) -> String {
        guard let n = Int(value ?? "") else { return value ?? "–" }
        return n == 0 ? "keins" : "gesetzt (\(n) Zeichen)"
    }

    private func load() async {
        working = true
        defer { working = false }
        do {
            let details = try await model.userDetails(call)
            user = details
            unknown = details == nil
            error = nil
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    private func set(_ code: String, _ value: String) async {
        working = true
        do {
            answer = try await model.setUser(call, code, value)
            error = nil
        } catch {
            self.error = AppModel.describe(error)
        }
        working = false
        if code != "DELETE" { await load() }
    }
}

/// Changes one setting.
private struct EditSettingView: View {
    @Environment(\.dismiss) private var dismiss
    let item: SysopUserView.Editable
    let current: String
    let save: (String) async -> Void
    @State private var value = ""
    @State private var saving = false

    var body: some View {
        Form {
            Section {
                switch item.kind {
                case .text:
                    TextField(item.title, text: $value)
                        .autocorrectionDisabled()
                case .number(let range):
                    TextField(item.title, text: $value)
                        .keyboardType(.numberPad)
                    if let n = Int(value), !range.contains(n) {
                        Text("Erlaubt: \(range.lowerBound) bis \(range.upperBound)").foregroundStyle(.red)
                    }
                case .choice(let options):
                    Picker(item.title, selection: $value) {
                        ForEach(options, id: \.self) { Text($0.title).tag($0.value) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                case .toggle:
                    Toggle(item.title, isOn: Binding(get: { value == "1" }, set: { value = $0 ? "1" : "0" }))
                }
            } footer: {
                if case .text(let hint?) = item.kind { Text(hint) }
            }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            value = current
            if case .toggle = item.kind { value = (current == "0" || current.isEmpty || current.lowercased() == "off") ? "0" : "1" }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button("Sichern") {
                        Task {
                            saving = true
                            await save(value.trimmingCharacters(in: .whitespaces))
                            saving = false
                            dismiss()
                        }
                    }
                    .disabled(!valid)
                }
            }
        }
    }

    private var valid: Bool {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard !v.isEmpty, v != current, !v.contains(";"), v.count <= 40 else { return false }
        if case .number(let range) = item.kind { return Int(v).map(range.contains) ?? false }
        return true
    }
}

/// Sets the TTY password (telnet, and the web from the internet).
private struct TTYPasswordView: View {
    @Environment(\.dismiss) private var dismiss
    let call: String
    let save: (String) async -> Void
    @State private var password = ""
    @State private var saving = false

    var body: some View {
        Form {
            Section {
                SecureField("Neues TTY-Passwort", text: $password)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } footer: {
                Text("Höchstens 8 Zeichen, ohne Leerzeichen. Gilt für Telnet und für das Web aus dem Internet (im HamNet nur mit httpttypw 1).")
            }
        }
        .navigationTitle("TTY-Passwort \(call)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button("Setzen") {
                        Task {
                            saving = true
                            await save(password)
                            saving = false
                            dismiss()
                        }
                    }
                    .disabled(password.isEmpty || password.count > 8 || password.contains(" ") || password.contains(";"))
                }
            }
        }
    }
}
