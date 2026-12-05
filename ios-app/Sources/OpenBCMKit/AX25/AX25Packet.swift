// Copyright 2026 the ios-aprs authors
// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The control field of an AX.25 version 2.0 (modulo 8) frame, without the P/F bit.
///
/// Bit layout of the control byte (bit 0 is the least significant bit and is
/// sent first):
///
/// ```
///          7 6 5   4   3 2 1   0
/// I frame  N(R)    P   N(S)    0
/// S frame  N(R)    P/F S S 0   1      SS: 00 RR, 01 RNR, 10 REJ, 11 SREJ
/// U frame  M M M   P/F M M 1   1
/// ```
///
/// U frame control bytes with P/F cleared: SABME `0x6F`, SABM `0x2F`, DISC `0x43`,
/// DM `0x0F`, UA `0x63`, FRMR `0x87`, UI `0x03`, XID `0xAF`, TEST `0xE3`.
/// SABME, SREJ, XID and TEST belong to AX.25 v2.2; they are decoded so that a
/// version 2.0 station can recognise and answer them, and so that a monitor can show them.
public enum AX25Control: Hashable, Sendable {
    /// Information frame with send and receive sequence numbers (0–7).
    case i(ns: UInt8, nr: UInt8)
    /// Receive ready.
    case rr(nr: UInt8)
    /// Receive not ready.
    case rnr(nr: UInt8)
    /// Reject.
    case rej(nr: UInt8)
    /// Selective reject (v2.2; decoded only).
    case srej(nr: UInt8)
    /// Set asynchronous balanced mode (connect request).
    case sabm
    /// Set asynchronous balanced mode extended (v2.2 modulo 128; decoded only).
    case sabme
    /// Disconnect.
    case disc
    /// Disconnected mode.
    case dm
    /// Unnumbered acknowledge.
    case ua
    /// Frame reject.
    case frmr
    /// Unnumbered information.
    case ui
    /// Exchange identification (v2.2).
    case xid
    /// Test.
    case test
    /// A U frame control byte (P/F bit cleared) that matches no known frame type.
    case unknownU(UInt8)

    static let pfBit: UInt8 = 0x10

    /// The control byte with the given P/F bit.
    public func encoded(pollFinal: Bool) -> UInt8 {
        let pf: UInt8 = pollFinal ? Self.pfBit : 0
        switch self {
        case let .i(ns, nr): return (nr & 7) << 5 | pf | (ns & 7) << 1
        case let .rr(nr): return (nr & 7) << 5 | pf | 0x01
        case let .rnr(nr): return (nr & 7) << 5 | pf | 0x05
        case let .rej(nr): return (nr & 7) << 5 | pf | 0x09
        case let .srej(nr): return (nr & 7) << 5 | pf | 0x0D
        case .sabm: return 0x2F | pf
        case .sabme: return 0x6F | pf
        case .disc: return 0x43 | pf
        case .dm: return 0x0F | pf
        case .ua: return 0x63 | pf
        case .frmr: return 0x87 | pf
        case .ui: return 0x03 | pf
        case .xid: return 0xAF | pf
        case .test: return 0xE3 | pf
        case let .unknownU(raw): return (raw & ~Self.pfBit) | 0x03 | pf
        }
    }

    /// Splits a control byte into frame type and P/F bit. Every byte decodes to something.
    public static func decode(_ byte: UInt8) -> (control: AX25Control, pollFinal: Bool) {
        let pf = byte & pfBit != 0
        let nr = byte >> 5
        if byte & 0x01 == 0 {
            return (.i(ns: (byte >> 1) & 7, nr: nr), pf)
        }
        if byte & 0x03 == 0x01 {
            switch (byte >> 2) & 0x03 {
            case 0: return (.rr(nr: nr), pf)
            case 1: return (.rnr(nr: nr), pf)
            case 2: return (.rej(nr: nr), pf)
            default: return (.srej(nr: nr), pf)
            }
        }
        switch byte & ~pfBit {
        case 0x2F: return (.sabm, pf)
        case 0x6F: return (.sabme, pf)
        case 0x43: return (.disc, pf)
        case 0x0F: return (.dm, pf)
        case 0x63: return (.ua, pf)
        case 0x87: return (.frmr, pf)
        case 0x03: return (.ui, pf)
        case 0xAF: return (.xid, pf)
        case 0xE3: return (.test, pf)
        default: return (.unknownU(byte & ~pfBit), pf)
        }
    }

    /// Whether frames of this type carry a PID byte (I and UI frames).
    public var hasPID: Bool {
        switch self {
        case .i, .ui: return true
        default: return false
        }
    }

    /// N(R) for I and S frames.
    public var nr: UInt8? {
        switch self {
        case let .i(_, nr), let .rr(nr), let .rnr(nr), let .rej(nr), let .srej(nr): return nr
        default: return nil
        }
    }

    /// Whether this is a supervisory frame (RR, RNR, REJ, SREJ).
    public var isSupervisory: Bool {
        switch self {
        case .rr, .rnr, .rej, .srej: return true
        default: return false
        }
    }
}

/// Command or response, as signalled by the C bits of the destination and source
/// address (AX.25 v2.0): a command has the destination C bit set and the source
/// C bit cleared, a response the other way round. Frames with both bits equal
/// come from version 1 stations and are ``legacy``.
public enum AX25CommandResponse: Hashable, Sendable {
    case command
    case response
    /// Both C bits equal (AX.25 v1, or a sender that does not set them).
    case legacy
}

/// Any AX.25 v2.0 frame (modulo 8), without HDLC flags and FCS.
///
/// Wire layout: destination (7 bytes), source (7), 0–8 digipeaters (7 each),
/// control (1), PID (1, I and UI frames only), information field.
///
/// The C bits of destination and source are not stored in the addresses (their
/// ``AX25Address/flag`` is always false here) but in ``commandResponse``; the
/// ``AX25Address/flag`` of each digipeater is its H bit.
public struct AX25Packet: Hashable, Sendable {
    /// The maximum number of digipeater addresses in an AX.25 v2 address field.
    public static let maxDigipeaters = 8
    /// The protocol identifier for "no layer 3 protocol".
    public static let noLayer3PID: UInt8 = 0xF0
    /// The smallest valid AXUDP datagram: two addresses, control, PID and FCS.
    public static let minimumDatagramLength = 2 * AX25Address.encodedLength + 2 + 2

    public var destination: AX25Address
    public var source: AX25Address
    /// The digipeaters in path order; ``AX25Address/flag`` is the H ("has been repeated") bit.
    public var digipeaters: [AX25Address]
    public var commandResponse: AX25CommandResponse
    public var control: AX25Control
    /// The P bit of a command or the F bit of a response.
    public var pollFinal: Bool
    /// The protocol identifier; present exactly on I and UI frames.
    public var pid: UInt8?
    /// The information field (I, UI, FRMR, XID, TEST; empty for other frames).
    public var information: Data

    /// Builds a frame. For I and UI frames a missing `pid` becomes `0xF0` (no layer 3);
    /// for other frames `pid` is dropped. Throws for more than eight digipeaters.
    public init(destination: AX25Address, source: AX25Address, digipeaters: [AX25Address] = [],
                commandResponse: AX25CommandResponse, control: AX25Control, pollFinal: Bool = false,
                pid: UInt8? = nil, information: Data = Data()) throws {
        guard digipeaters.count <= AX25Packet.maxDigipeaters else {
            throw AX25Error.tooManyDigipeaters(digipeaters.count)
        }
        self.destination = Self.withoutFlag(destination)
        self.source = Self.withoutFlag(source)
        self.digipeaters = digipeaters
        self.commandResponse = commandResponse
        self.control = control
        self.pollFinal = pollFinal
        self.pid = control.hasPID ? (pid ?? AX25Packet.noLayer3PID) : nil
        self.information = information
    }

    /// Decodes a frame (without flags and FCS). Never traps on malformed input.
    ///
    /// Throws ``AX25Error/truncatedFrame`` (also for an I or UI frame without PID),
    /// ``AX25Error/invalidAddress(index:)``, ``AX25Error/missingSourceAddress`` or
    /// ``AX25Error/tooManyDigipeaters(_:)``. Any control byte is accepted.
    public init(decoding data: Data) throws {
        let bytes = [UInt8](data)
        var addresses: [AX25Address] = []
        var offset = 0
        while true {
            guard offset + AX25Address.encodedLength <= bytes.count else { throw AX25Error.truncatedFrame }
            guard let (address, isLast) = AX25Address.decode(bytes, at: offset) else {
                throw AX25Error.invalidAddress(index: addresses.count)
            }
            addresses.append(address)
            offset += AX25Address.encodedLength
            if isLast { break }
            if addresses.count == 2 + AX25Packet.maxDigipeaters {
                throw AX25Error.tooManyDigipeaters(AX25Packet.maxDigipeaters + 1)
            }
        }
        guard addresses.count >= 2 else { throw AX25Error.missingSourceAddress }
        guard offset < bytes.count else { throw AX25Error.truncatedFrame }
        let (control, pollFinal) = AX25Control.decode(bytes[offset])
        offset += 1
        var pid: UInt8?
        if control.hasPID {
            guard offset < bytes.count else { throw AX25Error.truncatedFrame }
            pid = bytes[offset]
            offset += 1
        }
        let commandResponse: AX25CommandResponse
        switch (addresses[0].flag, addresses[1].flag) {
        case (true, false): commandResponse = .command
        case (false, true): commandResponse = .response
        default: commandResponse = .legacy
        }
        try self.init(destination: addresses[0], source: addresses[1],
                      digipeaters: Array(addresses[2...]), commandResponse: commandResponse,
                      control: control, pollFinal: pollFinal, pid: pid,
                      information: Data(bytes[offset...]))
    }

    /// Decodes an AXUDP datagram (frame followed by its FCS).
    public init(axudpDatagram datagram: Data) throws {
        guard datagram.count >= AX25Packet.minimumDatagramLength - 1 else {
            throw AX25Error.datagramTooShort(length: datagram.count)
        }
        try self.init(decoding: AX25FCS.checked(datagram))
    }

    /// The wire form (without flags and FCS).
    public func encoded() -> Data {
        var data = Data(capacity: AX25Address.encodedLength * (2 + digipeaters.count) + 2 + information.count)
        var dest = destination
        var src = source
        switch commandResponse {
        case .command: dest.flag = true; src.flag = false
        case .response: dest.flag = false; src.flag = true
        case .legacy: dest.flag = false; src.flag = false
        }
        data.append(contentsOf: dest.encoded(isLast: false))
        data.append(contentsOf: src.encoded(isLast: digipeaters.isEmpty))
        for (index, digipeater) in digipeaters.enumerated() {
            data.append(contentsOf: digipeater.encoded(isLast: index == digipeaters.count - 1))
        }
        data.append(control.encoded(pollFinal: pollFinal))
        if control.hasPID { data.append(pid ?? AX25Packet.noLayer3PID) }
        data.append(information)
        return data
    }

    /// The AXUDP datagram (frame followed by its FCS).
    public func axudpDatagram() -> Data {
        AX25FCS.appending(to: encoded())
    }

    // MARK: Command/response helpers

    /// Whether the frame counts as a command. Legacy frames count as commands
    /// for frame types that only exist as commands, and for supervisory frames
    /// (so that a poll from a version 1 station is answered).
    public var isCommand: Bool {
        switch commandResponse {
        case .command: return true
        case .response: return false
        case .legacy:
            switch control {
            case .ua, .dm, .frmr: return false
            default: return true
            }
        }
    }

    /// Whether the frame counts as a response (legacy supervisory frames count as both).
    public var isResponse: Bool {
        switch commandResponse {
        case .command: return false
        case .response: return true
        case .legacy:
            switch control {
            case .i, .sabm, .sabme, .disc, .ui: return false
            default: return true
            }
        }
    }

    /// Whether all digipeaters of the path have repeated the frame (H bits set),
    /// i.e. it has reached its destination. True without digipeaters.
    public var isFullyRepeated: Bool {
        digipeaters.allSatisfy(\.flag)
    }

    private static func withoutFlag(_ address: AX25Address) -> AX25Address {
        var copy = address
        copy.flag = false
        return copy
    }
}

extension AX25Packet {
    /// FRMR information field of AX.25 v2.0 (three bytes):
    ///
    /// ```
    /// byte 0: the rejected control field
    /// byte 1: V(R) << 5 | C/R << 4 | V(S) << 1      (C/R = 1: the rejected frame was a response)
    /// byte 2: 0000 Z Y X W
    /// ```
    ///
    /// W: control field invalid or not implemented; X: information field not
    /// permitted with this frame type (sent together with W); Y: information field
    /// too long; Z: invalid N(R).
    public struct FrameRejectInfo: Hashable, Sendable {
        public var rejectedControl: UInt8
        public var rejectedWasResponse: Bool
        public var vs: UInt8
        public var vr: UInt8
        public var w: Bool
        public var x: Bool
        public var y: Bool
        public var z: Bool

        public init(rejectedControl: UInt8, rejectedWasResponse: Bool, vs: UInt8, vr: UInt8,
                    w: Bool = false, x: Bool = false, y: Bool = false, z: Bool = false) {
            self.rejectedControl = rejectedControl
            self.rejectedWasResponse = rejectedWasResponse
            self.vs = vs & 7
            self.vr = vr & 7
            self.w = w
            self.x = x
            self.y = y
            self.z = z
        }

        public init?(_ information: Data) {
            guard information.count >= 3 else { return nil }
            let bytes = [UInt8](information.prefix(3))
            self.init(rejectedControl: bytes[0], rejectedWasResponse: bytes[1] & 0x10 != 0,
                      vs: (bytes[1] >> 1) & 7, vr: bytes[1] >> 5,
                      w: bytes[2] & 1 != 0, x: bytes[2] & 2 != 0, y: bytes[2] & 4 != 0, z: bytes[2] & 8 != 0)
        }

        public var encoded: Data {
            let flags: UInt8 = (w ? 1 : 0) | (x ? 2 : 0) | (y ? 4 : 0) | (z ? 8 : 0)
            return Data([rejectedControl, vr << 5 | (rejectedWasResponse ? 0x10 : 0) | vs << 1, flags])
        }
    }

    /// The decoded FRMR information field, for FRMR frames with at least three information bytes.
    public var frameRejectInfo: FrameRejectInfo? {
        control == .frmr ? FrameRejectInfo(information) : nil
    }
}
