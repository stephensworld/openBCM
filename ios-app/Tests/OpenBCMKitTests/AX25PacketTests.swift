// Copyright 2026 the ios-aprs authors
// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import OpenBCMKit

// Hand-assembled frames between DL1ABC-1 and DB0XYZ.
//
// An address is six callsign characters (ASCII shifted left by one bit, padded
// with spaces 0x40) and an SSID byte `C R R S S S S E`: C = C/H bit, R R =
// reserved (sent as 1 1), SSSS = SSID, E = address extension (1 on the last address).
//
// DB0XYZ:   D 0x88, B 0x84, 0 0x60, X 0xB0, Y 0xB2, Z 0xB4
// DL1ABC-1: D 0x88, L 0x98, 1 0x62, A 0x82, B 0x84, C 0x86; SSID 1 → 0x62
// DB0AAA:   D 0x88, B 0x84, 0 0x60, A 0x82, A 0x82, A 0x82
//
// Command (v2.0): destination C bit 1, source C bit 0. Response: the reverse.

private let destCall: [UInt8] = [0x88, 0x84, 0x60, 0xB0, 0xB2, 0xB4]
private let srcCall: [UInt8] = [0x88, 0x98, 0x62, 0x82, 0x84, 0x86]

/// Address field of a command without digipeaters: dest SSID byte 0xE0 (C=1, RR=11, SSID 0),
/// source 0x63 (C=0, RR=11, SSID 1, E=1).
private let commandHeader = destCall + [0xE0] + srcCall + [0x63]
/// Address field of a response: dest 0x60 (C=0), source 0xE3 (C=1, E=1).
private let responseHeader = destCall + [0x60] + srcCall + [0xE3]

final class AX25PacketTests: XCTestCase {
    let dest = try! AX25Address("DB0XYZ")
    let src = try! AX25Address("DL1ABC-1")

    private func packet(_ cr: AX25CommandResponse, _ control: AX25Control, pf: Bool = false,
                        info: [UInt8] = [], digis: [AX25Address] = []) throws -> AX25Packet {
        try AX25Packet(destination: dest, source: src, digipeaters: digis, commandResponse: cr,
                       control: control, pollFinal: pf, information: Data(info))
    }

    private func check(_ packet: AX25Packet, _ bytes: [UInt8], file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual([UInt8](packet.encoded()), bytes, "encode", file: file, line: line)
        XCTAssertEqual(try AX25Packet(decoding: Data(bytes)), packet, "decode", file: file, line: line)
    }

    func testSABMCommandWithPoll() throws {
        // SABM = 001P 1111 → 0x2F, P=1 → 0x3F.
        try check(packet(.command, .sabm, pf: true), commandHeader + [0x3F])
    }

    func testUAResponseWithFinal() throws {
        // UA = 011F 0011 → 0x63, F=1 → 0x73.
        try check(packet(.response, .ua, pf: true), responseHeader + [0x73])
    }

    func testDISCAndDM() throws {
        // DISC = 010P 0011 → 0x43 (P=1 0x53). DM = 000F 1111 → 0x0F (F=1 0x1F).
        try check(packet(.command, .disc, pf: true), commandHeader + [0x53])
        try check(packet(.response, .dm, pf: true), responseHeader + [0x1F])
        try check(packet(.response, .dm, pf: false), responseHeader + [0x0F])
    }

    func testIFrame() throws {
        // I frame: N(R) in bits 7-5, P bit 4, N(S) bits 3-1, bit 0 = 0.
        // N(R)=2, N(S)=3, P=0 → 010 0 011 0 = 0x46; PID 0xF0; "Hi".
        let frame = try AX25Packet(destination: dest, source: src, commandResponse: .command,
                                   control: .i(ns: 3, nr: 2), information: Data("Hi".utf8))
        XCTAssertEqual(frame.pid, 0xF0)
        try check(frame, commandHeader + [0x46, 0xF0, 0x48, 0x69])
        // N(R)=5, N(S)=7, P=1 → 101 1 111 0 = 0xBE, PID 0xCF, empty information field.
        let polled = try AX25Packet(destination: dest, source: src, commandResponse: .command,
                                    control: .i(ns: 7, nr: 5), pollFinal: true, pid: 0xCF)
        try check(polled, commandHeader + [0xBE, 0xCF])
    }

    func testSupervisoryFrames() throws {
        // S frame: N(R) bits 7-5, P/F bit 4, SS bits 3-2 (00 RR, 01 RNR, 10 REJ), bits 1-0 = 01.
        // RR N(R)=5 F=1: 101 1 00 01 = 0xB1.
        try check(packet(.response, .rr(nr: 5), pf: true), responseHeader + [0xB1])
        // RNR N(R)=0 F=0: 000 0 01 01 = 0x05.
        try check(packet(.response, .rnr(nr: 0)), responseHeader + [0x05])
        // REJ N(R)=7 F=0: 111 0 10 01 = 0xE9.
        try check(packet(.response, .rej(nr: 7)), responseHeader + [0xE9])
        // RR N(R)=3 as command with P=1: 011 1 00 01 = 0x71.
        try check(packet(.command, .rr(nr: 3), pf: true), commandHeader + [0x71])
    }

    func testFRMR() throws {
        // FRMR = 100F 0111 → 0x87 (F=1 0x97). Information: rejected control 0x2F,
        // V(R)=4 << 5 | C/R=0 << 4 | V(S)=1 << 1 = 0x82, flags W (bit 0) = 0x01.
        let info = AX25Packet.FrameRejectInfo(rejectedControl: 0x2F, rejectedWasResponse: false, vs: 1, vr: 4, w: true)
        XCTAssertEqual([UInt8](info.encoded), [0x2F, 0x82, 0x01])
        let frame = try packet(.response, .frmr, pf: true, info: [0x2F, 0x82, 0x01])
        try check(frame, responseHeader + [0x97, 0x2F, 0x82, 0x01])
        XCTAssertEqual(frame.frameRejectInfo, info)
        XCTAssertNil(frame.pid)
    }

    func testDigipeaterPathWithHBits() throws {
        // dest DB0XYZ (C=1) → 0xE0; source DL1ABC-1 (C=0, E=0) → 0x62;
        // DB0AAA with H bit set → 0xE0; DB0BBB-2 with H clear, last → 0x60|0x04|0x01 = 0x65.
        var aaa = try AX25Address("DB0AAA")
        aaa.flag = true
        let bbb = try AX25Address("DB0BBB-2")
        let frame = try packet(.command, .rr(nr: 1), pf: true, digis: [aaa, bbb])
        let digi1: [UInt8] = [0x88, 0x84, 0x60, 0x82, 0x82, 0x82, 0xE0]
        let digi2: [UInt8] = [0x88, 0x84, 0x60, 0x84, 0x84, 0x84, 0x65]
        var bytes: [UInt8] = destCall + [0xE0]
        bytes += srcCall + [0x62]
        bytes += digi1 + digi2
        bytes.append(0x31)
        try check(frame, bytes)
        XCTAssertFalse(frame.isFullyRepeated)
    }

    func testLegacyCommandResponseBits() throws {
        // Both C bits clear (v1): dest 0x60, source 0x63.
        let bytes = destCall + [0x60] + srcCall + [0x63] + [0x3F]
        let frame = try AX25Packet(decoding: Data(bytes))
        XCTAssertEqual(frame.commandResponse, .legacy)
        XCTAssertTrue(frame.isCommand)
        XCTAssertEqual([UInt8](frame.encoded()), bytes)
    }

    func testEveryControlByteRoundTrips() {
        for byte in 0 ... 255 {
            let (control, pf) = AX25Control.decode(UInt8(byte))
            XCTAssertEqual(control.encoded(pollFinal: pf), UInt8(byte), "control \(byte)")
        }
        XCTAssertEqual(AX25Control.decode(0x6F).control, .sabme)
        XCTAssertEqual(AX25Control.decode(0xAF).control, .xid)
        XCTAssertEqual(AX25Control.decode(0xF3).control, .test)
        XCTAssertEqual(AX25Control.decode(0x0D).control, .srej(nr: 0))
    }

    func testTruncatedAndMissingPID() {
        XCTAssertThrowsError(try AX25Packet(decoding: Data(commandHeader))) { error in
            XCTAssertEqual(error as? AX25Error, .truncatedFrame)
        }
        // I frame without PID.
        XCTAssertThrowsError(try AX25Packet(decoding: Data(commandHeader + [0x46])))
        XCTAssertThrowsError(try AX25Packet(decoding: Data(commandHeader.prefix(10))))
    }

    func testGarbageNeverTraps() {
        var rng = SplitMix64(seed: 7)
        let valid = commandHeader + [0x46, 0xF0, 0x48, 0x69]
        for round in 0 ..< 20_000 {
            var bytes: [UInt8]
            if round % 2 == 0 {
                bytes = (0 ..< Int(rng.next() % 90)).map { _ in UInt8(truncatingIfNeeded: rng.next()) }
            } else {
                bytes = valid
                for _ in 0 ..< 1 + Int(rng.next() % 4) {
                    bytes[Int(rng.next() % UInt64(bytes.count))] = UInt8(truncatingIfNeeded: rng.next())
                }
                if rng.next() % 3 == 0 { bytes = Array(bytes.prefix(Int(rng.next() % UInt64(bytes.count)))) }
            }
            if let decoded = try? AX25Packet(decoding: Data(bytes)) {
                XCTAssertEqual(try? AX25Packet(decoding: decoded.encoded()), decoded)
            }
            _ = try? AX25Packet(axudpDatagram: Data(bytes))
        }
    }
}

struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A value in 0..<1.
    mutating func unit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }
}
