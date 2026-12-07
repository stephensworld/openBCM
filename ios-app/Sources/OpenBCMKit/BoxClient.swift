// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Address and login of one mailbox.
public struct BoxAccount: Hashable, Codable, Sendable {
    public var host: String
    public var port: Int
    public var callsign: String
    public var password: String
    /// https instead of http, for mailboxes behind a web server with a certificate.
    public var secure: Bool

    /// Without a callsign the app reads as the mailbox's guest.
    public var isGuest: Bool { callsign.isEmpty }

    public init(host: String, port: Int = 8080, callsign: String, password: String, secure: Bool = false) {
        self.host = host.trimmingCharacters(in: .whitespaces)
        self.port = port
        self.secure = secure
        self.callsign = callsign.trimmingCharacters(in: .whitespaces).uppercased()
        self.password = password
    }
}

public enum BoxError: Error, Equatable, Sendable {
    /// Wrong callsign or password (HTTP 401).
    case unauthorized
    /// The mailbox has no guest access; reading needs a callsign.
    case noGuestAccess
    /// The mailbox is switched to maintenance (HTTP 503).
    case maintenance
    /// Another HTTP status.
    case http(Int)
    /// The mailbox answered, but not with what was asked for; carries its words.
    case unexpected(String)
    /// The address is not a valid host.
    case invalidAddress
    /// A board name or callsign with characters the mailbox does not accept.
    case invalidName(String)
    /// No connection; `code` is the `URLError` code (offline, timeout,
    /// host unknown, ...), `text` the system's words.
    case network(code: Int, text: String)
    /// A terminal link (AX.25) failed; `code` as for ``network(code:text:)``
    /// (cannot connect, timed out, connection lost), `text` says why in
    /// words for the user.
    case link(code: Int, text: String)

    /// The `URLError` code of a network or link failure.
    public var networkCode: Int? {
        switch self {
        case let .network(code, _), let .link(code, _): return code
        default: return nil
        }
    }
}

/// One HTTP exchange; replaced by a fake in tests.
public protocol BoxTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

/// `URLSession` without cookies or cache: the mailbox gets the login with
/// every request.
public struct URLSessionTransport: BoxTransport {
    private let session: URLSession

    public init(timeout: TimeInterval = 30) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 4
        session = URLSession(configuration: config)
    }

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        // Completion-handler form: the async `data(for:)` of the open-source
        // Foundation can hang, this form works the same everywhere.
        try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    let code = (error as? URLError)?.errorCode ?? (error as NSError).code
                    continuation.resume(throwing: BoxError.network(code: code, text: error.localizedDescription))
                } else {
                    continuation.resume(returning: (data ?? Data(), (response as? HTTPURLResponse)?.statusCode ?? 0))
                }
            }
            task.resume()
        }
    }
}

/// Access to one mailbox through its web interface.
///
/// Every call runs one mailbox command over `/cmd` and reads its terminal
/// output. The `X-BCM-Client` header asks mailboxes with a modern web view
/// for the plain text view; other mailboxes ignore it.
public struct BoxClient: Sendable {
    public let account: BoxAccount
    private let transport: BoxTransport

    /// The mailbox takes commands of at most 59 characters.
    static let maxCommandLength = 59

    /// How many of the newest bulletins "Neue Bulletins" shows.
    public static let newestCount = 300

    public init(account: BoxAccount, transport: BoxTransport = URLSessionTransport()) {
        self.account = account
        self.transport = transport
    }

    // MARK: Commands

    /// Checks address and login; returns the number of mails in the mailbox.
    @discardableResult
    public func verifyLogin() async throws -> Int {
        try await mailbox().count
    }

    public func boards() async throws -> [BoardGroup] {
        Parsers.boards(try await run("DIR BOARDS"))
    }

    public func boardStats() async throws -> [String: BoardStat] {
        Parsers.boardStats(try await run("DIR BOARDS *"))
    }

    /// The newest bulletins of all boards (`CHECK`), newest first.
    public func check() async throws -> [MessageSummary] {
        // Always the newest ones: a plain CHECK lists only what came since
        // the user's last check mark, which may be nothing.
        Parsers.check(try await run("CHECK -\(Self.newestCount)"))
    }

    /// The newest bulletins sent to a distribution area (`CHECK @FFL`).
    public func check(at area: String) async throws -> [MessageSummary] {
        let name = try Self.checkedName(area)
        return Parsers.check(try await run("CHECK @\(name) -100"))
    }

    /// The newest `count` messages of a board, oldest first as the mailbox lists them.
    public func list(board: String, newest count: Int = 100) async throws -> [MessageSummary] {
        let name = try Self.checkedName(board)
        return Parsers.boardDirectory(try await run("DIR \(name) -\(count)"))
    }

    /// The personal mailbox of the logged-in callsign.
    public func mailbox() async throws -> [MessageSummary] {
        Parsers.mailbox(try await run("DIR"), owner: account.callsign)
    }

    /// Checks that the mailbox can be read (as user or guest); returns the
    /// number of board groups.
    @discardableResult
    public func verifyReading() async throws -> Int {
        try await boards().count
    }

    public func read(_ ref: MessageRef) async throws -> Message {
        let name = try Self.checkedName(ref.board)
        let page = try await run("READ \(name) \(ref.number)")
        guard let message = Parsers.message(page, ref: ref) else {
            throw BoxError.unexpected(page.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return message
    }

    public func erase(_ ref: MessageRef) async throws -> String {
        let name = try Self.checkedName(ref.board)
        return try await run("ERASE \(name) \(ref.number)").text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func send(_ message: OutgoingMessage) async throws -> SendResult {
        // The mailbox looks each field up by its name in the whole form, so
        // the free text goes last and cannot hide the fields before it.
        let form: [(String, String)] = [
            ("to", message.to.trimmingCharacters(in: .whitespaces)),
            ("subj", message.subject),
            ("life", message.lifetime.map(String.init) ?? ""),
            ("text", Self.safeText(message.text)),
        ]
        var request = try makeRequest(path: "/sendok", query: [])
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncode(form).data(using: .utf8)
        let page = try await perform(request)
        return Parsers.sendResult(page)
    }

    /// Any mailbox command, for the command line; returns the plain text.
    /// The binary part of a message, byte for byte.
    public func download(_ attachment: Attachment) async throws -> Data {
        guard attachment.path.hasPrefix("/bread/"),
              let encoded = attachment.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              !account.host.isEmpty, !account.host.contains("/") else {
            throw BoxError.invalidAddress
        }
        var components = URLComponents()
        components.scheme = account.secure ? "https" : "http"
        components.host = account.host
        components.port = account.port
        guard let base = components.url, let url = URL(string: base.absoluteString + encoded) else {
            throw BoxError.invalidAddress
        }
        let (data, status) = try await fetch(request(url))
        switch status {
        case 200 where !data.isEmpty: return data
        case 200: throw BoxError.unexpected("Leere Datei")
        case 401: throw BoxError.unauthorized
        case 503: throw BoxError.maintenance
        default: throw BoxError.http(status)
        }
    }

    public func command(_ command: String) async throws -> String {
        try await run(command).text
    }

    // MARK: Sysop

    /// How a mailbox gives sysop rights over the web.
    public enum SysopWay: Sendable, Equatable {
        /// The call is in the mailbox's asysop.bcm (`CALL HTTP none`):
        /// every request runs as sysop.
        case always
        /// The mailbox answers SYSOP/MD2/MD5 with a challenge and takes the
        /// answer in the `X-BCM-Sysop` header of the next request.
        case challenge
    }

    public enum SysopError: Error, Equatable, Sendable {
        /// The mailbox refuses sysop logins over the web (an unchanged
        /// OpenBCM: "Command not available via HTTP.") and the call is not
        /// in its asysop.bcm.
        case notOffered
        /// The mailbox did not take the password.
        case rejected
    }

    /// Runs `command` with sysop rights over the web, logging in for this
    /// one request; throws ``SysopError``.
    public func sysopCommand(_ command: String, method: SysopMethod, password: String) async throws -> (text: String, way: SysopWay) {
        guard command.count <= Self.maxCommandLength else { throw BoxError.invalidName(command) }
        // Without a password: only what the mailbox's asysop.bcm gives.
        if password.isEmpty {
            let ps = try await run("PS").text
            guard TerminalClient.isSysop(in: ps, callsign: account.callsign) else { throw SysopError.rejected }
            return (try await run(command).text, .always)
        }
        // The password check comes first wherever the mailbox offers it, so
        // a wrong password is refused even if asysop.bcm would let one in.
        let reply = try await run(method.command).text
        guard let answer = reply.split(whereSeparator: \.isNewline).lazy
            .compactMap({ method.answer(to: String($0).trimmingCharacters(in: .whitespaces), password: password) })
            .first
        else {
            // An older mailbox: sysop rights only through asysop.bcm, where
            // the mailbox does not check this password.
            let ps = try await run("PS").text
            guard TerminalClient.isSysop(in: ps, callsign: account.callsign) else { throw SysopError.notOffered }
            return (try await run(command).text, .always)
        }
        var request = try makeRequest(path: "/cmd", query: [("cmd", command)])
        request.setValue(answer, forHTTPHeaderField: "X-BCM-Sysop")
        let text = try await perform(request).text
        if Self.sysopRefused(text) { throw SysopError.rejected }
        return (text, .challenge)
    }

    /// Checks the sysop password over the web: `PS` must show the own task
    /// with `s`.
    public func verifySysop(method: SysopMethod, password: String) async throws -> SysopWay {
        let (text, way) = try await sysopCommand("PS", method: method, password: password)
        guard TerminalClient.isSysop(in: text, callsign: account.callsign) else { throw SysopError.rejected }
        return way
    }

    static func sysopRefused(_ text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).contains {
            let line = $0.trimmingCharacters(in: .whitespaces)
            return line == "Sysop: wrong password." || line == "Sysop: Passwort falsch."
        }
    }

    // MARK: Plumbing

    func run(_ command: String) async throws -> PageText {
        guard command.count <= Self.maxCommandLength else {
            throw BoxError.invalidName(command)
        }
        let request = try makeRequest(path: "/cmd", query: [("cmd", command)])
        return try await perform(request)
    }

    func makeRequest(path: String, query: [(String, String)]) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = account.secure ? "https" : "http"
        components.host = account.host
        components.port = account.port
        components.path = path
        if !query.isEmpty {
            components.percentEncodedQuery = Self.formEncode(query)
        }
        guard !account.host.isEmpty, !account.host.contains("/"), let url = components.url else {
            throw BoxError.invalidAddress
        }
        return request(url)
    }

    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        if !account.isGuest {
            Self.setLogin(&request, callsign: account.callsign, password: account.password)
        }
        request.setValue("app", forHTTPHeaderField: "X-BCM-Client")
        request.setValue("OpenBCM-App/1", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func setLogin(_ request: inout URLRequest, callsign: String, password: String) {
        let login = Data("\(callsign):\(password)".utf8).base64EncodedString()
        request.setValue("Basic \(login)", forHTTPHeaderField: "Authorization")
    }

    private func perform(_ request: URLRequest) async throws -> PageText {
        let (data, status) = try await fetch(request)
        switch status {
        case 200: return PageText(data: data)
        case 401: throw BoxError.unauthorized
        case 503: throw BoxError.maintenance
        default: throw BoxError.http(status)
        }
    }

    private func fetch(_ request: URLRequest) async throws -> (Data, Int) {
        var (data, status) = try await transport.send(request)
        // Guest: mailboxes that do not let guests in directly name the guest
        // login on their 401 page; use it for this request.
        if status == 401, account.isGuest {
            guard let guest = Parsers.guestLogin(TextDecoding.decode(data)) else {
                throw BoxError.noGuestAccess
            }
            var retry = request
            Self.setLogin(&retry, callsign: guest.callsign, password: guest.password)
            (data, status) = try await transport.send(retry)
        }
        return (data, status)
    }

    /// A line of only `NNNN`, `/EX` or `***END` would end the text early on
    /// the mailbox; such lines get a leading space.
    static func safeText(_ text: String) -> String {
        let enders: Set<String> = ["nnnn", "/ex", "***end", "/ab"]
        return text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                enders.contains(line.trimmingCharacters(in: .whitespaces).lowercased()) ? " " + line : String(line)
            }
            .joined(separator: "\n")
    }

    /// Board names and callsigns: letters, digits and `-`, as the mailbox allows.
    public static func checkedName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces).uppercased()
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard !trimmed.isEmpty, trimmed.count <= 12, trimmed.allSatisfy({ allowed.contains($0) }) else {
            throw BoxError.invalidName(name)
        }
        return trimmed
    }

    /// `application/x-www-form-urlencoded` the way the mailbox decodes it
    /// (`+` for space, `%XX` for everything else that is not plain).
    static func formEncode(_ pairs: [(String, String)]) -> String {
        let plain = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._*".unicodeScalars)
        // ISO 8859-1, as a browser sends it from the mailbox's own pages:
        // the mailbox stores the bytes as they come, and terminals read
        // ISO 8859-1 (or have the mailbox convert it), not UTF-8.
        func encode(_ s: String) -> String {
            var out = ""
            for byte in TextDecoding.latin1(s) {
                let scalar = Unicode.Scalar(byte)
                if byte == 0x20 {
                    out += "+"
                } else if byte < 0x80, plain.contains(scalar) {
                    out.unicodeScalars.append(scalar)
                } else {
                    out += String(format: "%%%02X", byte)
                }
            }
            return out
        }
        return pairs.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }
}
