// Copyright 2026 the ios-aprs authors
// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The AX.25 frame check sequence: CRC-16/X.25 (ISO 3309 / HDLC).
///
/// Reflected polynomial `0x8408` (x¹⁶ + x¹² + x⁵ + 1), initial value `0xFFFF`,
/// final XOR `0xFFFF`. On the wire the FCS follows the frame, low byte first.
public enum AX25FCS {
    /// The CRC of `bytes`.
    public static func compute<Bytes: Sequence>(_ bytes: Bytes) -> UInt16 where Bytes.Element == UInt8 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0 ..< 8 {
                crc = crc & 0x0001 != 0 ? (crc >> 1) ^ 0x8408 : crc >> 1
            }
        }
        return crc ^ 0xFFFF
    }

    /// `data` followed by its FCS, low byte first.
    public static func appending(to data: Data) -> Data {
        let fcs = compute(data)
        var result = data
        result.append(UInt8(fcs & 0xFF))
        result.append(UInt8(fcs >> 8))
        return result
    }

    /// Splits `data` into its contents and trailing FCS and checks the FCS.
    /// Returns the contents, or nil if `data` is shorter than two bytes or the FCS does not match.
    public static func verified(_ data: Data) -> Data? {
        try? checked(data)
    }

    /// Like ``verified(_:)`` but throws a descriptive error.
    static func checked(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { throw AX25Error.datagramTooShort(length: bytes.count) }
        let contents = bytes[..<(bytes.count - 2)]
        let received = UInt16(bytes[bytes.count - 2]) | UInt16(bytes[bytes.count - 1]) << 8
        let computed = compute(contents)
        guard computed == received else { throw AX25Error.fcsMismatch(computed: computed, received: received) }
        return Data(contents)
    }
}
