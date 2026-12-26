// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Where a message is stored: a bulletin board or the personal mailbox of a
/// callsign. The mailbox uses the callsign as its "board" name, exactly as
/// the mailbox does in its `READ` command.
public struct MessageRef: Hashable, Codable, Sendable {
    public var board: String
    public var number: Int

    public init(board: String, number: Int) {
        self.board = board.uppercased()
        self.number = number
    }
}

/// One line of a list (check, board directory, mailbox).
public struct MessageSummary: Hashable, Codable, Sendable, Identifiable {
    public var ref: MessageRef
    /// Sender callsign.
    public var from: String
    /// Recipient: board name for bulletins, callsign for personal mail.
    public var to: String
    /// Distribution (`@WW`, `@DL`) of bulletins, home mailbox of personal mail.
    public var at: String
    /// Day the message was stored (local midnight of the mailbox day, UTC based).
    public var date: Date?
    /// Time of day as shown by the mailbox (`21:18`), only in mailbox lists.
    public var time: String?
    public var subject: String
    /// Size as shown by the mailbox (`74`, `110k`).
    public var size: String?
    public var lines: Int?
    /// Lifetime in days.
    public var lifetime: Int?
    /// False for unread personal mail; nil where the mailbox does not say.
    public var isRead: Bool?

    public var id: MessageRef { ref }

    /// The message carries a binary attachment (`(BIN)` or `(7+)` title prefix).
    public var hasAttachment: Bool {
        subject.hasPrefix("(BIN)") || subject.hasPrefix("(7+)")
    }

    public init(ref: MessageRef, from: String, to: String, at: String = "",
                date: Date? = nil, time: String? = nil, subject: String,
                size: String? = nil, lines: Int? = nil, lifetime: Int? = nil,
                isRead: Bool? = nil) {
        self.ref = ref
        self.from = from
        self.to = to
        self.at = at
        self.date = date
        self.time = time
        self.subject = subject
        self.size = size
        self.lines = lines
        self.lifetime = lifetime
        self.isRead = isRead
    }
}

/// A board group of the mailbox (`DX`) with its sub-boards (`DXNEWS`). A
/// group without sub-boards is a board of its own.
public struct BoardGroup: Hashable, Codable, Sendable, Identifiable {
    public var name: String
    public var boards: [String]

    public var id: String { name }

    public init(name: String, boards: [String]) {
        self.name = name
        self.boards = boards
    }
}

/// How many messages a board holds and how old the newest is, as
/// `DIR BOARDS *` lists them (`DISTRIKT  999-999  1520  59h`).
public struct BoardStat: Hashable, Codable, Sendable {
    public var count: Int
    /// Age of the newest message as the mailbox says it: `31m`, `59h`, `8d`, `2y`.
    public var age: String

    public init(count: Int, age: String) {
        self.count = count
        self.age = age
    }
}

/// A message as read from the mailbox.
public struct Message: Hashable, Codable, Sendable {
    public var ref: MessageRef
    public var from: String
    public var to: String
    public var at: String
    public var date: Date?
    /// Time as shown, with the mailbox's zone letter (`21:18z`, `09:33l`).
    public var time: String?
    public var subject: String
    /// BID of a bulletin or MID of a personal mail; stable across renumbering.
    public var bid: String?
    /// Name from the `From:` header (`DB1ABC @ DB0TST.#BAY.DEU.EU (Max)`).
    public var senderName: String?
    public var lines: Int?
    public var bytes: Int?
    public var lifetime: Int?
    /// All header fields in mailbox order, continuation lines joined.
    public var headers: [HeaderField]
    /// Forwarding lines (`R:261205/2118z @:DB0TST...`) at the start of the text.
    public var routing: [String]
    public var body: String
    /// Binary part (`/bread/` link); `nil` in messages cached by older versions.
    public var attachments: [Attachment]?
    /// The first line as the mailbox shows it
    /// (`DB0TST > WXCAM    26.12.26 14:00l 3 Lines ...`); `nil` in messages
    /// cached by older versions.
    public var boxLine: String?

    /// ``boxLine``, put together from the single fields where it is missing.
    public var titleLine: String {
        if let boxLine { return boxLine }
        var parts = ["\(from) > \(to)"]
        if let date {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC")!
            let c = utc.dateComponents([.year, .month, .day], from: date)
            parts.append(String(format: "%02d.%02d.%02d", c.day ?? 0, c.month ?? 0, (c.year ?? 0) % 100))
        }
        if let time { parts.append(time) }
        if let lines { parts.append("\(lines) Lines") }
        if let bytes { parts.append("\(bytes) Bytes") }
        if let lifetime { parts.append("#\(lifetime)") }
        if !at.isEmpty { parts.append("@ \(at)") }
        return parts.joined(separator: " ")
    }

    /// The moment the message was stored, where the mailbox shows it in UTC
    /// (`21:18z`). Its local time (`14:00l`) names no time zone: nil.
    public var storedAt: Date? {
        guard let date, let time, time.lowercased().hasSuffix("z") else { return nil }
        let parts = time.dropLast().split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return date.addingTimeInterval(TimeInterval(parts[0] * 3600 + parts[1] * 60))
    }

    public var files: [Attachment] { attachments ?? [] }

    public init(ref: MessageRef, from: String, to: String, at: String, date: Date?,
                time: String?, subject: String, bid: String?, senderName: String?,
                lines: Int?, bytes: Int?, lifetime: Int?, headers: [HeaderField],
                routing: [String], body: String, attachments: [Attachment] = [],
                boxLine: String? = nil) {
        self.ref = ref
        self.from = from
        self.to = to
        self.at = at
        self.date = date
        self.time = time
        self.subject = subject
        self.bid = bid
        self.senderName = senderName
        self.lines = lines
        self.bytes = bytes
        self.lifetime = lifetime
        self.headers = headers
        self.routing = routing
        self.body = body
        self.attachments = attachments
        self.boxLine = boxLine
    }

    /// True if the text looks like a table or drawing that needs a fixed-width font.
    public var prefersMonospace: Bool {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: true)
        guard !lines.isEmpty else { return false }
        let aligned = lines.filter { line in
            line.contains("   ") || line.contains("---") || line.contains("===")
                || line.contains("|") || line.contains("+--")
        }
        return Double(aligned.count) / Double(lines.count) >= 0.25
    }
}

/// The binary part of a message, as linked from the read page.
public struct Attachment: Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case image, sevenPlus, binary
    }

    /// File name as the mailbox stored it (`webcam.jpg`).
    public var name: String
    /// Path on the mailbox, `/bread/webcam.jpg?read=WXCAM+1`.
    public var path: String
    public var kind: Kind
    /// Size as shown by the mailbox, rounded up to whole kBytes.
    public var sizeKB: Int?

    public init(name: String, path: String, kind: Kind, sizeKB: Int?) {
        self.name = name
        self.path = path
        self.kind = kind
        self.sizeKB = sizeKB
    }

    /// Image formats iOS can show, whatever the mailbox calls them.
    public var isImage: Bool {
        if kind == .image { return true }
        let ext = (name as NSString).pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "gif", "heic", "webp", "bmp"].contains(ext)
    }
}

public struct HeaderField: Hashable, Codable, Sendable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// A message to send.
public struct OutgoingMessage: Hashable, Codable, Sendable {
    /// Callsign (`DL1XYZ`, `DL1XYZ @ DB0ABC`) or board with distribution (`AMSAT @ DL`).
    public var to: String
    public var subject: String
    public var text: String
    /// Lifetime in days for bulletins, nil for the mailbox default.
    public var lifetime: Int?

    public init(to: String, subject: String, text: String, lifetime: Int? = nil) {
        self.to = to
        self.subject = subject
        self.text = text
        self.lifetime = lifetime
    }
}

/// What the mailbox answered to a sent message.
public struct SendResult: Hashable, Sendable {
    public enum Outcome: Hashable, Sendable {
        /// The mailbox confirmed it stored the message.
        case stored
        /// The mailbox said it stored nothing.
        case refused
        /// Neither: the message may or may not be stored. Never send again
        /// by itself, the user has to look.
        case unclear
    }

    /// Number of the stored message, if the mailbox reported one.
    public var number: Int?
    public var outcome: Outcome
    /// The mailbox's own words, for display.
    public var text: String

    public var stored: Bool { outcome == .stored }

    public init(number: Int?, outcome: Outcome, text: String) {
        self.number = number
        self.outcome = outcome
        self.text = text
    }
}

// MARK: Replies

extension OutgoingMessage {
    /// Personal answer to the sender of `message`.
    public static func reply(to message: Message, quote: Bool) -> OutgoingMessage {
        OutgoingMessage(to: message.from, subject: replySubject(message.subject),
                        text: quote ? quoted(message) : "")
    }

    /// Public comment in the same board and distribution as `message`.
    public static func comment(on message: Message, quote: Bool) -> OutgoingMessage {
        let to = message.at.isEmpty ? message.to : "\(message.to) @ \(message.at)"
        return OutgoingMessage(to: to, subject: replySubject(message.subject),
                               text: quote ? quoted(message) : "", lifetime: message.lifetime)
    }

    /// `Re: ` once, however often the title was answered before.
    public static func replySubject(_ subject: String) -> String {
        let trimmed = subject.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased().hasPrefix("re:") || trimmed.lowercased().hasPrefix("re ") { return trimmed }
        return "Re: " + trimmed
    }

    static func quoted(_ message: Message) -> String {
        let lines = message.body.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? ">" : "> " + $0 }
        return "\n\n\(message.from) schrieb:\n" + lines.joined(separator: "\n")
    }

    /// A personal mail (to a callsign) rather than a bulletin (to a board).
    /// Amateur callsigns: prefix (1-2 letters, or digit+letter, or
    /// letter+digit), one digit, 1-4 letters, as DL4STE, 2E0ABC, 9A1AA.
    /// CB callsigns: three letters, three digits, as DHH841. Boards such
    /// as 70CM, 10GHZ or AX25 do not match.
    public var isPersonal: Bool {
        let target = (to.split(separator: "@").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "").uppercased()
        return Self.isCallsign(target)
    }

    public static func isCallsign(_ text: String) -> Bool {
        var call = Substring(text)
        if let dash = call.firstIndex(of: "-") {
            let ssid = call[call.index(after: dash)...]
            guard !ssid.isEmpty, ssid.count <= 2, ssid.allSatisfy(\.isNumber) else { return false }
            call = call[..<dash]
        }
        let c = Array(call)
        guard c.count >= 3, c.count <= 8, c.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return false }
        // CB: ABC123
        if c.count == 6, c[0...2].allSatisfy(\.isLetter), c[3...5].allSatisfy(\.isNumber) { return true }
        // Amateur radio: prefix, digit, suffix of letters.
        for prefixLength in [1, 2] where c.count > prefixLength + 1 {
            let prefix = c[0..<prefixLength]
            let prefixOK: Bool
            if prefixLength == 1 {
                prefixOK = prefix[0].isLetter
            } else {
                prefixOK = (prefix[0].isLetter || prefix[0].isNumber) && prefix[1].isLetter
                    || prefix[0].isLetter && prefix[1].isNumber
            }
            guard prefixOK, c[prefixLength].isNumber else { continue }
            let suffix = c[(prefixLength + 1)...]
            if (1...4).contains(suffix.count), suffix.allSatisfy(\.isLetter) { return true }
        }
        return false
    }
}
