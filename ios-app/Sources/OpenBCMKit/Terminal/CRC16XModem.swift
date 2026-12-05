// Copyright 2026 the ios-aprs authors
// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// CRC-16 with polynomial x^16+x^12+x^5+1 (0x1021), processed MSB first,
/// initial value 0 and no final inversion (CRC-16/XMODEM). This is the
/// checksum of AutoBIN file transfers. The check value for the ASCII string
/// `123456789` is 0x31C3.
///
/// The type is incremental: feed the data in any number of pieces with
/// ``update(_:)-swift.method`` and read ``value`` at the end.
public struct CRC16XModem: Hashable, Sendable {
    public private(set) var value: UInt16

    public init(value: UInt16 = 0) {
        self.value = value
    }

    /// The checksum of `bytes` in one go.
    public static func checksum(_ bytes: Data) -> UInt16 {
        var crc = CRC16XModem()
        crc.update(bytes)
        return crc.value
    }

    /// The checksum of `bytes` in one go.
    public static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var crc = CRC16XModem()
        crc.update(bytes)
        return crc.value
    }

    public mutating func update(_ bytes: Data) {
        bytes.withUnsafeBytes { update($0) }
    }

    public mutating func update(_ bytes: [UInt8]) {
        bytes.withUnsafeBytes { update($0) }
    }

    public mutating func update(_ bytes: UnsafeRawBufferPointer) {
        var crc = value
        Self.table.withUnsafeBufferPointer { table in
            for byte in bytes {
                crc = (crc << 8) ^ table[Int(UInt8(truncatingIfNeeded: crc >> 8) ^ byte)]
            }
        }
        value = crc
    }

    public mutating func update(_ byte: UInt8) {
        value = (value << 8) ^ Self.table[Int(UInt8(truncatingIfNeeded: value >> 8) ^ byte)]
    }

    static let table: [UInt16] = (0 ..< 256).map { index -> UInt16 in
        var crc = UInt16(index) << 8
        for _ in 0 ..< 8 {
            crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1
        }
        return crc
    }
}

/// The checksum packet radio mailboxes and terminals traditionally use for
/// AutoBIN: the same polynomial (0x1021), MSB first and initial value 0 as
/// ``CRC16XModem``, but each data byte is shifted in at the low end of the
/// register and no 16 zero bits are appended at the end. The check value for
/// the ASCII string `123456789` is 0xBEEF.
///
/// Incremental like ``CRC16XModem``.
public struct CRC16AutoBIN: Hashable, Sendable {
    public private(set) var value: UInt16

    public init(value: UInt16 = 0) {
        self.value = value
    }

    /// The checksum of `bytes` in one go.
    public static func checksum(_ bytes: Data) -> UInt16 {
        var crc = CRC16AutoBIN()
        crc.update(bytes)
        return crc.value
    }

    /// The checksum of `bytes` in one go.
    public static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var crc = CRC16AutoBIN()
        crc.update(bytes)
        return crc.value
    }

    public mutating func update(_ bytes: Data) {
        bytes.withUnsafeBytes { update($0) }
    }

    public mutating func update(_ bytes: [UInt8]) {
        bytes.withUnsafeBytes { update($0) }
    }

    public mutating func update(_ bytes: UnsafeRawBufferPointer) {
        var crc = value
        CRC16XModem.table.withUnsafeBufferPointer { table in
            for byte in bytes {
                crc = table[Int(crc >> 8)] ^ ((crc << 8) | UInt16(byte))
            }
        }
        value = crc
    }

    public mutating func update(_ byte: UInt8) {
        value = CRC16XModem.table[Int(value >> 8)] ^ ((value << 8) | UInt16(byte))
    }
}
