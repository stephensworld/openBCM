// Copyright 2026 the ios-aprs authors
// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

/// One address of an AX.25 address field: a callsign of up to six characters
/// `A`–`Z`/`0`–`9`, a numeric SSID 0–15 and the top bit of the SSID byte.
///
/// On the wire an address takes seven bytes: the callsign padded with spaces to
/// six characters, each shifted left by one bit, followed by the SSID byte
/// `CRRSSSSE` (C/H bit, two reserved bits, SSID, address extension bit).
public struct AX25Address: Hashable, Sendable, CustomStringConvertible {
    /// The number of bytes of an encoded address.
    public static let encodedLength = 7
    /// The maximum callsign length.
    public static let maxCallsignLength = 6

    /// The callsign without SSID (1–6 uppercase letters or digits).
    public let callsign: String
    /// The SSID, 0–15.
    public let ssid: UInt8
    /// The top bit of the SSID byte. For a digipeater this is the H
    /// ("has been repeated") bit; for destination and source it is the C bit
    /// (command/response; a version 2 command frame sets it on the destination
    /// and clears it on the source).
    public var flag: Bool

    /// Builds an address, validating callsign and SSID.
    public init(callsign: String, ssid: UInt8 = 0, flag: Bool = false) throws {
        let bytes = Array(callsign.utf8)
        guard (1...Self.maxCallsignLength).contains(bytes.count),
              bytes.allSatisfy(Self.isCallsignByte),
              ssid <= 15
        else {
            throw AX25Error.invalidCallsign(ssid == 0 ? callsign : "\(callsign)-\(ssid)")
        }
        self.callsign = callsign
        self.ssid = ssid
        self.flag = flag
    }

    /// Parses `CALL` or `CALL-SSID` (SSID 0–15, decimal). A trailing `*` sets ``flag``.
    /// Lowercase letters are rejected because AX.25 addresses are uppercase only.
    public init(_ string: String) throws {
        var text = Substring(string)
        var flag = false
        if text.hasSuffix("*") {
            text = text.dropLast()
            flag = true
        }
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        let base: Substring
        var ssid: UInt8 = 0
        switch parts.count {
        case 1:
            base = parts[0]
        case 2:
            base = parts[0]
            guard (1...2).contains(parts[1].utf8.count),
                  parts[1].utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
                  let value = UInt8(parts[1]), value <= 15
            else { throw AX25Error.invalidCallsign(string) }
            ssid = value
        default:
            throw AX25Error.invalidCallsign(string)
        }
        do {
            try self.init(callsign: String(base), ssid: ssid, flag: flag)
        } catch {
            throw AX25Error.invalidCallsign(string)
        }
    }

    /// `CALL` or `CALL-SSID`, without any `*` marker.
    public var description: String {
        ssid == 0 ? callsign : "\(callsign)-\(ssid)"
    }

    /// Encodes the seven-byte wire form. `isLast` sets the address extension bit.
    /// The two reserved bits are set to 1, as recommended by the AX.25 specification.
    public func encoded(isLast: Bool) -> [UInt8] {
        var bytes = [UInt8](repeating: 0x20 << 1, count: Self.encodedLength)
        for (index, byte) in callsign.utf8.enumerated() {
            bytes[index] = byte << 1
        }
        var ssidByte: UInt8 = 0x60 | (ssid << 1)
        if flag { ssidByte |= 0x80 }
        if isLast { ssidByte |= 0x01 }
        bytes[6] = ssidByte
        return bytes
    }

    /// Decodes seven bytes starting at `offset`. Returns nil if the bytes are not
    /// available or do not form a valid address. The second value is the
    /// address extension bit (true for the last address of the field).
    static func decode(_ bytes: [UInt8], at offset: Int) -> (address: AX25Address, isLast: Bool)? {
        guard offset >= 0, offset <= bytes.count - encodedLength else { return nil }
        var characters: [UInt8] = []
        var sawPadding = false
        for index in offset ..< offset + 6 {
            let raw = bytes[index]
            // The low bit of a callsign byte is always zero.
            guard raw & 0x01 == 0 else { return nil }
            let character = raw >> 1
            if character == 0x20 {
                sawPadding = true
                continue
            }
            // Padding only at the end, and only letters/digits otherwise.
            guard !sawPadding, isCallsignByte(character) else { return nil }
            characters.append(character)
        }
        guard !characters.isEmpty else { return nil }
        let ssidByte = bytes[offset + 6]
        let callsign = String(decoding: characters, as: UTF8.self)
        guard let address = try? AX25Address(callsign: callsign,
                                             ssid: (ssidByte >> 1) & 0x0F,
                                             flag: ssidByte & 0x80 != 0)
        else { return nil }
        return (address, ssidByte & 0x01 != 0)
    }

    static func isCallsignByte(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A)
    }
}
