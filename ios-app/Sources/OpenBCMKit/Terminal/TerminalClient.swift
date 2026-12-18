// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Where an AX.25 link over AXUDP goes.
public struct AXUDPSettings: Sendable, Hashable, Codable {
    /// Host name or IP address of the AXUDP peer (the mailbox or a node).
    public var host: String
    public var port: Int
    /// Own UDP port; 0 lets the system choose.
    public var localPort: Int
    /// Own callsign with SSID (`DL4STE-7`).
    public var ownCallsign: String
    /// The mailbox (`DB0FFL`).
    public var mailboxCallsign: String
    /// Digipeaters on the way, in order (`DB0ABC`, `DB0XYZ-2`).
    public var digipeaters: [String]
    /// The end of the mailbox's prompt.
    public var promptSuffix: String

    /// The usual AXUDP port of nodes and mailboxes.
    public static let defaultPort = 10093

    public init(host: String = "", port: Int = AXUDPSettings.defaultPort, localPort: Int = 0,
                ownCallsign: String = "", mailboxCallsign: String = "", digipeaters: [String] = [],
                promptSuffix: String = "-->") {
        self.host = host
        self.port = port
        self.localPort = localPort
        self.ownCallsign = ownCallsign
        self.mailboxCallsign = mailboxCallsign
        self.digipeaters = digipeaters
        self.promptSuffix = promptSuffix
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? Self.defaultPort
        localPort = try c.decodeIfPresent(Int.self, forKey: .localPort) ?? 0
        ownCallsign = try c.decodeIfPresent(String.self, forKey: .ownCallsign) ?? ""
        mailboxCallsign = try c.decodeIfPresent(String.self, forKey: .mailboxCallsign) ?? ""
        digipeaters = try c.decodeIfPresent([String].self, forKey: .digipeaters) ?? []
        promptSuffix = try c.decodeIfPresent(String.self, forKey: .promptSuffix) ?? "-->"
    }

    /// The link's addresses; throws ``BoxError/invalidName(_:)`` for a
    /// callsign AX.25 cannot carry.
    public func linkAddresses() throws -> (local: AX25Address, remote: AX25Address, path: [AX25Address]) {
        func address(_ text: String) throws -> AX25Address {
            let call = text.trimmingCharacters(in: .whitespaces).uppercased()
            guard let address = try? AX25Address(call) else { throw BoxError.invalidName(text) }
            return address
        }
        let path = try digipeaters.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map(address)
        guard path.count <= AX25Packet.maxDigipeaters else { throw BoxError.invalidName(digipeaters.joined(separator: " ")) }
        return (try address(ownCallsign), try address(mailboxCallsign), path)
    }

    /// The login callsign at the mailbox: the own callsign without SSID.
    public var loginCallsign: String {
        let call = ownCallsign.trimmingCharacters(in: .whitespaces).uppercased()
        return call.split(separator: "-").first.map(String.init) ?? call
    }

    /// Digipeaters from text such as `DB0ABC, DB0XYZ-2` or `DB0ABC DB0XYZ-2`.
    public static func digipeaters(from text: String) -> [String] {
        text.uppercased().split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" }).map(String.init)
    }
}

/// Access to a mailbox through its terminal: the same commands as the web
/// interface, typed at the prompt of a connected link (AX.25 over AXUDP).
public final class TerminalClient: MailboxService {
    /// The logged-in callsign (owner of the personal mailbox).
    public let callsign: String
    public let session: TerminalSession
    /// Record of the link, for the connection log in the app.
    public var log: LinkLog? { session.log }

    /// Over radio every line costs time: lists are kept this short.
    public static let listLimit = 40

    public init(callsign: String, session: TerminalSession) {
        self.callsign = callsign.trimmingCharacters(in: .whitespaces).uppercased()
        self.session = session
    }

    /// A client for an AX.25 link over AXUDP. Callsigns are checked here;
    /// the link is opened with the first request.
    public static func axudp(_ settings: AXUDPSettings, password: String? = nil,
                             log: LinkLog? = nil) throws -> TerminalClient {
        let (local, remote, path) = try settings.linkAddresses()
        let host = settings.host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !host.contains(" "), (1...65535).contains(settings.port),
              (0...65535).contains(settings.localPort) else { throw BoxError.invalidAddress }
        let link = AX25LinkConfiguration(local: local, remote: remote, digipeaters: path)
        let port = UInt16(settings.port)
        let localPort = UInt16(settings.localPort)
        let configuration = TerminalConfiguration(
            password: password?.isEmpty == false ? password : nil,
            promptSuffix: settings.promptSuffix.trimmingCharacters(in: .whitespaces),
            // Digipeaters make answers slow; give them time.
            loginTimeout: 60 + 30 * Double(path.count), responseTimeout: 90 + 30 * Double(path.count))
        let session = TerminalSession(configuration: configuration, log: log) {
            #if canImport(Darwin)
            let stream = AX25Stream(configuration: link, channel: AXUDPChannel(host: host, port: port, localPort: localPort))
            stream.log = log
            return stream
            #else
            _ = (link, port, localPort)
            throw BoxError.cannotConnect("AXUDP ist auf diesem System nicht verfügbar.")
            #endif
        }
        return TerminalClient(callsign: settings.loginCallsign, session: session)
    }

    /// A client for the mailbox's telnet port (sysop work for a mailbox
    /// read over the web). Login with the callsign and its TTY password.
    public static func telnet(host: String, port: Int, callsign: String, password: String,
                              log: LinkLog? = nil) throws -> TerminalClient {
        let host = host.trimmingCharacters(in: .whitespaces)
        let call = try BoxClient.checkedName(callsign)
        guard !host.isEmpty, !host.contains(" "), (1...65535).contains(port) else { throw BoxError.invalidAddress }
        let configuration = TerminalConfiguration(loginCallsign: call, password: password,
                                                  loginTimeout: 30, responseTimeout: 60, telnetLineEnds: true)
        let p = UInt16(port)
        let session = TerminalSession(configuration: configuration, log: log) {
            TCPStream(host: host, port: p)
        }
        return TerminalClient(callsign: call, session: session)
    }

    // MARK: Sysop

    /// Asks for sysop rights and checks that the mailbox gave them: in the
    /// process list (`PS`) a sysop's own task is marked with `s`. Throws if
    /// the password was not taken. The rights last as long as the link.
    /// Returns the link the rights belong to.
    @discardableResult
    public func becomeSysop(method: SysopMethod, password: String) async throws -> Int {
        guard !password.isEmpty else { throw BoxError.unexpected("Kein Sysop-Passwort hinterlegt.") }
        _ = try await session.perform(.sysop(method, password: password))
        // PS on the same link: a new one would have no sysop rights, and a
        // right password would look wrong.
        let link = await session.linkNumber
        let ps = try await session.perform(.command("PS", binary: false), onLink: link)
        guard Self.isSysop(in: PageText(terminal: ps.text).text, callsign: callsign) else {
            throw BoxError.unexpected("Die Mailbox hat das Sysop-Passwort nicht angenommen.")
        }
        return link
    }

    /// Sysop rights, then a command; returns the mailbox's text.
    public func sysopCommand(_ command: String, method: SysopMethod, password: String) async throws -> String {
        guard !command.contains("\r"), !command.contains("\n") else { throw BoxError.invalidName(command) }
        let link = try await becomeSysop(method: method, password: password)
        // On the same link, and not repeated after a link loss: without
        // sysop rights it would fail, and it may change something.
        let reply = try await session.perform(.command(command, binary: false), onLink: link)
        return PageText(terminal: reply.text).text
    }

    /// `s  9 235 ... DL4STE  *PS`: the own task, marked as sysop.
    /// Does the `PS` output mark the own task with `s` (sysop)? Over HTTP
    /// the name reads `/CALL`.
    public static func isSysop(in text: String, callsign: String) -> Bool {
        let call = callsign.uppercased()
        return text.split(whereSeparator: \.isNewline).contains { line in
            let words = line.split(separator: " ")
            return words.first == "s" && words.contains {
                $0.uppercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) == call
            }
        }
    }

    // MARK: MailboxService

    @discardableResult
    public func verifyLogin() async throws -> Int {
        try await mailbox().count
    }

    @discardableResult
    public func verifyReading() async throws -> Int {
        try await boards().count
    }

    public func boards() async throws -> [BoardGroup] {
        Parsers.boards(try await run("DIR BOARDS"))
    }

    public func boardStats() async throws -> [String: BoardStat] {
        Parsers.boardStats(try await run("DIR BOARDS *"))
    }

    public func check() async throws -> [MessageSummary] {
        // A plain CHECK lists everything since the last one, which can be
        // hundreds of lines, and moves the user's CHECK mark.
        Parsers.check(try await run("CHECK -\(BoxClient.newestCount)"))
    }

    public func check(at area: String) async throws -> [MessageSummary] {
        let name = try BoxClient.checkedName(area)
        return Parsers.check(try await run("CHECK @\(name) -\(Self.listLimit)"))
    }

    public func list(board: String, newest count: Int) async throws -> [MessageSummary] {
        let name = try BoxClient.checkedName(board)
        return Parsers.boardDirectory(try await run("DIR \(name) -\(min(count, Self.listLimit))"))
    }

    public func mailbox() async throws -> [MessageSummary] {
        // With a name: a plain DIR lists the board used last in this session.
        let name = try BoxClient.checkedName(callsign)
        return Parsers.mailbox(try await run("DIR \(name)"), owner: callsign)
    }

    public func read(_ ref: MessageRef) async throws -> Message {
        let name = try BoxClient.checkedName(ref.board)
        // `-X`: the binary part only as its header line; it comes with
        // `download` when wanted.
        let page = try await run("READ -X \(name) \(ref.number)")
        guard let message = Parsers.message(page, ref: ref) else {
            throw BoxError.unexpected(page.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return message
    }

    public func erase(_ ref: MessageRef) async throws -> String {
        let name = try BoxClient.checkedName(ref.board)
        return try await run("ERASE \(name) \(ref.number)").text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func send(_ message: OutgoingMessage) async throws -> SendResult {
        let to = message.to.trimmingCharacters(in: .whitespaces)
        guard !to.isEmpty, to.count <= 50, to.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0x7F }) else {
            throw BoxError.invalidName(message.to)
        }
        let reply = try await session.perform(.send(to: to, subject: message.subject, text: message.text,
                                                    lifetime: message.lifetime))
        let page = PageText(terminal: reply.text)
        if reply.sendRefused {
            return SendResult(number: nil, outcome: .refused,
                              text: page.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return Parsers.sendResult(page)
    }

    public func download(_ attachment: Attachment) async throws -> Data {
        guard let ref = Parsers.autoBINRef(attachment.path) else { throw BoxError.invalidAddress }
        let name = try BoxClient.checkedName(ref.board)
        let reply = try await session.perform(.command("READ \(name) \(ref.number)", binary: true))
        guard let file = reply.file else {
            throw BoxError.unexpected("Die Mailbox hat keinen Binärteil gesendet.")
        }
        guard let result = file.result, file.failure == nil else {
            throw BoxError.unexpected("Der Binärteil kam nicht vollständig an.")
        }
        guard result.isIntact else {
            throw BoxError.unexpected("Die Prüfsumme des Binärteils stimmt nicht.")
        }
        return file.data
    }

    public func command(_ command: String) async throws -> String {
        try await run(command).text
    }

    /// Closes the link (it opens again with the next request).
    public func disconnect() async {
        await session.disconnect()
    }

    // MARK: Plumbing

    func run(_ command: String) async throws -> PageText {
        guard !command.contains("\r"), !command.contains("\n") else { throw BoxError.invalidName(command) }
        let reply: TerminalReply
        do {
            reply = try await session.perform(.command(command, binary: false))
        } catch let error as BoxError where Self.isLinkLoss(error) {
            // Reading commands change nothing: once more on a new link.
            log?.note("Neuer Versuch nach Abbruch: \(command)")
            reply = try await session.perform(.command(command, binary: false))
        }
        return PageText(terminal: reply.text)
    }

    static func isLinkLoss(_ error: BoxError) -> Bool {
        if case .link(let code, _) = error { return code == -1005 }
        return false
    }
}
