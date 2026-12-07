// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import OpenBCMKit

/// Sysop login over telnet against the test mailbox on port 4719, whose
/// `passwd.bcm` holds `abcdefghijklmno`, `geheimmd2`, `geheimmd5`. Reached
/// through a non-local address (`OPENBCM_TEST_HOST`, set to one of this
/// machine's addresses), as 127.0.0.1 is trusted and always sysop; login
/// DB1ABC with TTY password `tty1234`. Skipped when not set up.
final class LiveSysopTests: XCTestCase {
    private func client() throws -> TerminalClient {
        let host = ProcessInfo.processInfo.environment["OPENBCM_TEST_HOST"] ?? ""
        try XCTSkipIf(host.isEmpty, "OPENBCM_TEST_HOST not set")
        try XCTSkipUnless(TCPStream.isOpen(host: host, port: 4719), "no test mailbox")
        return try TerminalClient.telnet(host: host, port: 4719, callsign: "DB1ABC", password: "tty1234")
    }

    func testSysopMethods() async throws {
        let box = try client()
        defer { Task { await box.disconnect() } }
        try await box.becomeSysop(method: .baycom, password: "abcdefghijklmno")
        try await box.becomeSysop(method: .md2, password: "geheimmd2")
        try await box.becomeSysop(method: .md5, password: "geheimmd5")
    }

    func testWrongPassword() async throws {
        let box = try client()
        defer { Task { await box.disconnect() } }
        do {
            try await box.becomeSysop(method: .md2, password: "falsch")
            XCTFail("accepted a wrong password")
        } catch {}
    }

    func testSysopCommand() async throws {
        let box = try client()
        defer { Task { await box.disconnect() } }
        let refused = try await box.command("MKBOARD / APPTEST")
        print("MKBOARD ohne Sysop:", refused)
        let text = try await box.sysopCommand("MKBOARD / APPTEST", method: .baycom, password: "abcdefghijklmno")
        print("MKBOARD:", text)
        let boards = try await box.boards()
        XCTAssertTrue(boards.contains { $0.name == "APPTEST" })
        let rm = try await box.sysopCommand("RMBOARD APPTEST", method: .baycom, password: "abcdefghijklmno")
        print("RMBOARD:", rm)
    }
}
