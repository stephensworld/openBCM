// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import OpenBCMKit

/// One mailbox the user has set up. The password lives in the Keychain.
struct BoxProfile: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var host: String
    var port: Int
    var callsign: String
    /// https (mailbox behind a web server with a certificate).
    var secure = false

    init(name: String, host: String, port: Int, callsign: String, secure: Bool = false) {
        self.name = name
        self.host = host
        self.port = port
        self.callsign = callsign
        self.secure = secure
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decode(Int.self, forKey: .port)
        callsign = try c.decode(String.self, forKey: .callsign)
        secure = try c.decodeIfPresent(Bool.self, forKey: .secure) ?? false
    }

    /// The name, in capitals if it is a callsign (`db0ffl` → `DB0FFL`).
    var title: String {
        let text = name.isEmpty ? host : name
        let isCallsign = text.count <= 10 && text.contains(where: \.isNumber)
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        return isCallsign ? text.uppercased() : text
    }

    /// Address as shown in lists (`44.149.16.7:8080`, `https://db0ffl.de`).
    var address: String {
        secure ? "https://\(host)" + (port == 443 ? "" : ":\(port)") : "\(host):\(port)"
    }
}

/// A list the app shows: the newest bulletins, the personal mailbox or a board.
enum ListKind: Hashable, Codable {
    case new
    case mailbox
    case board(String)

    var cacheKey: String {
        switch self {
        case .new: return "new"
        case .mailbox: return "mailbox"
        case .board(let name): return "board:" + name
        }
    }
}

/// Everything shown for one mailbox; kept on disk so it can be read offline.
struct BoxContent: Codable {
    var lists: [String: [MessageSummary]] = [:]
    var updated: [String: Date] = [:]
    var boards: [BoardGroup] = []
    var boardsUpdated: Date?
    var messages: [String: Message] = [:]
}

@MainActor
@Observable
final class AppModel {
    private(set) var profiles: [BoxProfile] = []
    var currentID: UUID? {
        didSet {
            UserDefaults.standard.set(currentID?.uuidString, forKey: Keys.current)
            content = currentID.map(loadContent) ?? BoxContent()
            errors = [:]
            loading = []
        }
    }

    private(set) var content = BoxContent()
    /// Lists currently loading, by cache key (`boards` for the board list).
    private(set) var loading: Set<String> = []
    /// Last error per list, by cache key.
    private(set) var errors: [String: String] = [:]

    var current: BoxProfile? { profiles.first { $0.id == currentID } }

    init() {
        if let data = UserDefaults.standard.data(forKey: Keys.profiles),
           let saved = try? JSONDecoder().decode([BoxProfile].self, from: data) {
            profiles = saved
        }
        let stored = UserDefaults.standard.string(forKey: Keys.current).flatMap(UUID.init(uuidString:))
        currentID = profiles.first { $0.id == stored }?.id ?? profiles.first?.id
        // Observers do not run in the initializer.
        content = currentID.map(loadContent) ?? BoxContent()
    }

    // MARK: Profiles

    func save(_ profile: BoxProfile, password: String) {
        KeychainStore.setPassword(password, for: profile.id)
        if let i = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[i] = profile
        } else {
            profiles.append(profile)
        }
        storeProfiles()
        if currentID == nil || currentID == profile.id {
            currentID = profile.id
        }
    }

    func delete(_ profile: BoxProfile) {
        KeychainStore.deletePassword(for: profile.id)
        try? FileManager.default.removeItem(at: contentURL(profile.id))
        profiles.removeAll { $0.id == profile.id }
        storeProfiles()
        if currentID == profile.id { currentID = profiles.first?.id }
    }

    func password(for profile: BoxProfile) -> String {
        KeychainStore.password(for: profile.id) ?? ""
    }

    func client(for profile: BoxProfile, password: String? = nil) -> BoxClient {
        BoxClient(account: BoxAccount(host: profile.host, port: profile.port, callsign: profile.callsign,
                                      password: password ?? self.password(for: profile),
                                      secure: profile.secure))
    }

    private func storeProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: Keys.profiles)
        }
    }

    // MARK: Lists

    func list(_ kind: ListKind) -> [MessageSummary] { content.lists[kind.cacheKey] ?? [] }
    func updated(_ kind: ListKind) -> Date? { content.updated[kind.cacheKey] }
    func isLoading(_ kind: ListKind) -> Bool { loading.contains(kind.cacheKey) }
    func error(_ kind: ListKind) -> String? { errors[kind.cacheKey] }

    var unreadCount: Int { list(.mailbox).filter { $0.isRead == false }.count }
    var isLoadingBoards: Bool { loading.contains(Keys.boards) }
    var boardsError: String? { errors[Keys.boards] }

    /// Loads a list unless it is fresh; `force` always loads (pull to refresh).
    func load(_ kind: ListKind, force: Bool = false) async {
        guard let profile = current else { return }
        let key = kind.cacheKey
        if !force, let date = content.updated[key], Date().timeIntervalSince(date) < 120 { return }
        guard !loading.contains(key) else { return }
        loading.insert(key)
        defer { loading.remove(key) }
        let box = client(for: profile)
        do {
            let items: [MessageSummary]
            switch kind {
            case .new: items = try await box.check()
            case .mailbox: items = try await box.mailbox().reversed()
            case .board(let name): items = try await box.list(board: name).reversed()
            }
            guard currentID == profile.id else { return }
            content.lists[key] = items
            content.updated[key] = Date()
            errors[key] = nil
            persist()
        } catch {
            guard currentID == profile.id else { return }
            errors[key] = Self.describe(error)
        }
    }

    func loadBoards(force: Bool = false) async {
        guard let profile = current else { return }
        if !force, let date = content.boardsUpdated, Date().timeIntervalSince(date) < 3600 { return }
        guard !loading.contains(Keys.boards) else { return }
        loading.insert(Keys.boards)
        defer { loading.remove(Keys.boards) }
        do {
            let groups = try await client(for: profile).boards()
            guard currentID == profile.id else { return }
            content.boards = groups
            content.boardsUpdated = Date()
            errors[Keys.boards] = nil
            persist()
        } catch {
            guard currentID == profile.id else { return }
            errors[Keys.boards] = Self.describe(error)
        }
    }

    // MARK: Messages

    func cachedMessage(_ ref: MessageRef) -> Message? { content.messages[Self.key(ref)] }

    /// Reads a message, from the cache if it is there (messages do not change).
    func message(_ ref: MessageRef, force: Bool = false) async throws -> Message {
        if !force, let cached = cachedMessage(ref) { return cached }
        guard let profile = current else { throw BoxError.invalidAddress }
        let message = try await client(for: profile).read(ref)
        guard currentID == profile.id else { return message }
        content.messages[Self.key(ref)] = message
        markRead(ref)
        persist()
        return message
    }

    private func markRead(_ ref: MessageRef) {
        let key = ListKind.mailbox.cacheKey
        guard var mails = content.lists[key], let i = mails.firstIndex(where: { $0.ref == ref }) else { return }
        mails[i].isRead = true
        content.lists[key] = mails
    }

    private static func key(_ ref: MessageRef) -> String { "\(ref.board)/\(ref.number)" }

    // MARK: Errors

    static func describe(_ error: Error) -> String {
        switch error {
        case BoxError.unauthorized:
            return "Rufzeichen oder Passwort stimmen nicht."
        case BoxError.maintenance:
            return "Die Mailbox ist gerade in Wartung."
        case BoxError.http(let status):
            return "Die Mailbox antwortet mit Fehler \(status)."
        case BoxError.unexpected(let text):
            return text.isEmpty ? "Die Mailbox hat unerwartet geantwortet." : text
        case BoxError.invalidAddress:
            return "Die Adresse der Mailbox ist ungültig."
        case BoxError.invalidName(let name):
            return "„\(name)“ ist kein gültiger Name."
        case BoxError.network(let code, _):
            return networkText(code)
        default:
            return error.localizedDescription
        }
    }

    /// German texts for `URLError` codes; the system texts follow the
    /// app's languages and are often English.
    private static func networkText(_ code: Int) -> String {
        switch URLError.Code(rawValue: code) {
        case .notConnectedToInternet, .dataNotAllowed:
            return "Keine Internetverbindung. Bereits geladene Nachrichten kannst du weiter lesen."
        case .timedOut:
            return "Die Mailbox antwortet nicht. Vielleicht ist sie gerade nicht erreichbar oder die Verbindung ist zu langsam."
        case .cannotFindHost, .dnsLookupFailed:
            return "Die Adresse der Mailbox wurde nicht gefunden. Bitte prüfe sie in den Einstellungen."
        case .cannotConnectToHost:
            return "Die Mailbox nimmt keine Verbindung an. Stimmen Adresse und Port?"
        case .networkConnectionLost:
            return "Die Verbindung zur Mailbox ist abgebrochen. Bitte versuche es noch einmal."
        case .appTransportSecurityRequiresSecureConnection:
            return "iOS hat die unverschlüsselte Verbindung blockiert."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return "Die sichere Verbindung (https) ist fehlgeschlagen. Versuche es mit http."
        case .cancelled:
            return "Abgebrochen."
        default:
            return "Keine Verbindung zur Mailbox (Fehler \(code))."
        }
    }

    // MARK: Disk cache

    private func contentURL(_ id: UUID) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Boxes", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent(id.uuidString + ".json")
    }

    private func loadContent(_ id: UUID) -> BoxContent {
        guard let data = try? Data(contentsOf: contentURL(id)),
              let content = try? JSONDecoder().decode(BoxContent.self, from: data) else { return BoxContent() }
        return content
    }

    private func persist() {
        guard let id = currentID, let data = try? JSONEncoder().encode(content) else { return }
        try? data.write(to: contentURL(id), options: .atomic)
    }

    private enum Keys {
        static let profiles = "profiles"
        static let current = "currentProfile"
        static let boards = "boards"
    }
}
