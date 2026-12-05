// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import OpenBCMKit
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A telnet connection as a byte stream, for tests against a mailbox on
/// this machine: plain TCP, telnet commands (IAC) taken out of the data.
final class TelnetStream: ByteStream, @unchecked Sendable {
    let host: String
    let port: UInt16
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var continuation: AsyncStream<ByteStreamEvent>.Continuation?

    init(host: String = "127.0.0.1", port: UInt16) {
        self.host = host
        self.port = port
    }

    /// A TCP connection to `host:port` is possible.
    static func isOpen(host: String = "127.0.0.1", port: UInt16) -> Bool {
        let fd = connectSocket(host: host, port: port)
        guard fd >= 0 else { return false }
        _ = closeSocket(fd)
        return true
    }

    func open() async throws -> AsyncStream<ByteStreamEvent> {
        let fd = Self.connectSocket(host: host, port: port)
        guard fd >= 0 else { throw BoxError.cannotConnect("connect failed") }
        let (stream, continuation) = AsyncStream<ByteStreamEvent>.makeStream()
        lock.withLock {
            self.fd = fd
            self.continuation = continuation
        }
        let thread = Thread { [weak self] in self?.readLoop(fd) }
        thread.start()
        return stream
    }

    func send(_ data: Data) {
        let fd = lock.withLock { self.fd }
        guard fd >= 0 else { return }
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = Self.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                if n <= 0 { return }
                offset += n
            }
        }
    }

    func close() async {
        let fd = lock.withLock { () -> Int32 in
            defer { self.fd = -1 }
            return self.fd
        }
        if fd >= 0 {
            _ = shutdown(fd, Int32(SHUT_RDWR))
        }
    }

    private func readLoop(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var iac = TelnetFilter()
        while true {
            let n = buffer.withUnsafeMutableBytes { Self.read(fd, $0.baseAddress!, $0.count) }
            if n <= 0 { break }
            let data = iac.filter(buffer[0..<n])
            if !data.isEmpty {
                lock.withLock { _ = continuation?.yield(.data(data)) }
            }
        }
        _ = Self.closeSocket(fd)
        lock.withLock {
            continuation?.yield(.closed(nil))
            continuation?.finish()
            continuation = nil
        }
    }

    // MARK: Sockets

    private static func connectSocket(host: String, port: UInt16) -> Int32 {
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { return -1 }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
            _ = closeSocket(fd)
            return -1
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            _ = closeSocket(fd)
            return -1
        }
        return fd
    }

    private static func closeSocket(_ fd: Int32) -> Int32 {
        #if canImport(Glibc)
        return Glibc.close(fd)
        #else
        return Darwin.close(fd)
        #endif
    }

    private static func read(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
        #if canImport(Glibc)
        return Glibc.read(fd, buffer, count)
        #else
        return Darwin.read(fd, buffer, count)
        #endif
    }

    private static func write(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Glibc)
        return Glibc.write(fd, buffer, count)
        #else
        return Darwin.write(fd, buffer, count)
        #endif
    }
}

/// Takes telnet commands out of the received bytes; `IAC IAC` is a 0xFF byte.
struct TelnetFilter {
    private var state = 0  // 0 data, 1 after IAC, 2 option byte follows

    mutating func filter(_ bytes: ArraySlice<UInt8>) -> Data {
        var out = Data()
        for byte in bytes {
            switch state {
            case 1:
                if byte == 0xFF { out.append(0xFF); state = 0 } else { state = byte >= 251 ? 2 : 0 }
            case 2:
                state = 0
            default:
                if byte == 0xFF { state = 1 } else { out.append(byte) }
            }
        }
        return out
    }
}

/// Against the OpenBCM test mailbox on 127.0.0.1:4719 (login `DB1ABC`
/// without password); skipped when nothing listens there.
final class LiveTerminalTests: XCTestCase {
    static let port: UInt16 = 4719

    func makeClient() throws -> TerminalClient {
        guard TelnetStream.isOpen(port: Self.port) else {
            throw XCTSkip("no mailbox on 127.0.0.1:\(Self.port)")
        }
        let configuration = TerminalConfiguration(loginCallsign: "DB1ABC", promptSettle: 0.2,
                                                  loginTimeout: 20, responseTimeout: 20, telnetLineEnds: true)
        let session = TerminalSession(configuration: configuration) { TelnetStream(port: Self.port) }
        return TerminalClient(callsign: "DB1ABC", session: session)
    }

    func testLiveMailbox() async throws {
        let client = try makeClient()
        let mails = try await client.mailbox()
        XCTAssertFalse(mails.isEmpty)
        XCTAssertTrue(mails.allSatisfy { $0.to == "DB1ABC" })

        let boards = try await client.boards()
        XCTAssertTrue(boards.contains { $0.name == "AMSAT" })
        let check = try await client.check()
        XCTAssertFalse(check.isEmpty)
        let amsat = try await client.list(board: "AMSAT", newest: 50)
        XCTAssertFalse(amsat.isEmpty)
        let first = try await client.read(amsat[0].ref)
        XCTAssertEqual(first.ref, amsat[0].ref)
        XCTAssertFalse(first.subject.isEmpty)

        // The binary part of WXCAM 1, received with AutoBIN.
        let webcam = try await client.read(MessageRef(board: "WXCAM", number: 1))
        let file = try XCTUnwrap(webcam.files.first)
        XCTAssertEqual(file.name, "webcam.jpg")
        let data = try await client.download(file)
        XCTAssertEqual(data.prefix(2), Data([0xFF, 0xD8]), "a JPEG")
        if let original = try? fixtureData("webcam", "jpg") {
            XCTAssertEqual(data, original)
        }
        // The text after it is fine again.
        let again = try await client.read(amsat[0].ref)
        XCTAssertEqual(again.body, first.body)

        // Send to the own mailbox and erase it again.
        let subject = "App-Test \(Int(Date().timeIntervalSince1970) % 100_000)"
        let sent = try await client.send(OutgoingMessage(to: "DB1ABC", subject: subject, text: "Zeile 1\nZeile 2"))
        XCTAssertEqual(sent.outcome, .stored, sent.text)
        let number = try XCTUnwrap(sent.number)
        let stored = try await client.read(MessageRef(board: "DB1ABC", number: number))
        XCTAssertEqual(stored.subject, subject)
        XCTAssertEqual(stored.body, "Zeile 1\nZeile 2")
        let erased = try await client.erase(MessageRef(board: "DB1ABC", number: number))
        XCTAssertFalse(erased.isEmpty)
        let refused = try await client.send(OutgoingMessage(to: "...", subject: "x", text: "y"))
        XCTAssertEqual(refused.outcome, .refused)

        // Two at once wait for each other on the one link.
        async let a = client.list(board: "AMSAT", newest: 50)
        async let b = client.boards()
        let (listAgain, boardsAgain) = try await (a, b)
        XCTAssertEqual(listAgain.count, amsat.count)
        XCTAssertEqual(boardsAgain, boards)
        await client.disconnect()
        let connected = await client.session.isConnected
        XCTAssertFalse(connected)
    }
}
