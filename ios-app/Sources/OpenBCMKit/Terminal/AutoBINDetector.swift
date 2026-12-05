// Copyright 2026 the ios-aprs authors
// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Finds the start of an AutoBIN transfer in the received byte stream of a
/// terminal session.
///
/// Feed it every received chunk while no transfer runs. Text comes out
/// unchanged and at once, except for bytes that may be the start of a header:
/// a line that starts with `#` is held only as long as it still matches
/// `#BIN#<digits>[#…]` and has no CR yet, and at most
/// ``Configuration/maximumHeaderLength`` bytes. As soon as it stops matching
/// it is released as text. `#BIN#` inside a line is never a header. NUL bytes
/// at the start of a line pass through and keep the line start (padding).
///
/// When a header line is complete the output carries a ``Detection``: the
/// header and the bytes after its CR in the same chunk, which are the first
/// data bytes. The detector is then reset; after the transfer, call
/// ``reset(atLineStart:)`` and feed the receiver's remaining text through it
/// again (another header may follow).
public struct AutoBINDetector: Sendable {
    public struct Configuration: Hashable, Sendable {
        /// Longest header line held, from `#` to CR.
        public var maximumHeaderLength: Int
        /// A held header prefix that does not complete within this time is
        /// released as text; nil holds it until it completes or fails. (A
        /// header split across frames normally completes within seconds; a
        /// remote that prints a prompt starting with `#BIN#` and digits would
        /// otherwise not be shown.)
        public var holdTimeout: TimeInterval?

        public static let defaultHoldTimeout: TimeInterval = 30

        public init(maximumHeaderLength: Int = AutoBINHeader.defaultMaximumLineLength,
                    holdTimeout: TimeInterval? = Configuration.defaultHoldTimeout) {
            self.maximumHeaderLength = maximumHeaderLength
            self.holdTimeout = holdTimeout
        }
    }

    public struct Detection: Hashable, Sendable {
        public var header: AutoBINHeader
        /// The bytes after the header's CR in the chunk: data for the receiver.
        public var remainder: Data
    }

    public struct Output: Hashable, Sendable {
        /// Text for the terminal, in order, before any detected header.
        public var text: Data
        public var detection: Detection?
    }

    public let configuration: Configuration
    private var atLineStart: Bool
    private var held: [UInt8] = []
    private var recognizer: AutoBINHeader.Recognizer?
    private var heldSince: Date?

    /// - Parameter atLineStart: Whether the first byte fed starts a line.
    public init(configuration: Configuration = Configuration(), atLineStart: Bool = true) {
        self.configuration = configuration
        self.atLineStart = atLineStart
    }

    /// Number of bytes held back as a possible header prefix.
    public var pendingByteCount: Int { held.count }

    /// The bytes held back as a possible header prefix (e.g. to show them).
    public var pendingBytes: [UInt8] { held }

    /// When ``tick(now:)`` releases the held bytes.
    public var nextDeadline: Date? {
        guard let heldSince, let timeout = configuration.holdTimeout else { return nil }
        return heldSince.addingTimeInterval(max(timeout, 0))
    }

    public mutating func reset(atLineStart: Bool = true) {
        self.atLineStart = atLineStart
        held = []
        recognizer = nil
        heldSince = nil
    }

    /// Releases held bytes as text (e.g. when the link goes down).
    public mutating func flush() -> Data {
        let text = Data(held)
        held = []
        recognizer = nil
        heldSince = nil
        if !text.isEmpty { atLineStart = false }
        return text
    }

    /// Releases held bytes once ``Configuration/holdTimeout`` has passed.
    public mutating func tick(now: Date) -> Data {
        guard let due = nextDeadline, now >= due else { return Data() }
        return flush()
    }

    public mutating func receive(_ data: Data, now: Date) -> Output {
        var text = Data()
        let bytes = [UInt8](data)
        var textStart = 0
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if var current = recognizer {
                let status = current.feed(byte)
                recognizer = current
                switch status {
                case .incomplete:
                    held.append(byte)
                    index += 1
                    continue
                case .complete:
                    if let header = AutoBINHeader.parseLine(held) {
                        reset(atLineStart: true)
                        let remainder = Data(bytes[(index + 1)...])
                        return Output(text: text, detection: Detection(header: header, remainder: remainder))
                    }
                    fallthrough
                case .invalid:
                    // Not a header: the held bytes are text; this byte is
                    // looked at again as text in the middle of a line.
                    text.append(contentsOf: held)
                    held = []
                    recognizer = nil
                    heldSince = nil
                    atLineStart = false
                    textStart = index
                }
            }
            if atLineStart, byte == UInt8(ascii: "#") {
                text.append(contentsOf: bytes[textStart ..< index])
                var fresh = AutoBINHeader.Recognizer(maximumLength: configuration.maximumHeaderLength)
                _ = fresh.feed(byte)
                recognizer = fresh
                held = [byte]
                heldSince = now
                index += 1
                textStart = index
                continue
            }
            if byte == 0x0D || byte == 0x0A {
                atLineStart = true
            } else if byte != 0x00 {
                atLineStart = false
            }
            index += 1
        }
        if recognizer == nil {
            text.append(contentsOf: bytes[textStart...])
        }
        return Output(text: text, detection: nil)
    }
}
