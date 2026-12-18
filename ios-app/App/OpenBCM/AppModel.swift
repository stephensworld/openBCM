// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Network
import Observation
import OpenBCMKit

/// One mailbox the user has set up. The password lives in the Keychain.
/// Without a callsign the mailbox is read as guest (web interface only).
struct BoxProfile: Codable, Hashable, Identifiable {
    /// How the app reaches the mailbox.
    enum Connection: String, Codable, Hashable {
        /// The web interface (http or https).
        case web
        /// The terminal over a connected AX.25 link, carried in UDP (AXUDP).
        case axudp
    }

    var id = UUID()
    var name: String
    var host: String
    var port: Int
    /// The login callsign; for AXUDP the own callsign without SSID.
    var callsign: String
    /// https (mailbox behind a web server with a certificate).
    var secure = false
    var connection: Connection = .web
    /// Addresses of the AX.25 link; used with ``Connection/axudp``.
    var axudp = AXUDPSettings()
    /// How the mailbox checks the sysop password.
    var sysopMethod: SysopMethod = .baycom
    /// For a web profile: the AXUDP profile of the same mailbox that sysop
    /// commands go over. The web interface keeps no state between requests,
    /// so it cannot hold the sysop login of an unchanged mailbox.
    var sysopVia: UUID?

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
        connection = try c.decodeIfPresent(Connection.self, forKey: .connection) ?? .web
        axudp = try c.decodeIfPresent(AXUDPSettings.self, forKey: .axudp) ?? AXUDPSettings()
        sysopMethod = try c.decodeIfPresent(SysopMethod.self, forKey: .sysopMethod) ?? .baycom
        sysopVia = try c.decodeIfPresent(UUID.self, forKey: .sysopVia)
    }

    var isGuest: Bool { connection == .web && callsign.isEmpty }
    var isTerminal: Bool { connection == .axudp }

    /// The name, in capitals if it is a callsign (`db0ffl` → `DB0FFL`).
    var title: String {
        let text = name.isEmpty ? host : name
        let isCallsign = text.count <= 10 && text.contains(where: \.isNumber)
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        return isCallsign ? text.uppercased() : text
    }

    /// Address as shown in lists (`44.149.16.7:8080`, `https://db0ffl.de`,
    /// `DB0FFL über AXUDP 44.149.16.7:10093`).
    var address: String {
        if connection == .axudp {
            return "\(axudp.mailboxCallsign) über AXUDP \(axudp.host):\(axudp.port)"
        }
        return secure ? "https://\(host)" + (port == 443 ? "" : ":\(port)") : "\(host):\(port)"
    }
}

/// What the middle column shows.
enum ListKind: Hashable, Codable {
    case new
    case mailbox
    case board(String)
    /// Bulletins of all boards sent to one distribution area (`@FFL`).
    case distribution(String)
    case outbox
    case search
    /// A system page shown as the mailbox's text (`log`, `ps`, `v`, ...).
    case system(SystemPage)
    /// Sysop work: boards, users, passwords (with a sysop password only).
    case sysop

    var cacheKey: String {
        switch self {
        case .new: return "new"
        case .mailbox: return "mailbox"
        case .board(let name): return "board:" + name
        case .distribution(let area): return "at:" + area
        case .outbox: return "outbox"
        case .search: return "search"
        case .system(let page): return "sys:" + page.rawValue
        case .sysop: return "sysop"
        }
    }
}

/// The pages under "System" of the web interface, as mailbox commands.
enum SystemPage: String, CaseIterable, Codable, Hashable, Identifiable {
    case logins = "log"
    case syslog = "slog"
    case forward = "st f"
    case stuck = "d -n u m"
    case unknownBoxes = "p -sfn"
    case processes = "ps"
    case usersOnline = "u"
    case version = "v"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .logins: return "Letzte Logins"
        case .syslog: return "Systemlog"
        case .forward: return "Forward-Status"
        case .stuck: return "Hängende Nachrichten"
        case .unknownBoxes: return "Unbekannte Boxen"
        case .processes: return "Prozesse"
        case .usersOnline: return "Benutzer online"
        case .version: return "Version"
        }
    }

    var symbol: String {
        switch self {
        case .logins: return "person.badge.clock"
        case .syslog: return "doc.text.magnifyingglass"
        case .forward: return "arrow.left.arrow.right"
        case .stuck: return "tray.and.arrow.up"
        case .unknownBoxes: return "questionmark.app"
        case .processes: return "cpu"
        case .usersOnline: return "person.2"
        case .version: return "info.circle"
        }
    }
}

/// Everything shown for one mailbox; kept on disk so it can be read offline.
struct BoxContent: Codable {
    var lists: [String: [MessageSummary]] = [:]
    var updated: [String: Date] = [:]
    var boards: [BoardGroup] = []
    var boardsUpdated: Date?
    /// Message count per board (`DIR BOARDS *`), loaded with the boards.
    var boardStats: [String: BoardStat] = [:]
    var messages: [String: Message] = [:]
    /// Boards loaded for offline reading, with all their messages.
    var offlineBoards: [String] = []
    /// Bulletins of others the user removed from view on this device only.
    var hidden: Set<String> = []
    /// Boards (`WXCAM`) and distribution areas (`@FFL`) pinned at the top of
    /// the sidebar, in the order they were added.
    var favorites: [String] = []
    var lastSync: Date?
    /// Personal mails fetched for offline reading but not opened yet: the
    /// mailbox marks them read when they are fetched, the app does not.
    var unopened: Set<String> = []
    /// The mailbox's sysop (`INFO`), for "Sysop kontaktieren".
    var sysopCall: String?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lists = try c.decodeIfPresent([String: [MessageSummary]].self, forKey: .lists) ?? [:]
        sysopCall = try c.decodeIfPresent(String.self, forKey: .sysopCall)
        updated = try c.decodeIfPresent([String: Date].self, forKey: .updated) ?? [:]
        boards = try c.decodeIfPresent([BoardGroup].self, forKey: .boards) ?? []
        boardsUpdated = try c.decodeIfPresent(Date.self, forKey: .boardsUpdated)
        boardStats = try c.decodeIfPresent([String: BoardStat].self, forKey: .boardStats) ?? [:]
        messages = try c.decodeIfPresent([String: Message].self, forKey: .messages) ?? [:]
        offlineBoards = try c.decodeIfPresent([String].self, forKey: .offlineBoards) ?? []
        favorites = try c.decodeIfPresent([String].self, forKey: .favorites) ?? []
        hidden = try c.decodeIfPresent(Set<String>.self, forKey: .hidden) ?? []
        lastSync = try c.decodeIfPresent(Date.self, forKey: .lastSync)
        unopened = try c.decodeIfPresent(Set<String>.self, forKey: .unopened) ?? []
    }
}

/// A message written in the app: a draft, waiting in the outbox, or sent.
struct Draft: Codable, Hashable, Identifiable {
    enum State: Codable, Hashable {
        case draft
        case queued
        case sending
        case failed(String)
        /// Sent, but the mailbox's answer did not say whether it was stored.
        /// Never sent again by itself.
        case unclear(String)
        case sent(number: Int?, date: Date)

        /// Only on the user's word: after a refusal or an unclear answer.
        var canResend: Bool {
            switch self {
            case .failed, .unclear: return true
            default: return false
            }
        }
    }

    var id = UUID()
    var profileID: UUID
    var message: OutgoingMessage
    var state: State = .draft
    var updated = Date()

    var isSent: Bool { if case .sent = state { return true } else { return false } }
}

@MainActor
@Observable
final class AppModel {
    private(set) var profiles: [BoxProfile] = []
    var currentID: UUID? {
        didSet {
            UserDefaults.standard.set(currentID?.uuidString, forKey: Keys.current)
            switchContent()
        }
    }

    private(set) var content = BoxContent()
    /// Lists currently loading, by cache key (`boards` for the board list).
    private(set) var loading: Set<String> = []
    /// Last error per list, by cache key.
    private(set) var errors: [String: String] = [:]

    /// All drafts and outbox messages of all mailboxes.
    private(set) var drafts: [Draft] = []
    private var isSendingQueue = false
    /// Set when a message is queued during a running pass of the outbox.
    private var sendAgain = false
    /// Drafts open in the editor: the outbox leaves them alone.
    private(set) var editingDrafts: Set<UUID> = []
    /// Open terminal links (AXUDP), one per mailbox, with what they were made from.
    @ObservationIgnored private var terminals: [UUID: (key: TerminalKey, client: TerminalClient)] = [:]
    /// Profiles whose sysop password the mailbox took in this app run.
    private(set) var sysopVerified: Set<UUID> = []
    /// Connection log of each AXUDP mailbox, kept while the app runs.
    @ObservationIgnored private var linkLogs: [UUID: LinkLog] = [:]

    func linkLog(for id: UUID) -> LinkLog {
        if let log = linkLogs[id] { return log }
        let log = LinkLog()
        linkLogs[id] = log
        return log
    }

    private struct TerminalKey: Equatable {
        var settings: AXUDPSettings
        var password: String
    }

    /// Progress of loading for offline reading, nil when idle.
    private(set) var syncProgress: Double?
    private(set) var syncStatus: String?
    private var syncTask: Task<Void, Never>?
    private var syncToken: UUID?

    private(set) var isOnline = true
    private let pathMonitor = NWPathMonitor()

    var current: BoxProfile? { profiles.first { $0.id == currentID } }

    init() {
        if let data = UserDefaults.standard.data(forKey: Keys.profiles),
           let saved = try? JSONDecoder().decode([BoxProfile].self, from: data) {
            profiles = saved
        }
        drafts = Self.loadDrafts()
        let stored = UserDefaults.standard.string(forKey: Keys.current).flatMap(UUID.init(uuidString:))
        currentID = profiles.first { $0.id == stored }?.id ?? profiles.first?.id
        // Observers do not run in the initializer.
        switchContent()

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                let cameOnline = online && !self.isOnline
                self.isOnline = online
                if cameOnline { await self.sendQueued() }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "openbcm.path"))
    }

    private func switchContent() {
        syncTask?.cancel()
        syncTask = nil
        syncToken = nil
        syncProgress = nil
        syncStatus = nil
        content = currentID.map(loadContent) ?? BoxContent()
        errors = [:]
        loading = []
        purgeOldMessages()
    }

    // MARK: Profiles

    func save(_ profile: BoxProfile, password: String) {
        if profile.isGuest {
            KeychainStore.deletePassword(for: profile.id)
        } else {
            KeychainStore.setPassword(password, for: profile.id)
        }
        closeLink(profile.id)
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
        closeLink(profile.id)
        KeychainStore.deletePassword(for: profile.id)
        KeychainStore.deleteSecrets(for: profile.id)
        try? FileManager.default.removeItem(at: contentURL(profile.id))
        try? FileManager.default.removeItem(at: filesRoot(profile.id))
        profiles.removeAll { $0.id == profile.id }
        drafts.removeAll { $0.profileID == profile.id }
        storeDrafts()
        storeProfiles()
        if currentID == profile.id { currentID = profiles.first?.id }
    }

    func password(for profile: BoxProfile) -> String {
        KeychainStore.password(for: profile.id) ?? ""
    }

    /// The way to the mailbox. With `password` (the editor's connection
    /// test) a terminal link of its own is made; close it with ``closeTestLink(_:)``.
    func client(for profile: BoxProfile, password: String? = nil) -> any MailboxService {
        switch profile.connection {
        case .web:
            return BoxClient(account: BoxAccount(host: profile.host, port: profile.port, callsign: profile.callsign,
                                                 password: password ?? self.password(for: profile),
                                                 secure: profile.secure))
        case .axudp:
            let key = TerminalKey(settings: profile.axudp, password: password ?? self.password(for: profile))
            if password == nil, let open = terminals[profile.id], open.key == key {
                return open.client
            }
            let client: TerminalClient
            do {
                client = try TerminalClient.axudp(key.settings, password: key.password, log: linkLog(for: profile.id))
            } catch let error as BoxError {
                return UnavailableMailbox(error: error)
            } catch {
                return UnavailableMailbox(error: .invalidAddress)
            }
            if password == nil {
                closeLink(profile.id)
                terminals[profile.id] = (key, client)
            }
            return client
        }
    }

    /// Ends the mailbox's own link before the editor tests a connection,
    /// so that both do not need the same local UDP port at once.
    func releaseLink(of id: UUID) async {
        guard let open = terminals.removeValue(forKey: id) else { return }
        await open.client.disconnect()
    }

    /// Ends a link made for the editor's connection test.
    func closeTestLink(_ service: any MailboxService) async {
        await (service as? TerminalClient)?.disconnect()
    }

    /// Ends the terminal link of a mailbox, if one is open.
    private func closeLink(_ id: UUID) {
        sysopVerified.remove(id)
        guard let open = terminals.removeValue(forKey: id) else { return }
        Task { await open.client.disconnect() }
    }

    // MARK: Sysop

    func sysopPassword(for profile: BoxProfile) -> String {
        KeychainStore.secret(.sysop, for: profile.id) ?? ""
    }

    /// Saves the sysop settings of a profile; they are checked again.
    func saveSysop(_ profile: BoxProfile, password: String) {
        KeychainStore.setSecret(password, .sysop, for: profile.id)
        if let i = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[i].sysopMethod = profile.sysopMethod
            profiles[i].sysopVia = profile.sysopVia
            storeProfiles()
        }
        sysopVerified.remove(profile.id)
    }

    /// AXUDP profiles a web profile can send its sysop commands over.
    var axudpProfiles: [BoxProfile] { profiles.filter(\.isTerminal) }

    /// The AXUDP profile sysop commands of `profile` go over.
    func sysopLink(for profile: BoxProfile) -> BoxProfile? {
        if profile.isTerminal { return profile }
        return profile.sysopVia.flatMap { id in profiles.first { $0.id == id && $0.isTerminal } }
    }

    /// Sysop functions show only once the mailbox has confirmed the sysop
    /// password in this app run (or its asysop.bcm gives sysop rights).
    var hasSysop: Bool {
        guard let profile = current, !profile.isGuest else { return false }
        return sysopVerified.contains(profile.id)
    }

    /// A sysop password is stored for the current mailbox.
    var hasSysopPassword: Bool {
        guard let profile = current, !profile.isGuest else { return false }
        return !sysopPassword(for: profile).isEmpty
    }

    /// Profiles whose old mailbox gives sysop rights through asysop.bcm,
    /// without checking the sysop password.
    private(set) var sysopByAsysop: Set<UUID> = []

    /// Checks a sysop password at the mailbox and keeps it only if the
    /// mailbox takes it. A refused password is not stored.
    func checkSysop(_ profile: BoxProfile, password: String) async throws {
        let previous = sysopPassword(for: profile)
        saveSysop(profile, password: password)
        do {
            try await verifySysop()
        } catch {
            if AppModel.describe(error) == Self.sysopRejected {
                KeychainStore.setSecret(previous == password ? "" : previous, .sysop, for: profile.id)
            }
            throw error
        }
    }

    /// Checks quietly, e.g. at start, whether the mailbox gives sysop
    /// rights: with the stored password, or without one through its
    /// asysop.bcm (web profiles only).
    func verifyStoredSysop() async {
        guard let profile = current, !profile.isGuest, !isSysopVerified else { return }
        guard hasSysopPassword || !profile.isTerminal else { return }
        if !hasSysopPassword {
            guard let web = client(for: profile) as? BoxClient,
                  let text = try? await web.command("PS"),
                  TerminalClient.isSysop(in: text, callsign: profile.callsign),
                  currentID == profile.id
            else { return }
            sysopByAsysop.insert(profile.id)
            sysopVerified.insert(profile.id)
            return
        }
        try? await verifySysop()
    }

    var isSysopVerified: Bool { currentID.map { sysopVerified.contains($0) } ?? false }

    /// Web profiles whose mailbox has no sysop login over the web (an older
    /// OpenBCM without asysop.bcm entry): the app shows what to set up.
    private(set) var sysopNeedsSetup: Set<UUID> = []

    /// What the sysop of an older mailbox has to set up, for this callsign.
    func sysopSetupHint(for profile: BoxProfile) -> String {
        let call = profile.callsign.uppercased()
        return """
        Diese Mailbox ist eine ältere OpenBCM-Version. Sie lehnt SYSOP, MD2 und MD5 über das Web ab. So geht es trotzdem:

        1. In die Datei asysop.bcm im Ordner der Mailbox die Zeile „\(call) HTTP none“ eintragen. Dann hat \(call) bei jeder Webanfrage Sysop-Rechte.
        2. In init.bcm „httpttypw 1“ setzen. Sonst gilt im HamNet nur das Namensfeld als Web-Passwort.
        3. Für \(call) ein sicheres TTY-Passwort setzen (SETU \(call) TTYPW …) und es hier im Profil als Passwort eintragen.

        Die Änderungen wirken sofort, ohne Neustart. Alternativ: die Mailbox auf die aktuelle OpenBCM-Fassung bringen (Sysop-Anmeldung über das Web eingebaut) oder in den Sysop-Einstellungen ein AXUDP-Profil dieser Mailbox wählen.
        """
    }

    static let sysopRejected = "Die Mailbox hat das Sysop-Passwort nicht angenommen."

    /// Runs a command with sysop rights: over the web if the mailbox allows
    /// it, else over AXUDP (the profile's own link or the chosen one).
    private func runSysop(_ command: String, profile: BoxProfile) async throws -> (text: String, web: Bool) {
        let password = sysopPassword(for: profile)
        if !profile.isTerminal, let web = client(for: profile) as? BoxClient {
            do {
                let result = try await web.sysopCommand(command, method: profile.sysopMethod, password: password)
                sysopNeedsSetup.remove(profile.id)
                if result.way == .always { sysopByAsysop.insert(profile.id) } else { sysopByAsysop.remove(profile.id) }
                return (result.text, true)
            } catch BoxClient.SysopError.rejected {
                throw BoxError.unexpected(Self.sysopRejected)
            } catch BoxClient.SysopError.notOffered {
                if sysopLink(for: profile) == nil {
                    sysopNeedsSetup.insert(profile.id)
                    throw BoxError.unexpected(sysopSetupHint(for: profile))
                }
            }
        }
        // Over AXUDP the client checks the rights with PS itself.
        let text = try await sysopClient(for: profile).sysopCommand(command, method: profile.sysopMethod, password: password)
        return (text, false)
    }

    /// The AXUDP link sysop commands go over: the profile's own, or for a
    /// web profile the AXUDP profile of the same mailbox.
    private func sysopClient(for profile: BoxProfile) throws -> TerminalClient {
        guard let link = sysopLink(for: profile) else {
            throw BoxError.unexpected("Für Sysop-Aufgaben fehlt ein AXUDP-Profil dieser Mailbox.")
        }
        guard let client = client(for: link) as? TerminalClient else { throw BoxError.invalidAddress }
        return client
    }

    /// Checks the sysop password at the mailbox.
    func verifySysop() async throws {
        guard let profile = current else { throw BoxError.invalidAddress }
        do {
            let result = try await runSysop("PS", profile: profile)
            if result.web && !TerminalClient.isSysop(in: result.text, callsign: profile.callsign) {
                throw BoxError.unexpected(Self.sysopRejected)
            }
            sysopVerified.insert(profile.id)
        } catch {
            sysopVerified.remove(profile.id)
            throw error
        }
    }

    /// Runs a command with sysop rights; the password is checked each time.
    func sysop(_ command: String) async throws -> String {
        guard let profile = current else { throw BoxError.invalidAddress }
        do {
            let text = try await runSysop(command, profile: profile).text
            sysopVerified.insert(profile.id)
            return text
        } catch {
            if case BoxError.unexpected = error { sysopVerified.remove(profile.id) }
            throw error
        }
    }

    // MARK: Users (sysop)

    /// `U` search: options like `-t`, terms like `c=DB1` or `n=Hans`.
    func searchUsers(_ arguments: String) async throws -> UserSearch {
        Parsers.users(try await sysop("U " + arguments))
    }

    /// `A <call>` with sysop rights; nil if the mailbox does not know it.
    func userDetails(_ call: String) async throws -> UserDetails? {
        Parsers.userDetails(try await sysop("A " + call), call: call)
    }

    /// `SETU <call> <code> <value>`; returns the mailbox's answer.
    func setUser(_ call: String, _ code: String, _ value: String) async throws -> String {
        let command = "SETU \(call) \(code)" + (value.isEmpty ? "" : " \(value)")
        return try await sysop(command).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ends all terminal links, e.g. when the app goes to the background;
    /// the next request opens them again.
    func closeLinks() async {
        for open in terminals.values {
            await open.client.disconnect()
        }
    }

    private func storeProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: Keys.profiles)
        }
    }

    // MARK: Lists

    func list(_ kind: ListKind) -> [MessageSummary] {
        let items = content.lists[kind.cacheKey] ?? []
        guard !content.hidden.isEmpty else { return items }
        return items.filter { !content.hidden.contains(Self.key($0.ref)) }
    }

    /// Removes a message from every list on this device; the mailbox keeps it.
    func hide(_ ref: MessageRef) {
        content.hidden.insert(Self.key(ref))
        persist()
    }

    var hiddenCount: Int { content.hidden.count }

    func showHidden() {
        content.hidden.removeAll()
        persist()
    }

    /// Runs a system page's command and returns the mailbox's text.
    func systemText(_ page: SystemPage) async throws -> String {
        guard let profile = current else { throw BoxError.invalidAddress }
        return try await client(for: profile).command(page.rawValue)
    }

    /// May the user erase on the mailbox? Own messages, others' only with
    /// a sysop password set.
    func mayErase(_ item: MessageSummary) -> Bool { canErase(item) || hasSysop }
    func mayErase(_ message: Message) -> Bool { canErase(message) || hasSysop }

    func updated(_ kind: ListKind) -> Date? { content.updated[kind.cacheKey] }
    func isLoading(_ kind: ListKind) -> Bool { loading.contains(kind.cacheKey) }
    func error(_ kind: ListKind) -> String? { errors[kind.cacheKey] }

    /// Unread for the app: unread on the mailbox, or fetched for offline
    /// reading and not opened yet.
    func isUnread(_ item: MessageSummary) -> Bool {
        item.isRead == false || content.unopened.contains(Self.key(item.ref))
    }

    var unreadCount: Int { list(.mailbox).filter(isUnread).count }
    var isLoadingBoards: Bool { loading.contains(Keys.boards) }
    var boardsError: String? { errors[Keys.boards] }

    /// Loads a list unless it is fresh; `force` always loads (pull to refresh).
    func load(_ kind: ListKind, force: Bool = false) async {
        guard let profile = current else { return }
        switch kind {
        case .outbox, .search, .system, .sysop: return
        case .mailbox where profile.isGuest: return
        default: await loadList(kind, profile: profile, force: force)
        }
    }

    private func loadList(_ kind: ListKind, profile: BoxProfile, force: Bool) async {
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
            case .board(let name): items = try await box.list(board: name, newest: 100).reversed()
            case .distribution(let area): items = try await box.check(at: area)
            case .outbox, .search, .system, .sysop: return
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
            let box = client(for: profile)
            let groups = try await box.boards()
            guard currentID == profile.id else { return }
            content.boards = groups
            content.boardsUpdated = Date()
            errors[Keys.boards] = nil
            persist()
            // Counts are a nice extra: a mailbox that does not answer
            // `DIR BOARDS *` still shows its boards.
            if let stats = try? await box.boardStats(), !stats.isEmpty, currentID == profile.id {
                content.boardStats = stats
                persist()
            }
        } catch {
            guard currentID == profile.id else { return }
            errors[Keys.boards] = Self.describe(error)
        }
    }

    // MARK: Messages

    func cachedMessage(_ ref: MessageRef) -> Message? { content.messages[Self.key(ref)] }

    /// Reads a message, from the cache if it is there (messages do not change).
    func message(_ ref: MessageRef, force: Bool = false) async throws -> Message {
        if !force, let cached = cachedMessage(ref) {
            // Stored by a version that did not know attachments yet: look
            // again once, if the mailbox is reachable.
            if cached.attachments == nil, isOnline,
               let fresh = try? await message(ref, force: true) {
                return fresh
            }
            opened(ref)
            return cached
        }
        guard let profile = current else { throw BoxError.invalidAddress }
        let message = try await client(for: profile).read(ref)
        guard currentID == profile.id else { return message }
        content.messages[Self.key(ref)] = message
        opened(ref)
        persist()
        return message
    }

    /// The user opened a message: it is read now.
    func opened(_ ref: MessageRef) {
        let key = Self.key(ref)
        var changed = content.unopened.remove(key) != nil
        let listKey = ListKind.mailbox.cacheKey
        if var mails = content.lists[listKey], let i = mails.firstIndex(where: { $0.ref == ref }),
           mails[i].isRead != true {
            mails[i].isRead = true
            content.lists[listKey] = mails
            changed = true
        }
        if changed { persist() }
    }

    /// May the user erase this message? Own mails and own bulletins.
    func canErase(_ message: Message) -> Bool {
        guard let profile = current, !profile.isGuest else { return false }
        return message.ref.board == profile.callsign || message.from == profile.callsign
    }

    /// May the user erase this list entry? Own mails and own bulletins.
    func canErase(_ item: MessageSummary) -> Bool {
        guard let profile = current, !profile.isGuest else { return false }
        return item.ref.board == profile.callsign || item.from == profile.callsign
    }

    /// Mails of the personal mailbox already read, which may be erased.
    var readMails: [MessageSummary] {
        list(.mailbox).filter { !isUnread($0) && canErase($0) }
    }

    /// Erases every read mail of the personal mailbox; returns how many.
    func eraseReadMails() async throws -> Int {
        var count = 0
        for item in readMails {
            _ = try await erase(item.ref)
            count += 1
        }
        return count
    }

    /// Is `name` a board of this mailbox (not a callsign)?
    func isBoard(_ name: String) -> Bool {
        let name = name.uppercased()
        return content.boards.contains { $0.name == name || $0.boards.contains(name) }
    }

    /// Erases a message on the mailbox; returns the mailbox's words.
    func erase(_ ref: MessageRef) async throws -> String {
        guard let profile = current else { throw BoxError.invalidAddress }
        let own = ref.board == profile.callsign
            || content.messages[Self.key(ref)]?.from == profile.callsign
            || content.lists.values.contains { $0.contains { $0.ref == ref && $0.from == profile.callsign } }
        let text: String
        if !own && hasSysop {
            text = try await sysop("ERASE \(try BoxClient.checkedName(ref.board)) \(ref.number)")
        } else {
            text = try await client(for: profile).erase(ref)
        }
        guard Parsers.eraseConfirmed(text) else {
            throw BoxError.unexpected(text.isEmpty ? "Die Mailbox hat das Löschen nicht bestätigt." : text)
        }
        let key = Self.key(ref)
        var folder: URL?
        updateContent(of: profile.id) { content in
            if let message = content.messages[key] { folder = filesFolder(of: message, profile: profile.id) }
            content.messages[key] = nil
            content.unopened.remove(key)
            for (listKey, items) in content.lists {
                content.lists[listKey] = items.filter { $0.ref != ref }
            }
        }
        if let folder { try? FileManager.default.removeItem(at: folder) }
        return text
    }

    static func key(_ ref: MessageRef) -> String { "\(ref.board)/\(ref.number)" }

    // MARK: Search

    /// Stored messages whose title, sender or text contain `query`, newest first.
    func search(_ query: String) -> [Message] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        return content.messages.values
            .filter {
                $0.subject.localizedCaseInsensitiveContains(q) || $0.from.localizedCaseInsensitiveContains(q)
                    || $0.to.localizedCaseInsensitiveContains(q) || $0.body.localizedCaseInsensitiveContains(q)
            }
            .sorted { ($0.date ?? .distantPast, $0.ref.number) > ($1.date ?? .distantPast, $1.ref.number) }
    }

    var storedMessageCount: Int { content.messages.count }

    // MARK: Offline

    func isOffline(_ board: String) -> Bool { content.offlineBoards.contains(board) }

    func setOffline(_ board: String, _ on: Bool) {
        content.offlineBoards.removeAll { $0 == board }
        if on { content.offlineBoards.append(board) }
        content.offlineBoards.sort()
        persist()
    }

    // MARK: Favorites

    func isFavorite(_ board: String) -> Bool { content.favorites.contains(board) }

    func setFavorite(_ board: String, _ on: Bool) {
        content.favorites.removeAll { $0 == board }
        if on { content.favorites.append(board) }
        persist()
    }

    func moveFavorites(from source: IndexSet, to destination: Int) {
        content.favorites.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    var isSyncing: Bool { syncTask != nil }

    /// Loads the mailbox and every board marked for offline reading, with
    /// all messages not stored yet.
    func startSync() {
        guard syncTask == nil, let profile = current else { return }
        let token = UUID()
        syncToken = token
        syncTask = Task { [weak self] in
            await self?.sync(profile)
            // Only if no other sync started meanwhile (after a switch).
            guard let self, self.syncToken == token else { return }
            self.syncTask = nil
            self.syncProgress = nil
        }
    }

    func cancelSync() {
        syncTask?.cancel()
    }

    private func sync(_ profile: BoxProfile) async {
        syncProgress = 0
        syncStatus = "Listen werden geladen …"
        var kinds: [ListKind] = profile.isGuest ? [] : [.mailbox]
        kinds += content.offlineBoards.map { ListKind.board($0) }
        for kind in kinds {
            if Task.isCancelled { break }
            await loadList(kind, profile: profile, force: true)
        }
        let box = client(for: profile)
        let wanted = kinds.flatMap { list($0) }.filter { cachedMessage($0.ref) == nil }
        var done = 0
        var failed = 0
        for item in wanted {
            if Task.isCancelled || currentID != profile.id { break }
            syncStatus = "Nachricht \(done + 1) von \(wanted.count)"
            do {
                let message = try await box.read(item.ref)
                // The user may have switched mailboxes meanwhile.
                guard currentID == profile.id, !Task.isCancelled else { break }
                let key = Self.key(item.ref)
                content.messages[key] = message
                // Over a radio link only small pictures come along.
                let limit = profile.isTerminal ? Self.syncImageLimitTerminalKB : Self.syncImageLimitKB
                for file in message.files where file.isImage && (file.sizeKB ?? 0) <= limit {
                    _ = try? await attachment(file, of: message, profile: profile, client: box)
                }
                guard currentID == profile.id else { break }
                if item.ref.board == profile.callsign, item.isRead == false {
                    content.unopened.insert(key)
                }
                if done % 10 == 9 { persist() }
            } catch let error as BoxError where error.networkCode != nil {
                guard currentID == profile.id else { return }
                syncStatus = Self.describe(error)
                persist()
                return
            } catch {
                failed += 1
            }
            done += 1
            syncProgress = Double(done) / Double(max(wanted.count, 1))
        }
        guard currentID == profile.id else { return }
        content.lastSync = Date()
        persist()
        if Task.isCancelled {
            syncStatus = "Abgebrochen nach \(done) Nachrichten."
        } else if wanted.isEmpty {
            syncStatus = "Alles ist schon offline verfügbar."
        } else {
            syncStatus = failed == 0 ? "\(done) Nachrichten offline verfügbar."
                : "\(done - failed) Nachrichten geladen, \(failed) nicht lesbar."
        }
    }

    /// Removes stored bulletins older than the chosen number of days (the
    /// personal mailbox stays).
    func purgeOldMessages() {
        let days = UserDefaults.standard.object(forKey: Keys.keepDays) as? Int ?? 60
        guard days > 0, let profile = current else { return }
        let limit = Date().addingTimeInterval(-Double(days) * 86_400)
        let before = content.messages.count
        content.messages = content.messages.filter { _, m in
            m.ref.board == profile.callsign || (m.date ?? Date()) >= limit
        }
        if content.messages.count != before { persist() }
        // Files of messages no longer stored.
        let keep = Set(content.messages.values.map { filesFolder(of: $0, profile: profile.id).lastPathComponent })
        let root = filesRoot(profile.id)
        for folder in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where !keep.contains(folder) {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(folder))
        }
    }

    // MARK: Attachments

    /// Images up to this size come along when syncing for offline reading.
    static let syncImageLimitKB = 1024
    static let syncImageLimitTerminalKB = 64

    private func filesRoot(_ profileID: UUID) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Files", isDirectory: true)
            .appendingPathComponent(profileID.uuidString, isDirectory: true)
    }

    private func filesFolder(of message: Message, profile: UUID) -> URL {
        let id = message.bid.map { "bid-" + $0 } ?? "\(message.ref.board)-\(message.ref.number)"
        return filesRoot(profile).appendingPathComponent(Self.safeFileName(id), isDirectory: true)
    }

    private func fileURL(_ file: Attachment, of message: Message, profile: UUID) -> URL {
        filesFolder(of: message, profile: profile).appendingPathComponent(Self.safeFileName(file.name))
    }

    static func safeFileName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-+ "))
        var cleaned = String(String.UnicodeScalarView(name.unicodeScalars.map { allowed.contains($0) ? $0 : "_" }))
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return cleaned.isEmpty ? "datei" : String(cleaned.prefix(120))
    }

    /// Pictures load when the message opens; over a radio link only small ones.
    func loadsByItself(_ file: Attachment) -> Bool {
        guard current?.isTerminal == true else { return true }
        return (file.sizeKB ?? 0) <= Self.syncImageLimitTerminalKB
    }

    /// The stored copy of an attachment, if it was loaded before.
    func storedAttachment(_ file: Attachment, of message: Message) -> URL? {
        guard let id = currentID else { return nil }
        let url = fileURL(file, of: message, profile: id)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The attachment as a file on this device, loaded from the mailbox
    /// the first time and kept for offline use.
    func attachment(_ file: Attachment, of message: Message) async throws -> URL {
        guard let profile = current else { throw BoxError.invalidAddress }
        return try await attachment(file, of: message, profile: profile, client: client(for: profile))
    }

    private func attachment(_ file: Attachment, of message: Message, profile: BoxProfile,
                            client: any MailboxService) async throws -> URL {
        let url = fileURL(file, of: message, profile: profile.id)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let data = try await client.download(file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: Drafts and outbox

    var currentDrafts: [Draft] {
        drafts.filter { $0.profileID == currentID }.sorted { $0.updated > $1.updated }
    }

    /// Messages waiting to be sent or that failed, for the badge.
    var outboxCount: Int {
        currentDrafts.filter {
            switch $0.state {
            case .queued, .sending, .failed, .unclear: return true
            default: return false
            }
        }.count
    }

    /// The mailbox's sysop, from `INFO` (`Sysop:       DB1ABC (Max)`).
    func loadSysopCall() async throws -> String {
        guard let profile = current else { throw BoxError.invalidAddress }
        if let call = content.sysopCall { return call }
        let text = try await client(for: profile).command("INFO")
        guard let call = Parsers.sysopCall(text) else {
            throw BoxError.unexpected("Die Mailbox nennt ihren Sysop nicht.")
        }
        guard currentID == profile.id else { return call }
        content.sysopCall = call
        persist()
        return call
    }

    func newDraft(_ message: OutgoingMessage = OutgoingMessage(to: "", subject: "", text: "")) -> Draft? {
        guard let id = currentID else { return nil }
        return Draft(profileID: id, message: message)
    }

    /// The outbox leaves a draft alone while it is open in the editor.
    func beginEditing(_ id: UUID) { editingDrafts.insert(id) }

    func endEditing(_ id: UUID) {
        editingDrafts.remove(id)
        if drafts.contains(where: { $0.id == id && $0.state == .queued }) {
            Task { await sendQueued() }
        }
    }

    /// Whether a stored draft is out of the user's hands: being sent or sent.
    private func isGone(_ id: UUID) -> Bool {
        guard let stored = drafts.first(where: { $0.id == id }) else { return false }
        if stored.isSent || stored.state == .sending { return true }
        return false
    }

    /// Saves a draft. Refused (false) once it is being sent or was sent, so
    /// an editor left open cannot put it back into the outbox.
    @discardableResult
    func saveDraft(_ draft: Draft) -> Bool {
        guard !isGone(draft.id) else { return false }
        var draft = draft
        draft.updated = Date()
        if let i = drafts.firstIndex(where: { $0.id == draft.id }) {
            drafts[i] = draft
        } else {
            drafts.append(draft)
        }
        storeDrafts()
        return true
    }

    func deleteDraft(_ draft: Draft) {
        drafts.removeAll { $0.id == draft.id }
        storeDrafts()
    }

    /// Puts a message into the outbox and tries to send it right away.
    @discardableResult
    func queue(_ draft: Draft) -> Bool {
        var draft = draft
        draft.state = .queued
        guard saveDraft(draft) else { return false }
        Task { await sendQueued() }
        return true
    }

    /// Marks a message whose fate was unclear as sent, after the user
    /// checked the mailbox.
    func markSent(_ draft: Draft) {
        setState(draft.id, .sent(number: nil, date: Date()))
    }

    /// Sends everything in the outbox of all mailboxes. A message that
    /// cannot reach its mailbox stays in the outbox; one the mailbox
    /// refused is marked failed, and one that may have arrived is marked
    /// unclear. Neither is sent again by itself, so nothing goes out twice.
    func sendQueued() async {
        guard !isSendingQueue else {
            sendAgain = true
            return
        }
        isSendingQueue = true
        defer { isSendingQueue = false }
        var unreachable: Set<UUID> = []
        repeat {
        sendAgain = false
        for draft in drafts where draft.state == .queued && !editingDrafts.contains(draft.id) {
            // The list was copied when the loop began: look again.
            guard drafts.contains(where: { $0.id == draft.id && $0.state == .queued }) else { continue }
            guard !unreachable.contains(draft.profileID),
                  let profile = profiles.first(where: { $0.id == draft.profileID }), !profile.isGuest
            else { continue }
            setState(draft.id, .sending)
            do {
                let result = try await client(for: profile).send(draft.message)
                switch result.outcome {
                case .stored:
                    setState(draft.id, .sent(number: result.number, date: Date()))
                    if profile.id == currentID { content.updated[ListKind.mailbox.cacheKey] = nil }
                case .refused:
                    setState(draft.id, .failed(result.text.isEmpty ? "Die Mailbox hat die Nachricht nicht angenommen." : result.text))
                case .unclear:
                    setState(draft.id, .unclear(result.text))
                }
            } catch let error as BoxError where error.networkCode != nil {
                if Self.neverReachedBox(error.networkCode ?? 0) {
                    // Nothing went out: safe to try again later.
                    setState(draft.id, .queued)
                    unreachable.insert(profile.id)
                } else {
                    var text = ""
                    if case let .network(_, systemText) = error { text = systemText }
                    if case let .link(_, linkText) = error { text = linkText }
                    setState(draft.id, .unclear("Verbindung während des Sendens abgebrochen (\(text))."))
                }
            } catch BoxError.unauthorized {
                setState(draft.id, .failed(Self.describe(BoxError.unauthorized)))
            } catch {
                setState(draft.id, .failed(Self.describe(error)))
            }
        }
        } while sendAgain
        // Sent messages stay visible for a week.
        let weekAgo = Date().addingTimeInterval(-7 * 86_400)
        let before = drafts.count
        drafts.removeAll { draft in
            if case .sent(_, let date) = draft.state { return date < weekAgo }
            return false
        }
        if drafts.count != before { storeDrafts() }
    }

    /// Network errors that happen before a request leaves the device.
    private static func neverReachedBox(_ code: Int) -> Bool {
        [URLError.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
         .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
         .callIsActive, .appTransportSecurityRequiresSecureConnection,
         .secureConnectionFailed, .serverCertificateUntrusted,
         .serverCertificateHasBadDate, .serverCertificateNotYetValid,
         .serverCertificateHasUnknownRoot]
            .map(\.rawValue).contains(code)
    }

    private func setState(_ id: UUID, _ state: Draft.State) {
        guard let i = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts[i].state = state
        drafts[i].updated = Date()
        storeDrafts()
    }

    private static var draftsURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("drafts.json")
    }

    private static func loadDrafts() -> [Draft] {
        guard let data = try? Data(contentsOf: draftsURL),
              var drafts = try? JSONDecoder().decode([Draft].self, from: data) else { return [] }
        for i in drafts.indices {
            switch drafts[i].state {
            case .sending:
                // Cut short by quitting the app: it may have arrived.
                drafts[i].state = .unclear("Das Senden wurde unterbrochen.")
            case .failed(let text):
                // Earlier versions missed confirmations in some languages.
                let page = PageText(data: Data("<pre>\n\(text)\n</pre>".utf8))
                let result = Parsers.sendResult(page)
                if result.outcome == .stored {
                    drafts[i].state = .sent(number: result.number, date: drafts[i].updated)
                } else if result.outcome == .unclear {
                    drafts[i].state = .unclear(text)
                }
            default:
                break
            }
        }
        return drafts
    }

    private func storeDrafts() {
        if let data = try? JSONEncoder().encode(drafts) {
            try? data.write(to: Self.draftsURL, options: .atomic)
        }
    }

    // MARK: Errors

    static func describe(_ error: Error) -> String {
        switch error {
        case BoxError.unauthorized:
            return "Rufzeichen oder Passwort stimmen nicht."
        case BoxError.noGuestAccess:
            return "Diese Mailbox bietet keinen Gastzugang. Zum Lesen brauchst du ein Rufzeichen mit Passwort."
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
        case BoxError.link(_, let text):
            return text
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

    /// Changes the stored content of a mailbox, whether or not it is still
    /// the one shown: after an await the user may have switched.
    private func updateContent(of id: UUID, _ change: (inout BoxContent) -> Void) {
        if id == currentID {
            change(&content)
            persist()
            return
        }
        var other = loadContent(id)
        change(&other)
        if let data = try? JSONEncoder().encode(other) {
            try? data.write(to: contentURL(id), options: .atomic)
        }
    }

    enum Keys {
        static let profiles = "profiles"
        static let current = "currentProfile"
        static let boards = "boards"
        static let keepDays = "keepDays"
    }
}
