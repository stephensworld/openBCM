// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var editing: BoxProfile?
    @State private var adding = false
    @AppStorage("textFont") private var textFont = TextFont.automatic
    @AppStorage("wrapLines") private var wrapLines = true
    @AppStorage("classicView") private var classicView = false
    @AppStorage(AppModel.Keys.keepDays) private var keepDays = 60

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.profiles) { profile in
                        Button {
                            editing = profile
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "server.rack")
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.title).foregroundStyle(.primary)
                                    Text("\(profile.isGuest ? "Gast" : profile.callsign) · \(profile.address)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if profile.id == model.currentID {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                model.delete(profile)
                            } label: {
                                Label("Löschen", systemImage: "trash")
                            }
                        }
                    }
                    Button {
                        adding = true
                    } label: {
                        Label("Mailbox hinzufügen", systemImage: "plus")
                    }
                } header: {
                    Text("Mailboxen")
                } footer: {
                    Text("Zum Löschen nach links wischen.")
                }

                Section {
                    Picker("Bulletins aufbewahren", selection: $keepDays) {
                        Text("14 Tage").tag(14)
                        Text("30 Tage").tag(30)
                        Text("60 Tage").tag(60)
                        Text("1 Jahr").tag(365)
                        Text("Immer").tag(0)
                    }
                    .onChange(of: keepDays) { model.purgeOldMessages() }
                } header: {
                    Text("Offline")
                } footer: {
                    Text("Gelesene und für offline geladene Bulletins bleiben so lange auf diesem Gerät. Dein Postfach bleibt immer erhalten.")
                }

                if let current = model.current, !current.isGuest {
                    Section {
                        NavigationLink {
                            SysopSettingsView(profile: current)
                        } label: {
                            Label(model.hasSysop ? "Sysop: von der Mailbox bestätigt"
                                  : (model.hasSysopPassword ? "Sysop: noch nicht bestätigt" : "Sysop-Passwort hinterlegen"),
                                  systemImage: "key")
                        }
                    } header: {
                        Text("Sysop für \(current.title)")
                    }
                }

                if model.hiddenCount > 0 {
                    Section {
                        Button("\(model.hiddenCount) ausgeblendete Nachrichten wieder zeigen") {
                            model.showHidden()
                        }
                    }
                }

                Section {
                    Toggle("Klassische Ansicht", isOn: $classicView)
                } header: {
                    Text("Ansicht")
                } footer: {
                    Text("Listen und Nachrichten wie im Terminal der Mailbox: eine Zeile je Nachricht mit Nummer, Absender, Rubrik, Datum, Größe und Titel, beim Lesen mit dem vollständigen Kopf.")
                }

                Section("Darstellung") {
                    Picker("Schrift der Nachrichten", selection: $textFont) {
                        ForEach(TextFont.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Zeilen umbrechen", isOn: $wrapLines)
                }

                Section {
                    LabeledContent("Version", value: Self.version)
                    Link(destination: URL(string: "https://github.com/stephensworld/openBCM")!) {
                        Label("Quelltext auf GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                } header: {
                    Text("Über")
                } footer: {
                    Text("Open Source unter der Apache-Lizenz 2.0. Ein eigenständiges Programm für OpenBCM-Mailboxen von Stephan Eichmeier, DL4STE. Die App spricht nur mit den Mailboxen, die du einträgst, und sammelt keine Daten.")
                }
            }
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
            .sheet(item: $editing) { profile in
                BoxEditorView(profile: profile)
            }
            .sheet(isPresented: $adding) {
                BoxEditorView(profile: nil)
            }
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
