// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import OpenBCMKit

/// The test mailbox's answers, from the captured transcripts, as it sends
/// them over AX.25 (CR line ends).
final class ScriptedMailbox: @unchecked Sendable {
    static let fastConfiguration = TerminalConfiguration(promptSettle: 0.05, quietPrompt: 1,
                                                         loginTimeout: 30, responseTimeout: 30)
    let greeting: Data
    private let answers: [String: Data]
    private let lock = NSLock()
    private var log: [String] = []

    init() throws {
        let login = String(decoding: try fixtureData("term-login"), as: UTF8.self)
        let start = try XCTUnwrap(login.range(of: "login: "))
        greeting = ax25Style(Data(login[start.upperBound...].utf8))
        func t(_ name: String) throws -> Data { ax25Style(try fixtureData(name)) }
        let stored = String(decoding: try fixtureData("term-send-stored"), as: UTF8.self)
            .components(separatedBy: "<<SUBJECT+TEXT>>")
        let wxcam = telnetDecoded(try fixtureData("term-read-wxcam", "bin"))
        let header = try XCTUnwrap(wxcam.range(of: Data("webcam.jpg\r\n".utf8)))
        answers = [
            "DIR BOARDS": try t("term-dir-boards"),
            "CHECK -300": try t("term-check"),
            "DIR AMSAT -40": try t("term-dir-amsat"),
            "DIR DL4STE": try t("term-dir-mailbox"),
            "READ -X AMSAT 1": try t("term-read-amsat"),
            "READ -X WXCAM 1": try t("term-read-x-wxcam"),
            "READ WXCAM 1": ax25Style(Data(wxcam[..<header.upperBound])),
            "#OK#": Data(wxcam[header.upperBound...]).replacingCRLF(),
            "SEND DB1ABC": ax25Style(Data(stored[0].utf8)),
            "NNNN": ax25Style(Data(stored[1].utf8)),
            "ERASE DB1ABC 6": Data("\rMessage will be erased.\rHelp Dir Read Erase Check REPly Send Alter Quit\r(DB1ABC)-->".utf8),
        ]
    }

    /// The commands received, in order.
    var received: [String] { lock.withLock { log } }

    func answer(_ line: String) -> Data? {
        lock.withLock { log.append(line) }
        if let answer = answers[line] { return answer }
        if line.hasPrefix("SEND") || line.hasPrefix("READ") || line.hasPrefix("DIR") || line.hasPrefix("ERASE")
            || line == "CHECK -300" {
            return Data("\rUnknown\rHelp Dir Read Erase Check REPly Send Alter Quit\r(DB1ABC)-->".utf8)
        }
        return nil  // subject and text lines
    }
}

extension Data {
    /// The binary data stays, only the text after it gets CR line ends:
    /// `\r\nBIN-TX ...` → `\rBIN-TX ...`.
    func replacingCRLF() -> Data {
        guard let trailer = range(of: Data("\r\nBIN-TX".utf8), options: .backwards) else { return self }
        return Data(self[..<trailer.lowerBound]) + ax25Style(Data(self[trailer.lowerBound...]))
    }
}

/// A byte stream to a ``ScriptedMailbox``, without AX.25.
final class ScriptedStream: ByteStream, @unchecked Sendable {
    let mailbox: ScriptedMailbox
    private let lock = NSLock()
    private var continuation: AsyncStream<ByteStreamEvent>.Continuation?
    private var buffer = Data()
    private(set) var opens = 0
    private(set) var closes = 0

    init(mailbox: ScriptedMailbox) {
        self.mailbox = mailbox
    }

    func open() async throws -> AsyncStream<ByteStreamEvent> {
        let (stream, continuation) = AsyncStream<ByteStreamEvent>.makeStream()
        lock.withLock {
            opens += 1
            self.continuation = continuation
        }
        continuation.yield(.data(mailbox.greeting))
        return stream
    }

    func send(_ data: Data) {
        lock.withLock {
            buffer.append(data)
            while let end = buffer.firstIndex(of: 0x0D) {
                let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
                buffer = Data(buffer[(end + 1)...])
                if let answer = mailbox.answer(line) {
                    // In pieces, as frames would bring it.
                    var index = answer.startIndex
                    while index < answer.endIndex {
                        let next = answer.index(index, offsetBy: min(200, answer.endIndex - index))
                        continuation?.yield(.data(Data(answer[index..<next])))
                        index = next
                    }
                }
            }
        }
    }

    func close() async {
        lock.withLock {
            closes += 1
            continuation?.yield(.closed(nil))
            continuation?.finish()
            continuation = nil
        }
    }

    /// The mailbox ends the link by itself.
    func dropLink() {
        lock.withLock {
            continuation?.yield(.closed(.connectionLost("weg")))
            continuation?.finish()
            continuation = nil
        }
    }
}

/// Counts the streams a session makes.
final class StreamFactory: @unchecked Sendable {
    let mailbox: ScriptedMailbox
    private let lock = NSLock()
    private(set) var streams: [ScriptedStream] = []

    init() throws {
        mailbox = try ScriptedMailbox()
    }

    func make() -> ByteStream {
        let stream = ScriptedStream(mailbox: mailbox)
        lock.withLock { streams.append(stream) }
        return stream
    }

    var count: Int { lock.withLock { streams.count } }
    var last: ScriptedStream? { lock.withLock { streams.last } }
}

final class TerminalSessionTests: XCTestCase {

    func makeClient(idle: TimeInterval = 120) throws -> (TerminalClient, StreamFactory) {
        let factory = try StreamFactory()
        let session = TerminalSession(configuration: ScriptedMailbox.fastConfiguration, idleTimeout: idle,
                                      tickInterval: 0.02) { factory.make() }
        return (TerminalClient(callsign: "dl4ste", session: session), factory)
    }

    func testClientOperations() async throws {
        let (client, factory) = try makeClient()
        let count = try await client.verifyLogin()
        XCTAssertEqual(count, 4)
        let boards = try await client.boards()
        XCTAssertEqual(boards.count, 4)
        let check = try await client.check()
        XCTAssertEqual(check.count, 6)
        let list = try await client.list(board: "amsat", newest: 100)
        XCTAssertEqual(list.count, 2)
        let mails = try await client.mailbox()
        XCTAssertEqual(mails.first?.to, "DL4STE")
        let message = try await client.read(MessageRef(board: "AMSAT", number: 1))
        XCTAssertEqual(message.body, "ISS ueberfliegt DL um 21:40.")
        let wx = try await client.read(MessageRef(board: "WXCAM", number: 1))
        let data = try await client.download(try XCTUnwrap(wx.files.first))
        XCTAssertEqual(data, try fixtureData("webcam", "jpg"))
        let sent = try await client.send(OutgoingMessage(to: "DB1ABC", subject: "Fixture", text: "Zeile 1"))
        XCTAssertEqual(sent.outcome, .stored)
        XCTAssertEqual(sent.number, 6)
        let erased = try await client.erase(MessageRef(board: "DB1ABC", number: 6))
        XCTAssertEqual(erased, "Message will be erased.")
        let refused = try await client.send(OutgoingMessage(to: "...", subject: "x", text: "y"))
        XCTAssertEqual(refused.outcome, .refused)
        XCTAssertEqual(refused.text, "Unknown")
        // One link for all of it.
        XCTAssertEqual(factory.count, 1)
        XCTAssertEqual(factory.mailbox.received.filter { $0 == "#OK#" }.count, 1)
        do {
            _ = try await client.list(board: "AMSAT; ERASE", newest: 10)
            XCTFail("expected an error")
        } catch let error as BoxError {
            XCTAssertEqual(error, .invalidName("AMSAT; ERASE"))
        }
    }

    func testRequestsRunOneAfterAnother() async throws {
        let (client, factory) = try makeClient()
        async let boards = client.boards()
        async let check = client.check()
        async let amsat = client.list(board: "AMSAT", newest: 100)
        let (b, c, a) = try await (boards, check, amsat)
        XCTAssertEqual(b.count, 4)
        XCTAssertEqual(c.count, 6)
        XCTAssertEqual(a.count, 2)
        XCTAssertEqual(Set(factory.mailbox.received), ["DIR BOARDS", "CHECK -300", "DIR AMSAT -40"])
        XCTAssertEqual(factory.count, 1)
    }

    func testIdleLinkIsClosedAndOpenedAgain() async throws {
        let (client, factory) = try makeClient(idle: 0.2)
        _ = try await client.boards()
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(factory.last?.closes, 1)
        let connected = await client.session.isConnected
        XCTAssertFalse(connected)
        _ = try await client.check()
        XCTAssertEqual(factory.count, 2)
    }

    func testLinkDroppedByMailboxReconnects() async throws {
        let (client, factory) = try makeClient()
        _ = try await client.boards()
        factory.last?.dropLink()
        try await Task.sleep(nanoseconds: 100_000_000)
        _ = try await client.check()
        XCTAssertEqual(factory.count, 2)
    }

    func testDisconnect() async throws {
        let (client, factory) = try makeClient()
        _ = try await client.boards()
        await client.disconnect()
        XCTAssertEqual(factory.last?.closes, 1)
        _ = try await client.boards()
        XCTAssertEqual(factory.count, 2)
    }

    func testAXUDPSettings() throws {
        let settings = AXUDPSettings(host: "44.1.2.3", ownCallsign: "dl4ste-7", mailboxCallsign: "db0ffl",
                                     digipeaters: AXUDPSettings.digipeaters(from: "db0abc, DB0XYZ-2"))
        XCTAssertEqual(settings.port, 10093)
        XCTAssertEqual(settings.loginCallsign, "DL4STE")
        let addresses = try settings.linkAddresses()
        XCTAssertEqual(addresses.local.description, "DL4STE-7")
        XCTAssertEqual(addresses.remote.description, "DB0FFL")
        XCTAssertEqual(addresses.path.map(\.description), ["DB0ABC", "DB0XYZ-2"])
        XCTAssertThrowsError(try AXUDPSettings(host: "x", ownCallsign: "DL4STEXX", mailboxCallsign: "DB0FFL").linkAddresses())
        XCTAssertThrowsError(try TerminalClient.axudp(AXUDPSettings(host: "", ownCallsign: "DL4STE", mailboxCallsign: "DB0FFL")))
        let decoded = try JSONDecoder().decode(AXUDPSettings.self, from: Data(#"{"host":"h"}"#.utf8))
        XCTAssertEqual(decoded, AXUDPSettings(host: "h"))
    }
}
