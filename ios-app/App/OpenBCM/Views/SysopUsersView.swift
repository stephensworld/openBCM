// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

/// The mailbox's users: search, open, create.
struct SysopUsersView: View {
    @Environment(AppModel.self) private var model

    enum Field: String, CaseIterable, Identifiable {
        case call = "c", name = "n", qth = "q", zip = "z", bbs = "@"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .call: return "Rufzeichen"
            case .name: return "Name"
            case .qth: return "QTH"
            case .zip: return "PLZ"
            case .bbs: return "Heimatmailbox"
            }
        }
    }

    enum Filter: String, CaseIterable, Identifiable {
        case none = "", tty = "-t", password = "-p", status = "-s", never = "-o", newcall = "-q"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: return "Alle"
            case .tty: return "Mit TTY-Passwort"
            case .password: return "Mit Benutzerpasswort"
            case .status: return "Gesperrt oder ohne Quota"
            case .never: return "Nie angemeldet"
            case .newcall: return "Mit neuem Rufzeichen"
            }
        }
    }

    @State private var query = ""
    @State private var field: Field = .call
    @State private var filter: Filter = .none
    @State private var result: UserSearch?
    @State private var error: String?
    @State private var working = false
    @State private var creating = false

    var body: some View {
        List {
            Section {
                Picker("Suchen nach", selection: $field) {
                    ForEach(Field.allCases) { Text($0.title).tag($0) }
                }
                Picker("Nur", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.title).tag($0) }
                }
                Button {
                    Task { await search() }
                } label: {
                    Label(query.isEmpty && filter == .none ? "Alle Benutzer laden" : "Suchen", systemImage: "magnifyingglass")
                }
                .disabled(working)
            } footer: {
                Text("Die Suche findet Teile, z. B. „DL4“ oder „Hans“.")
            }

            if working {
                Section { HStack { ProgressView(); Text("Mailbox sucht …").foregroundStyle(.secondary) } }
            }
            if let error {
                Section { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
            if let result {
                Section {
                    ForEach(result.users) { user in
                        NavigationLink {
                            SysopUserView(call: user.call)
                        } label: {
                            UserRow(user: user)
                        }
                    }
                } header: {
                    Text(countText(result))
                }
            }
        }
        .navigationTitle("Benutzer")
        .contentMargins(.bottom, 80, for: .scrollContent)
        .searchable(text: $query, prompt: field.title)
        .textInputAutocapitalization(field == .call || field == .bbs ? .characters : .words)
        .autocorrectionDisabled()
        .onSubmit(of: .search) { Task { await search() } }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    creating = true
                } label: {
                    Label("Benutzer anlegen", systemImage: "person.badge.plus")
                }
            }
        }
        .sheet(isPresented: $creating) {
            NavigationStack { NewUserView() }
        }
    }

    private func countText(_ result: UserSearch) -> String {
        switch (result.found, result.total) {
        case let (found?, total?): return "\(found) von \(total) Benutzern"
        default: return "\(result.users.count) Benutzer"
        }
    }

    private func search() async {
        let term = query.trimmingCharacters(in: .whitespaces)
            .filter { !$0.isWhitespace || field == .name || field == .qth }
        guard !term.contains(";"), term.count <= 30 else { return }
        var parts: [String] = []
        if filter != .none { parts.append(filter.rawValue) }
        if !term.isEmpty {
            parts.append("\(field.rawValue)=\(field == .call || field == .bbs ? term.uppercased() : term)")
        }
        if parts.isEmpty { parts.append("-a") }
        working = true
        defer { working = false }
        do {
            result = try await model.searchUsers(parts.joined(separator: " "))
            error = nil
        } catch {
            self.error = AppModel.describe(error)
        }
    }
}

private struct UserRow: View {
    let user: UserSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(user.call).font(.body.monospaced().bold())
                if !user.name.isEmpty { Text(user.name) }
                Spacer()
                if user.status == 2 {
                    Image(systemName: "lock.fill").foregroundStyle(.red).accessibilityLabel("gesperrt")
                }
                if user.hasTTYPassword {
                    Image(systemName: "key.fill").foregroundStyle(.secondary).accessibilityLabel("TTY-Passwort")
                }
            }
            Text(details).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var details: String {
        var parts: [String] = []
        let bbs = user.mybbs.trimmingCharacters(in: CharacterSet(charactersIn: "@?"))
        if !bbs.isEmpty { parts.append("@" + bbs) }
        if !user.qth.isEmpty { parts.append(user.qth) }
        if !user.lastLogin.isEmpty { parts.append("zuletzt vor \(user.lastLogin) über \(user.via)") }
        if let logins = user.logins { parts.append("\(logins) Logins") }
        return parts.joined(separator: " · ")
    }
}

/// A new user: the mailbox creates one when a setting is stored for an
/// unknown callsign.
private struct NewUserView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var call = ""
    @State private var name = ""
    @State private var tty = ""
    @State private var working = false
    @State private var error: String?
    @State private var created: String?

    var body: some View {
        Form {
            Section {
                TextField("Rufzeichen", text: $call)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                TextField("Name", text: $name)
                SecureField("TTY-Passwort (optional)", text: $tty)
            } footer: {
                Text("Im HamNet ist der Name zugleich das Web-Passwort, sofern die Mailbox nicht httpttypw 1 hat. Das TTY-Passwort gilt für Telnet und das Web aus dem Internet, höchstens 8 Zeichen.")
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
            if let created {
                Section("Antwort der Mailbox") {
                    Text(created).font(.system(.footnote, design: .monospaced))
                }
            }
        }
        .navigationTitle("Benutzer anlegen")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(created == nil ? "Abbrechen" : "Fertig") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                if working {
                    ProgressView()
                } else {
                    Button("Anlegen") { Task { await create() } }
                        .disabled(cleanCall.isEmpty || name.trimmingCharacters(in: .whitespaces).isEmpty
                                  || tty.contains(" ") || tty.count > 8 || created != nil)
                }
            }
        }
    }

    private var cleanCall: String {
        call.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    private func create() async {
        working = true
        defer { working = false }
        do {
            if try await model.userDetails(cleanCall) != nil {
                error = "\(cleanCall) gibt es auf der Mailbox schon."
                return
            }
            var answers = [try await model.setUser(cleanCall, "NAME", name.trimmingCharacters(in: .whitespaces))]
            if !tty.isEmpty { answers.append(try await model.setUser(cleanCall, "TTYPW", tty)) }
            created = answers.joined(separator: "\n")
            error = nil
        } catch {
            self.error = AppModel.describe(error)
        }
    }
}
