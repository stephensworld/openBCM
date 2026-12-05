// Copyright 2026 the ios-aprs authors
// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The outcome of a download whose data arrived completely.
public struct AutoBINReceiveResult: Hashable, Sendable {
    /// How a checksum compares with the one computed over the data.
    public enum Check: Hashable, Sendable {
        /// The remote sent no checksum here.
        case notProvided
        case match
        case mismatch(expected: UInt16)
    }

    public var header: AutoBINHeader
    public var byteCount: Int
    /// Checksum of the received data: the variant (``CRC16AutoBIN`` or
    /// ``CRC16XModem``) the remote's checksum agrees with, else ``CRC16AutoBIN``.
    public var computedCRC: UInt16
    /// The header's `#|` checksum against ``computedCRC``.
    public var headerCheck: Check
    /// The checksum of the line after the data, if one came: `#OK#<crc>`, or
    /// the decimal (else hexadecimal) checksum of `BIN-TX OK <crc> / <hex>h …`.
    public var trailerCRC: UInt16?
    /// ``trailerCRC`` against ``computedCRC``.
    public var trailerCheck: Check

    /// No checksum the remote sent disagrees with the data.
    public var isIntact: Bool {
        if case .mismatch = headerCheck { return false }
        if case .mismatch = trailerCheck { return false }
        return true
    }

    /// Intact, and at least one checksum confirms it.
    public var isVerified: Bool {
        isIntact && (headerCheck == .match || trailerCheck == .match)
    }
}

/// Receives the data of one AutoBIN download after ``AutoBINDetector`` found
/// its header.
///
/// Pure state machine: inputs are received byte chunks, ticks and user
/// actions; outputs are ``Effect``s. It owns no timer: call `.tick` at
/// ``nextDeadline``. Storage is the caller's (``Effect/store(_:)``,
/// ``Effect/finishStorage``, ``Effect/discardStorage``).
///
/// Flow: ``start(now:)`` answers the header with `#OK#` CR
/// (``Configuration/sendOKOnHeader``; data may also arrive without it, even
/// in the same chunk as the header). Exactly ``AutoBINHeader/length`` bytes
/// are data: during the data phase nothing is interpreted, so CR, `#OK#`,
/// `#BIN#` or `#ABORT#` inside the file are just data. After the data an
/// optional `#OK#<crc>` line is consumed (leading CR, LF and NUL skipped);
/// a `BIN-TX OK <crc> / <hex>h, <rate> bit/s` line (OpenBCM) confirms the
/// checksum as well but stays terminal text. Everything after the trailer,
/// or whatever came instead of it, is handed back as
/// ``Effect/passThrough(_:)`` text. ``Effect/ended`` says the receiver needs
/// no more input; bytes after that belong to the terminal again.
///
/// Once all data bytes are in, the download is kept whatever happens next:
/// a cancel, the end of the link, a missing or unexpected trailer.
///
/// When bytes went missing on the way, the mailbox's closing line (`BIN-TX…`
/// or `#ABORT#` at a line start) ends up among the data and the mailbox falls
/// silent. A line like that near the end of what arrived, followed by
/// ``Configuration/remoteEndTimeout`` without data, fails the download with
/// ``FileTransferFailure/dataMissing`` (or ``FileTransferFailure/abortedByRemote``)
/// instead of waiting for ``Configuration/stallTimeout``; the line is shown.
///
/// A rejected (too large), cancelled or failed transfer keeps consuming and
/// discarding the declared number of bytes (and a trailer), or stops after
/// ``Configuration/discardIdleTimeout`` without data, so that the rest of the
/// binary data does not end up in the terminal.
public struct AutoBINReceiver: Sendable {
    public struct Configuration: Hashable, Sendable {
        /// Answer the header with `#OK#` CR. Some systems wait for it before
        /// sending data; others send at once and ignore it.
        public var sendOKOnHeader: Bool
        /// Larger announced files are refused.
        public var maximumLength: Int
        /// The download fails after this long without data.
        public var stallTimeout: TimeInterval
        /// How long to wait for the `#OK#` line after the data.
        public var trailerTimeout: TimeInterval
        /// When discarding a refused download, stop after this long without data.
        public var discardIdleTimeout: TimeInterval
        /// When discarding the rest of a download that was cancelled or failed
        /// while the data flowed, stop after this long without data.
        public var abortIdleTimeout: TimeInterval
        /// The download fails after this long without data when the mailbox's
        /// closing line is among the last bytes received (data went missing).
        public var remoteEndTimeout: TimeInterval

        public static let defaultMaximumLength = 8 * 1024 * 1024
        /// Long enough for a 1200 baud path with digipeaters, where a lost
        /// frame can take several T1 periods of 10–20 s to be repeated.
        public static let defaultStallTimeout: TimeInterval = 180
        /// The trailer usually follows at once; on a slow path its frame may
        /// be repeated first. The file is kept either way.
        public static let defaultTrailerTimeout: TimeInterval = 30
        /// A mailbox that waited for our answer to the header and got `#NO#`
        /// usually sends nothing.
        public static let defaultDiscardIdleTimeout: TimeInterval = 10
        /// After a cancel or failure the mailbox may go on sending; on 1200
        /// baud a gap of 10 s between two frames is common, and every byte
        /// let through too early ends up in the terminal as garbage.
        public static let defaultAbortIdleTimeout: TimeInterval = 30
        public static let defaultRemoteEndTimeout: TimeInterval = 8

        public init(sendOKOnHeader: Bool = true, maximumLength: Int = Configuration.defaultMaximumLength,
                    stallTimeout: TimeInterval = Configuration.defaultStallTimeout,
                    trailerTimeout: TimeInterval = Configuration.defaultTrailerTimeout,
                    discardIdleTimeout: TimeInterval = Configuration.defaultDiscardIdleTimeout,
                    abortIdleTimeout: TimeInterval = Configuration.defaultAbortIdleTimeout,
                    remoteEndTimeout: TimeInterval = Configuration.defaultRemoteEndTimeout) {
            self.abortIdleTimeout = abortIdleTimeout
            self.sendOKOnHeader = sendOKOnHeader
            self.maximumLength = maximumLength
            self.stallTimeout = stallTimeout
            self.trailerTimeout = trailerTimeout
            self.discardIdleTimeout = discardIdleTimeout
            self.remoteEndTimeout = remoteEndTimeout
        }
    }

    public enum Input: Hashable, Sendable {
        case received(Data, now: Date)
        case tick(now: Date)
        /// The user cancels: `#ABORT#` CR is sent and the rest is discarded.
        case cancel(now: Date)
        /// Storing failed; handled like a cancel with ``FileTransferFailure/storage(_:)``.
        case storageFailed(String, now: Date)
    }

    public enum Effect: Hashable, Sendable {
        /// Bytes to send to the remote.
        case send(Data)
        /// The next data bytes for the file.
        case store(Data)
        /// All data arrived: keep the file.
        case finishStorage
        /// Remove what was stored.
        case discardStorage
        case progress(received: Int, total: Int)
        case finished(AutoBINReceiveResult)
        case failed(FileTransferFailure)
        /// Text for the terminal (after the transfer).
        case passThrough(Data)
        /// No more input is needed; later bytes are terminal text.
        case ended
    }

    public enum Phase: Hashable, Sendable {
        case notStarted
        case receiving
        /// All data is in; waiting for the `#OK#` line.
        case awaitingTrailer
        /// Failed or cancelled; swallowing the rest of the data.
        case discarding
        case ended
    }

    static let okLine = Data("#OK#\r".utf8)
    static let noLine = Data("#NO#\r".utf8)
    static let abortLine = Data("#ABORT#\r".utf8)
    private static let okToken: [UInt8] = Array("#OK#".utf8)
    private static let binTXToken: [UInt8] = Array("BIN-TX".utf8)
    private static let abortToken: [UInt8] = Array("#ABORT#".utf8)
    private static let maximumTrailerLength = 128
    /// How many of the last data bytes are searched for the mailbox's closing line.
    private static let tailLength = 256

    public let header: AutoBINHeader
    public let configuration: Configuration
    public private(set) var phase: Phase = .notStarted
    /// Data bytes received (stored or discarded).
    public private(set) var receivedCount = 0
    private var crc = CRC16AutoBIN()
    private var xmodemCRC = CRC16XModem()
    private var lastActivity = Date.distantPast
    private var trailerSince = Date.distantPast
    private var trailer: [UInt8] = []
    /// Whether the data being consumed is kept (false while discarding).
    private var keeping = true
    /// The last data bytes received, to find the mailbox's closing line.
    private var tail: [UInt8] = []
    /// How long discarding waits for more data.
    private var discardIdle: TimeInterval = 0

    public init(header: AutoBINHeader, configuration: Configuration = Configuration()) {
        self.header = header
        self.configuration = configuration
    }

    public var isActive: Bool { phase != .ended }
    public var total: Int { max(header.length, 0) }
    /// Whether the rest is only swallowed (refused, cancelled or failed).
    public var isDiscarding: Bool { !keeping && phase != .ended }

    public var nextDeadline: Date? {
        switch phase {
        case .notStarted, .ended: return nil
        case .receiving:
            let stall = lastActivity.addingTimeInterval(configuration.stallTimeout)
            guard keeping, Self.remoteEnd(in: tail) != nil else { return stall }
            return min(stall, lastActivity.addingTimeInterval(configuration.remoteEndTimeout))
        case .awaitingTrailer:
            return keeping ? trailerSince.addingTimeInterval(configuration.trailerTimeout)
                : min(trailerSince.addingTimeInterval(configuration.trailerTimeout),
                      lastActivity.addingTimeInterval(discardIdle))
        case .discarding: return lastActivity.addingTimeInterval(discardIdle)
        }
    }

    /// Answers the header (or refuses it). Call once, before feeding data.
    public mutating func start(now: Date) -> [Effect] {
        guard phase == .notStarted else { return [] }
        lastActivity = now
        var out: [Effect] = []
        if header.length > configuration.maximumLength || header.length < 0 {
            // A mailbox that waits for an answer gets #NO#; one that sends at
            // once probably ignores it, so the data is discarded.
            out.append(.send(configuration.sendOKOnHeader ? Self.noLine : Self.abortLine))
            out.append(.discardStorage)
            out.append(.failed(.tooLarge(declared: header.length, limit: configuration.maximumLength)))
            keeping = false
            discardIdle = configuration.discardIdleTimeout
            phase = .discarding
            return out
        }
        if configuration.sendOKOnHeader { out.append(.send(Self.okLine)) }
        out.append(.progress(received: 0, total: total))
        if header.length == 0 {
            enterTrailer(now: now)
        } else {
            phase = .receiving
        }
        return out
    }

    public mutating func handle(_ input: Input) -> [Effect] {
        var out: [Effect] = []
        if phase == .notStarted { out = start(now: input.time) }
        switch input {
        case let .received(data, now):
            receive(data, now: now, &out)
        case let .tick(now):
            tick(now: now, &out)
        case .cancel:
            abort(.cancelled, &out)
        case let .storageFailed(message, _):
            abort(.storage(message), &out)
        }
        return out
    }


    // MARK: Receiving

    private mutating func receive(_ data: Data, now: Date, _ out: inout [Effect]) {
        guard !data.isEmpty else { return }
        lastActivity = now
        switch phase {
        case .notStarted, .ended:
            out.append(.passThrough(data))
        case .receiving, .discarding:
            let remaining = total - receivedCount
            let count = min(remaining, data.count)
            let chunk = data.prefix(count)
            receivedCount += count
            if keeping {
                crc.update(chunk)
                xmodemCRC.update(chunk)
                tail.append(contentsOf: chunk)
                if tail.count > Self.tailLength { tail.removeFirst(tail.count - Self.tailLength) }
                out.append(.store(chunk))
                out.append(.progress(received: receivedCount, total: total))
            }
            if receivedCount >= total {
                enterTrailer(now: now)
                receiveTrailer(data.dropFirst(count), now: now, &out)
            }
        case .awaitingTrailer:
            receiveTrailer(data, now: now, &out)
        }
    }

    private mutating func enterTrailer(now: Date) {
        phase = .awaitingTrailer
        trailerSince = now
        trailer = []
    }

    private mutating func receiveTrailer(_ data: Data, now: Date, _ out: inout [Effect]) {
        guard !data.isEmpty else { return }
        trailer.append(contentsOf: data)
        // Skip the line end that separates data and trailer (and NUL padding).
        guard let start = trailer.firstIndex(where: { $0 != 0x0D && $0 != 0x0A && $0 != 0x00 }) else {
            if trailer.count > Self.maximumTrailerLength { trailer = [] }
            return
        }
        let rest = trailer[start...]
        let token = Self.okToken
        for candidate in [token, Self.binTXToken]
            where rest.count < candidate.count && Array(rest) == Array(candidate.prefix(rest.count)) {
            return
        }
        if rest.starts(with: Self.binTXToken) {
            // OpenBCM's closing line: its checksum confirms the data, and the
            // line stays in the terminal.
            guard let lineEnd = rest.firstIndex(where: { $0 == 0x0D || $0 == 0x0A }) else {
                if rest.count > Self.maximumTrailerLength {
                    complete(trailerCRC: Self.binTXChecksum(rest), text: Data(rest), &out)
                }
                return
            }
            complete(trailerCRC: Self.binTXChecksum(rest[..<lineEnd]), text: Data(rest), &out)
            return
        }
        guard rest.starts(with: token) else {
            // Something else follows the data: no trailer.
            complete(trailerCRC: nil, text: Data(rest), &out)
            return
        }
        let afterToken = rest.index(rest.startIndex, offsetBy: token.count)
        guard let lineEnd = rest[afterToken...].firstIndex(where: { $0 == 0x0D || $0 == 0x0A }) else {
            if rest.count > Self.maximumTrailerLength {
                complete(trailerCRC: Self.leadingNumber(rest[afterToken...]), text: Data(), &out)
            }
            return
        }
        var next = lineEnd + 1
        if trailer[lineEnd] == 0x0D, next < trailer.endIndex, trailer[next] == 0x0A { next += 1 }
        complete(trailerCRC: Self.leadingNumber(rest[afterToken ..< lineEnd]), text: Data(trailer[next...]), &out)
    }

    /// The checksum of `BIN-TX OK 55434 / D88Ah, 51336 bit/s` (or
    /// `BIN-TX OK 16535/4097h`): the decimal
    /// number, else the hexadecimal one before `h`; nil for anything but OK.
    static func binTXChecksum(_ line: some Collection<UInt8>) -> UInt16? {
        let text = String(decoding: line, as: UTF8.self)
        let words = text.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "/" || $0 == "\0" }).map(String.init)
        guard words.count >= 2, words[0] == "BIN-TX", words[1].uppercased() == "OK" else { return nil }
        if words.count >= 3, let value = UInt16(words[2]) { return value }
        for word in words.dropFirst(2) where word.count > 1 && word.last.map({ $0 == "h" || $0 == "H" }) == true {
            if let value = UInt16(word.dropLast(), radix: 16) { return value }
        }
        return nil
    }

    /// Where the mailbox's closing line (`BIN-TX…` or `#ABORT#` at a line
    /// start) begins in `bytes`, if it has one.
    static func remoteEnd(in bytes: [UInt8]) -> (index: Int, failure: FileTransferFailure)? {
        var index = bytes.count - 1
        while index > 0 {
            defer { index -= 1 }
            let previous = bytes[index - 1]
            guard previous == 0x0D || previous == 0x0A else { continue }
            let rest = bytes[index...]
            if rest.starts(with: binTXToken) { return (index, .dataMissing) }
            if rest.starts(with: abortToken),
               rest.dropFirst(abortToken.count).first.map({ $0 == 0x0D || $0 == 0x0A }) ?? true {
                return (index, .abortedByRemote)
            }
        }
        return nil
    }

    private static func leadingNumber(_ bytes: ArraySlice<UInt8>) -> UInt16? {
        var value = 0
        var digits = 0
        for byte in bytes.drop(while: { $0 == 0x20 || $0 == 0x00 }) {
            guard (0x30 ... 0x39).contains(byte), digits < 6 else { break }
            value = value * 10 + Int(byte - 0x30)
            digits += 1
        }
        guard digits > 0, value <= Int(UInt16.max) else { return nil }
        return UInt16(value)
    }

    private mutating func complete(trailerCRC: UInt16?, text: Data, _ out: inout [Effect]) {
        trailer = []
        if keeping {
            // Mailboxes differ in the CRC variant; a checksum counts as right
            // when it agrees with either one.
            let candidates = [crc.value, xmodemCRC.value]
            let announced = [header.crc, trailerCRC].compactMap { $0 }
            let computed = candidates.first { announced.contains($0) } ?? crc.value
            func check(_ expected: UInt16?) -> AutoBINReceiveResult.Check {
                guard let expected else { return .notProvided }
                return candidates.contains(expected) ? .match : .mismatch(expected: expected)
            }
            let result = AutoBINReceiveResult(header: header, byteCount: receivedCount, computedCRC: computed,
                                              headerCheck: check(header.crc), trailerCRC: trailerCRC,
                                              trailerCheck: check(trailerCRC))
            out.append(.finishStorage)
            out.append(.finished(result))
        }
        if !text.isEmpty { out.append(.passThrough(text)) }
        phase = .ended
        out.append(.ended)
    }

    // MARK: Time and abort

    private mutating func tick(now: Date, _ out: inout [Effect]) {
        guard let due = nextDeadline, now >= due else { return }
        switch phase {
        case .receiving:
            if keeping, let end = Self.remoteEnd(in: tail),
               now >= lastActivity.addingTimeInterval(configuration.remoteEndTimeout) {
                // The mailbox has finished, but bytes went missing on the way:
                // its closing line was taken for data. It is shown, nothing is sent.
                out.append(.discardStorage)
                out.append(.failed(end.failure))
                keeping = false
                phase = .ended
                out.append(.passThrough(Data(tail[end.index...])))
                out.append(.ended)
                return
            }
            guard now >= lastActivity.addingTimeInterval(configuration.stallTimeout) else { return }
            out.append(.send(Self.abortLine))
            out.append(.discardStorage)
            out.append(.failed(.stalled(seconds: Int(configuration.stallTimeout.rounded()))))
            keeping = false
            phase = .ended
            out.append(.ended)
        case .awaitingTrailer:
            let text = Data(trailer.drop(while: { $0 == 0x0D || $0 == 0x0A || $0 == 0x00 }))
            complete(trailerCRC: nil, text: keeping ? text : Data(), &out)
        case .discarding:
            phase = .ended
            out.append(.ended)
        case .notStarted, .ended:
            break
        }
    }

    private mutating func abort(_ failure: FileTransferFailure, _ out: inout [Effect]) {
        switch phase {
        case .receiving:
            out.append(.send(Self.abortLine))
            out.append(.discardStorage)
            out.append(.failed(failure))
            keeping = false
            discardIdle = max(configuration.abortIdleTimeout, configuration.discardIdleTimeout)
            phase = .discarding
        case .awaitingTrailer where keeping:
            if case .storage = failure {
                // The file could not be written completely: nothing to keep.
                out.append(.discardStorage)
                out.append(.failed(failure))
                keeping = false
                trailer = []
                phase = .ended
                out.append(.ended)
                return
            }
            // All data is in: the download is complete, whatever comes next.
            complete(trailerCRC: nil, text: Data(), &out)
        case .notStarted, .awaitingTrailer, .discarding, .ended:
            break
        }
    }
}

extension AutoBINReceiver.Input {
    var time: Date {
        switch self {
        case let .received(_, now), let .tick(now), let .cancel(now), let .storageFailed(_, now): return now
        }
    }
}

/// Why a transfer did not complete.
public enum FileTransferFailure: Hashable, Sendable {
    /// The user cancelled.
    case cancelled
    /// The remote sent `#ABORT#`.
    case abortedByRemote
    /// A download announced more bytes than allowed.
    case tooLarge(declared: Int, limit: Int)
    /// No data for this many seconds during a download.
    case stalled(seconds: Int)
    /// Reading or writing the file failed.
    case storage(String)
    /// The link to the remote ended during the transfer.
    case linkLost
    /// The mailbox finished sending (its closing line arrived among the data)
    /// before all announced bytes were here: some went missing on the way.
    case dataMissing
}
