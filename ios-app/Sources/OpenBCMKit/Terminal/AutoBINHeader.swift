// Copyright 2026 the ios-aprs authors
// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The header line of an AutoBIN binary transfer:
/// `#BIN#<length>[#|<crc>][#$<timestamp>][#<filename>]` followed by CR.
///
/// Only `#BIN#` and the decimal length are mandatory. The byte after the
/// terminating CR is the first data byte, and exactly ``length`` bytes follow.
///
/// Parsing is tolerant:
/// - NUL bytes anywhere after the leading `#` and before the CR are ignored
///   (stored headers may be padded with them).
/// - Fields after the length are separated by `#`. A field starting with `|`
///   is the decimal CRC, one starting with `$` the timestamp (kept as raw
///   text), and the first other field is the file name,
///   which runs to the end of the line, `#` included. Fields that cannot be
///   understood (e.g. a CRC that is no number) end up in
///   ``unrecognizedFields``; they never make the header invalid.
/// - A header is only recognised at the start of a line (after CR or LF, or
///   at the start of the stream). LF inside the header line or anything but
///   `#`, CR or NUL right after the length digits makes it ordinary text.
public struct AutoBINHeader: Hashable, Sendable {
    /// Number of data bytes after the header line.
    public var length: Int
    /// Checksum of the data (``CRC16AutoBIN``; some systems use ``CRC16XModem``), if the header has one.
    public var crc: UInt16?
    /// Raw text of the `#$` field (format not standardised; commonly 8 hex
    /// digits of a DOS date and time).
    public var timestamp: String?
    /// The file name as sent, not sanitised. Use ``safeFilename`` to store it.
    public var filename: String?
    /// Fields that were present but not understood, as received (with their
    /// `|` or `$` marker).
    public var unrecognizedFields: [String]

    /// Largest accepted header line, from the leading `#` to the CR.
    public static let defaultMaximumLineLength = 512
    /// Longest accepted length field (digits).
    static let maximumLengthDigits = 15

    public init(length: Int, crc: UInt16? = nil, timestamp: String? = nil, filename: String? = nil,
                unrecognizedFields: [String] = []) {
        self.length = length
        self.crc = crc
        self.timestamp = timestamp
        self.filename = filename
        self.unrecognizedFields = unrecognizedFields
    }


    /// ``filename`` made safe for storing (see ``sanitizedFilename(_:maximumLength:fallback:)``).
    public var safeFilename: String {
        Self.sanitizedFilename(filename)
    }

    // MARK: Encoding

    /// The optional fields an encoded header carries (when the value is set).
    public struct Fields: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let crc = Fields(rawValue: 1)
        public static let timestamp = Fields(rawValue: 2)
        public static let filename = Fields(rawValue: 4)
        /// Length, CRC and file name.
        public static let standard: Fields = [.crc, .filename]
    }

    /// The header line including the terminating CR, without leading CR.
    /// Fields that are not selected or not set are left out; the file name
    /// is written as UTF-8 exactly as it is.
    public func encoded(fields: Fields = .standard) -> Data {
        var text = "#BIN#\(max(length, 0))"
        if fields.contains(.crc), let crc { text += "#|\(crc)" }
        if fields.contains(.timestamp), let timestamp, !timestamp.isEmpty { text += "#$\(timestamp)" }
        if fields.contains(.filename), let filename, !filename.isEmpty { text += "#\(filename)" }
        var data = Data(text.utf8)
        data.append(0x0D)
        return data
    }

    // MARK: Recognising

    /// Incremental check of a possible header line, fed byte by byte from
    /// its leading `#` to its CR.
    public struct Recognizer: Hashable, Sendable {
        public enum Status: Hashable, Sendable {
            /// The bytes so far cannot start a header.
            case invalid
            /// A header prefix; more bytes are needed.
            case incomplete
            /// The byte fed was the CR ending a well-formed header line.
            case complete
        }

        private enum Stage: Hashable, Sendable {
            case magic(Int)
            case digits(Int)
            case fields
            case done(Status)
        }

        private static let magic: [UInt8] = Array("#BIN#".utf8)
        private var stage: Stage = .magic(0)
        private var count = 0
        public let maximumLength: Int

        public init(maximumLength: Int = AutoBINHeader.defaultMaximumLineLength) {
            self.maximumLength = max(maximumLength, 16)
        }

        /// Number of bytes fed so far.
        public var byteCount: Int { count }

        public mutating func feed(_ byte: UInt8) -> Status {
            if case let .done(status) = stage { return status == .complete ? .invalid : status }
            count += 1
            let status = step(byte)
            if status == .incomplete, count >= maximumLength {
                stage = .done(.invalid)
                return .invalid
            }
            if status != .incomplete { stage = .done(status) }
            return status
        }

        private mutating func step(_ byte: UInt8) -> Status {
            switch stage {
            case let .magic(index):
                if index > 0, byte == 0x00 { return .incomplete }
                guard byte == Self.magic[index] else { return .invalid }
                stage = index + 1 == Self.magic.count ? .digits(0) : .magic(index + 1)
                return .incomplete
            case let .digits(digits):
                switch byte {
                case 0x30 ... 0x39:
                    guard digits < AutoBINHeader.maximumLengthDigits else { return .invalid }
                    stage = .digits(digits + 1)
                    return .incomplete
                case 0x00:
                    return .incomplete
                case UInt8(ascii: "#") where digits > 0:
                    stage = .fields
                    return .incomplete
                case 0x0D where digits > 0:
                    return .complete
                default:
                    return .invalid
                }
            case .fields:
                switch byte {
                case 0x0D: return .complete
                case 0x0A: return .invalid
                default: return .incomplete
                }
            case let .done(status):
                return status
            }
        }
    }

    /// Parses a complete header line from its leading `#` up to, not
    /// including, the CR. Returns nil when it is not a header.
    public static func parseLine(_ line: some Collection<UInt8>) -> AutoBINHeader? {
        let bytes = line.filter { $0 != 0x00 }
        let magic = Array("#BIN#".utf8)
        guard bytes.count > magic.count, Array(bytes.prefix(magic.count)) == magic,
              !bytes.contains(0x0D), !bytes.contains(0x0A) else { return nil }
        var index = magic.count
        var length = 0
        var digits = 0
        while index < bytes.count, (0x30 ... 0x39).contains(bytes[index]) {
            guard digits < maximumLengthDigits else { return nil }
            length = length * 10 + Int(bytes[index] - 0x30)
            digits += 1
            index += 1
        }
        guard digits > 0 else { return nil }
        var header = AutoBINHeader(length: length)
        guard index < bytes.count else { return header }
        guard bytes[index] == UInt8(ascii: "#") else { return nil }
        index += 1
        let hash = UInt8(ascii: "#")
        while index < bytes.count {
            let marker = bytes[index]
            if marker == hash {
                // Empty field.
                index += 1
                continue
            }
            if marker == UInt8(ascii: "|") || marker == UInt8(ascii: "$") {
                let end = bytes[index...].firstIndex(of: hash) ?? bytes.count
                let value = decodeText(bytes[(index + 1) ..< end]).trimmingCharacters(in: .whitespaces)
                if marker == UInt8(ascii: "|") {
                    if header.crc == nil, let crc = parseCRC(value) {
                        header.crc = crc
                    } else {
                        header.unrecognizedFields.append("|" + value)
                    }
                } else if header.timestamp == nil, !value.isEmpty {
                    header.timestamp = value
                } else {
                    header.unrecognizedFields.append("$" + value)
                }
                index = end + 1
                continue
            }
            // The file name: the rest of the line.
            let name = decodeText(bytes[index...])
            if !name.isEmpty { header.filename = name }
            break
        }
        return header
    }

    private static func parseCRC(_ text: String) -> UInt16? {
        guard !text.isEmpty, text.count <= 6, text.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(text), value <= Int(UInt16.max) else { return nil }
        return UInt16(value)
    }

    /// UTF-8 when the bytes are valid UTF-8, otherwise ISO 8859-1.
    static func decodeText(_ bytes: some Collection<UInt8>) -> String {
        if let text = String(data: Data(bytes), encoding: .utf8) { return text }
        return String(bytes.map { Character(Unicode.Scalar($0)) })
    }

    // MARK: File names

    /// Makes a received file name safe to store: only the part after the
    /// last `/`, `\` or `:` (so `C:\DIR\FOTO.JPG` and `../x/y.jpg` lose their
    /// directories), without control characters, with `<>:"|?*` replaced by
    /// `_`, without leading dots and surrounding spaces, and at most
    /// `maximumLength` characters (the extension is kept when shortening).
    /// Falls back to `fallback` when nothing is left.
    public static func sanitizedFilename(_ raw: String?, maximumLength: Int = 64,
                                         fallback: String = "download.bin") -> String {
        guard let raw else { return fallback }
        let last = raw.split(omittingEmptySubsequences: false,
                             whereSeparator: { $0 == "/" || $0 == "\\" || $0 == ":" }).last.map(String.init) ?? ""
        var scalars = String.UnicodeScalarView()
        for scalar in last.unicodeScalars {
            let value = scalar.value
            if value < 0x20 || (0x7F ... 0x9F).contains(value) { continue }
            if "<>:\"|?*".unicodeScalars.contains(scalar) {
                scalars.append("_")
            } else {
                scalars.append(scalar)
            }
        }
        var name = String(scalars).trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") || name.hasPrefix(" ") { name.removeFirst() }
        while name.hasSuffix(".") || name.hasSuffix(" ") { name.removeLast() }
        guard !name.isEmpty else { return fallback }
        return shortened(name, to: max(maximumLength, 1))
    }


    private static func shortened(_ name: String, to limit: Int) -> String {
        guard name.count > limit else { return name }
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            let ext = String(name[dot...])
            if ext.count <= 10, ext.count < limit {
                return String(name[..<dot].prefix(limit - ext.count)) + ext
            }
        }
        return String(name.prefix(limit))
    }
}
