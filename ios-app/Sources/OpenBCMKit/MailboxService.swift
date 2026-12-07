// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What the app does with a mailbox, whatever the way to it: the web
/// interface (``BoxClient``) or a connected terminal link such as AX.25
/// over UDP (``TerminalClient``).
public protocol MailboxService: Sendable {
    /// Checks the login; returns the number of mails in the personal mailbox.
    @discardableResult
    func verifyLogin() async throws -> Int
    /// Checks that the mailbox can be read; returns the number of board groups.
    @discardableResult
    func verifyReading() async throws -> Int
    func boards() async throws -> [BoardGroup]
    /// Message count per board (`DIR BOARDS *`).
    func boardStats() async throws -> [String: BoardStat]
    /// The newest bulletins of all boards, newest first.
    func check() async throws -> [MessageSummary]
    /// The newest bulletins sent to a distribution area (`@FFL`), newest first.
    func check(at area: String) async throws -> [MessageSummary]
    /// The newest `count` messages of a board, oldest first.
    func list(board: String, newest count: Int) async throws -> [MessageSummary]
    /// The personal mailbox of the logged-in callsign.
    func mailbox() async throws -> [MessageSummary]
    func read(_ ref: MessageRef) async throws -> Message
    /// Erases a message; returns the mailbox's words.
    func erase(_ ref: MessageRef) async throws -> String
    func send(_ message: OutgoingMessage) async throws -> SendResult
    /// The binary part of a message, byte for byte.
    func download(_ attachment: Attachment) async throws -> Data
    /// Any mailbox command; returns the plain text.
    func command(_ command: String) async throws -> String
}

extension BoxClient: MailboxService {}

/// A mailbox that cannot be reached as set up (for example a callsign
/// AX.25 cannot carry): every call fails with ``error``.
public struct UnavailableMailbox: MailboxService {
    public let error: BoxError

    public init(error: BoxError) {
        self.error = error
    }

    public func verifyLogin() async throws -> Int { throw error }
    public func verifyReading() async throws -> Int { throw error }
    public func boards() async throws -> [BoardGroup] { throw error }
    public func boardStats() async throws -> [String: BoardStat] { throw error }
    public func check() async throws -> [MessageSummary] { throw error }
    public func check(at area: String) async throws -> [MessageSummary] { throw error }
    public func list(board: String, newest count: Int) async throws -> [MessageSummary] { throw error }
    public func mailbox() async throws -> [MessageSummary] { throw error }
    public func read(_ ref: MessageRef) async throws -> Message { throw error }
    public func erase(_ ref: MessageRef) async throws -> String { throw error }
    public func send(_ message: OutgoingMessage) async throws -> SendResult { throw error }
    public func download(_ attachment: Attachment) async throws -> Data { throw error }
    public func command(_ command: String) async throws -> String { throw error }
}
