// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A running record of one terminal link, to see where time goes or why a
/// link ended: AX.25 frames, link states and the text both ways, each line
/// with the time. Keeps only the newest lines.
public final class LinkLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var size = 0
    private let limit: Int
    private let start = Date()

    public init(limit: Int = 400_000) {
        self.limit = limit
    }

    /// Everything recorded, oldest first.
    public var text: String {
        lock.withLock { lines.joined(separator: "\n") }
    }

    public var isEmpty: Bool { lock.withLock { lines.isEmpty } }

    public func clear() {
        lock.withLock {
            lines = []
            size = 0
        }
    }

    public func note(_ text: String) {
        let stamp = Self.stamp.string(from: Date())
        let line = "\(stamp) \(text)"
        lock.withLock {
            lines.append(line)
            size += line.utf8.count + 1
            while size > limit, !lines.isEmpty {
                size -= lines.removeFirst().utf8.count + 1
            }
        }
    }

    /// Text that went over the link, readable, control characters shown.
    public func text(_ direction: String, _ data: Data) {
        var shown = ""
        for byte in data.prefix(2000) {
            switch byte {
            case 0x0D: shown += "⏎"
            case 0x0A: shown += "↓"
            case 0x20 ..< 0x7F: shown.unicodeScalars.append(UnicodeScalar(byte))
            case 0x80 ... 0xFF: shown.unicodeScalars.append(UnicodeScalar(byte))
            default: shown += String(format: "<%02X>", byte)
            }
        }
        if data.count > 2000 { shown += " … (\(data.count) Bytes)" }
        note("\(direction) \(shown)")
    }

    public func frame(_ direction: String, _ packet: AX25Packet) {
        let kind: String
        switch packet.control {
        case let .i(ns, nr): kind = "I \(ns)/\(nr) \(packet.information.count)B"
        case let .rr(nr): kind = "RR \(nr)"
        case let .rnr(nr): kind = "RNR \(nr)"
        case let .rej(nr): kind = "REJ \(nr)"
        case let .srej(nr): kind = "SREJ \(nr)"
        default: kind = "\(packet.control)".uppercased()
        }
        note("\(direction) \(packet.source)>\(packet.destination) \(kind)")
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}
