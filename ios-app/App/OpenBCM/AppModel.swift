// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Network
import Observation
import OpenBCMKit

/// One mailbox the user has set up. The password lives in the Keychain.
/// Without a callsign the mailbox is read as guest.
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

    var isGuest: Bool { callsign.isEmpty }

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

/// What the middle column shows.
enum ListKind: Hashable, Codable {
    case new
    case mailbox
    case board(String)
    case outbox
    case search

    var cacheKey: String {
        switch self {
        case .new: return "new"
        case .mailbox: return "mailbox"
        case .board(let name): return "board:" + name
        case .outbox: return "outbox"
        case .search: return "search"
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
    /// Boards loaded for offline reading, with all their messages.
    var offlineBoards: [String] = []
    var lastSync: Date?
    /// Personal mails fetched for offline reading but not opened yet: the
    /// mailbox marks them read when they are fetched, the app does not.
    var unopened: Set<String> = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lists = try c.decodeIfPresent([String: [MessageSummary]].self, forKey: .lists) ?? [:]
        updated = try c.decodeIfPresent([String: Date].self, forKey: .updated) ?? [:]
        boards = try c.decodeIfPresent([BoardGroup].self, forKey: .boards) ?? []
        boardsUpdated = try c.decodeIfPresent(Date.self, forKey: .boardsUpdated)
        messages = try c.decodeIfPresent([String: Message].self, forKey: .messages) ?? [:]
        offlineBoards = try c.decodeIfPresent([String].self, forKey: .offlineBoards) ?? []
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

    /// Progress of loading for offline reading, nil when idle.
    private(set) var syncProgress: Double?
    private(set) var syncStatus: String?
    private var syncTask: Task<Void, Never>?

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
        case .outbox, .search: return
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
            case .board(let name): items = try await box.list(board: name).reversed()
            case .outbox, .search: return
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
    private func opened(_ ref: MessageRef) {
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

    /// Erases a message on the mailbox; returns the mailbox's words.
    func erase(_ ref: MessageRef) async throws -> String {
        guard let profile = current else { throw BoxError.invalidAddress }
        let text = try await client(for: profile).erase(ref)
        let key = Self.key(ref)
        if let message = content.messages[key] {
            try? FileManager.default.removeItem(at: filesFolder(of: message, profile: profile.id))
        }
        content.messages[key] = nil
        content.unopened.remove(key)
        for (listKey, items) in content.lists {
            content.lists[listKey] = items.filter { $0.ref != ref }
        }
        persist()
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

    var isSyncing: Bool { syncTask != nil }

    /// Loads the mailbox and every board marked for offline reading, with
    /// all messages not stored yet.
    func startSync() {
        guard syncTask == nil, let profile = current else { return }
        syncTask = Task { [weak self] in
            await self?.sync(profile)
            self?.syncTask = nil
            self?.syncProgress = nil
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
                let key = Self.key(item.ref)
                content.messages[key] = message
                for file in message.files where file.isImage && (file.sizeKB ?? 0) <= Self.syncImageLimitKB {
                    _ = try? await attachment(file, of: message, profile: profile, client: box)
                }
                if item.ref.board == profile.callsign, item.isRead == false {
                    content.unopened.insert(key)
                }
                if done % 10 == 9 { persist() }
            } catch BoxError.network(let code, let text) {
                syncStatus = Self.describe(BoxError.network(code: code, text: text))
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
                            client: BoxClient) async throws -> URL {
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

    func newDraft(_ message: OutgoingMessage = OutgoingMessage(to: "", subject: "", text: "")) -> Draft? {
        guard let id = currentID else { return nil }
        return Draft(profileID: id, message: message)
    }

    func saveDraft(_ draft: Draft) {
        var draft = draft
        draft.updated = Date()
        if let i = drafts.firstIndex(where: { $0.id == draft.id }) {
            drafts[i] = draft
        } else {
            drafts.append(draft)
        }
        storeDrafts()
    }

    func deleteDraft(_ draft: Draft) {
        drafts.removeAll { $0.id == draft.id }
        storeDrafts()
    }

    /// Puts a message into the outbox and tries to send it right away.
    func queue(_ draft: Draft) {
        var draft = draft
        draft.state = .queued
        saveDraft(draft)
        Task { await sendQueued() }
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
        guard !isSendingQueue else { return }
        isSendingQueue = true
        defer { isSendingQueue = false }
        var unreachable: Set<UUID> = []
        for draft in drafts where draft.state == .queued {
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
            } catch BoxError.network(let code, let text) {
                if Self.neverReachedBox(code) {
                    // Nothing went out: safe to try again later.
                    setState(draft.id, .queued)
                    unreachable.insert(profile.id)
                } else {
                    setState(draft.id, .unclear("Verbindung während des Sendens abgebrochen (\(text))."))
                }
            } catch BoxError.unauthorized {
                setState(draft.id, .failed(Self.describe(BoxError.unauthorized)))
            } catch {
                setState(draft.id, .failed(Self.describe(error)))
            }
        }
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

    enum Keys {
        static let profiles = "profiles"
        static let current = "currentProfile"
        static let boards = "boards"
        static let keepDays = "keepDays"
    }
}
