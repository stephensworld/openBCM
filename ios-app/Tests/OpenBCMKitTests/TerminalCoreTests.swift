// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import OpenBCMKit

/// Raw bytes of a fixture: terminal transcripts (`term-*.txt`, captured over
/// telnet from an unchanged OpenBCM 1.13, the bytes after the command up to
/// and including the next prompt) and other files.
func fixtureData(_ name: String, _ ext: String = "txt") throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

/// A telnet transcript as the mailbox sends it over AX.25: lines end with
/// CR alone.
func ax25Style(_ data: Data) -> Data {
    var out = Data()
    var previousCR = false
    for byte in data {
        if byte == 0x0A, previousCR { previousCR = false; continue }
        previousCR = byte == 0x0D
        out.append(byte == 0x0A ? 0x0D : byte)
    }
    return out
}

/// Telnet doubles 0xFF (IAC) in data.
func telnetDecoded(_ data: Data) -> Data {
    var out = Data()
    var lastIAC = false
    for byte in data {
        if byte == 0xFF, lastIAC { lastIAC = false; continue }
        lastIAC = byte == 0xFF
        out.append(byte)
    }
    return out
}

/// Drives a ``TerminalCore`` with a clock of its own.
struct CoreDriver {
    var core: TerminalCore
    var now = Date(timeIntervalSince1970: 1_000_000)
    var sent = Data()
    var results: [TerminalCore.Effect] = []

    init(_ configuration: TerminalConfiguration = TerminalConfiguration()) {
        core = TerminalCore(configuration: configuration)
    }

    mutating func record(_ effects: [TerminalCore.Effect]) {
        for effect in effects {
            if case let .send(data) = effect { sent.append(data) } else { results.append(effect) }
        }
    }

    mutating func up() { record(core.handle(.linkUp(now: now))) }

    mutating func feed(_ data: Data, chunk: Int = .max) {
        var index = data.startIndex
        while index < data.endIndex {
            let end = data.index(index, offsetBy: min(chunk, data.endIndex - index))
            record(core.handle(.received(Data(data[index..<end]), now: now)))
            index = end
        }
    }

    mutating func wait(_ seconds: TimeInterval) {
        now += seconds
        record(core.handle(.tick(now: now)))
    }

    mutating func start(_ request: TerminalRequest) { record(core.handle(.start(request, now: now))) }

    /// Takes what was sent so far.
    mutating func takeSent() -> String {
        defer { sent = Data() }
        return String(decoding: sent, as: UTF8.self)
    }

    mutating func takeResults() -> [TerminalCore.Effect] {
        defer { results = [] }
        return results
    }

    /// Logs in with the greeting of the test mailbox.
    mutating func login(ax25: Bool) throws {
        up()
        var greeting = try fixtureData("term-login")
        if ax25 {
            // No `login:` over AX.25: the greeting starts after it.
            let text = String(decoding: greeting, as: UTF8.self)
            let start = try XCTUnwrap(text.range(of: "login: "))
            greeting = ax25Style(Data(text[start.upperBound...].utf8))
        }
        feed(greeting, chunk: ax25 ? 40 : .max)
        wait(1)
        _ = takeSent()
        guard case .ready = takeResults().first else { return XCTFail("not logged in") }
    }

    /// Runs a command against a transcript; returns the reply.
    mutating func run(_ command: String, transcript: Data, binary: Bool = false, chunk: Int = .max) throws -> TerminalReply {
        start(.command(command, binary: binary))
        XCTAssertEqual(takeSent(), command + "\r")
        feed(transcript, chunk: chunk)
        wait(1)
        let results = takeResults()
        guard case let .finished(reply) = results.last else {
            XCTFail("no reply: \(results)")
            return TerminalReply(text: Data())
        }
        return reply
    }
}

final class TerminalCoreTests: XCTestCase {

    func testTelnetLogin() throws {
        var d = CoreDriver(TerminalConfiguration(loginCallsign: "DB1ABC", telnetLineEnds: true))
        d.up()
        let greeting = try fixtureData("term-login")
        let text = String(decoding: greeting, as: UTF8.self)
        let cut = try XCTUnwrap(text.range(of: "login: ")).upperBound
        d.feed(Data(text[..<cut].utf8))
        XCTAssertEqual(d.takeSent(), "DB1ABC\r")
        XCTAssertFalse(d.core.isReady)
        d.feed(Data(text[cut...].utf8))
        d.wait(0.1)
        XCTAssertTrue(d.takeResults().isEmpty, "the prompt settles first")
        d.wait(0.5)
        guard case let .ready(greetingText) = d.takeResults().first else { return XCTFail("not ready") }
        XCTAssertTrue(d.core.isReady)
        XCTAssertEqual(d.core.menuLine, "Help Dir Read Erase Check REPly Send Alter Quit")
        let page = PageText(terminal: greetingText)
        XCTAssertEqual(Parsers.mailbox(page, owner: "DB1ABC").count, 4)
    }

    /// The same transcripts, once as telnet sends them and once as over
    /// AX.25 (CR line ends, small frames).
    func testCommandsBothWays() throws {
        for ax25 in [false, true] {
            var d = CoreDriver(TerminalConfiguration(telnetLineEnds: !ax25))
            try d.login(ax25: ax25)
            let chunk = ax25 ? 37 : .max
            func transcript(_ name: String) throws -> Data {
                let data = try fixtureData(name)
                return ax25 ? ax25Style(data) : data
            }

            let boards = Parsers.boards(PageText(terminal: try d.run("DIR BOARDS", transcript: transcript("term-dir-boards"), chunk: chunk).text))
            XCTAssertEqual(boards, [
                BoardGroup(name: "AMSAT", boards: []),
                BoardGroup(name: "DX", boards: ["DXNEWS"]),
                BoardGroup(name: "INFO", boards: ["BBS"]),
                BoardGroup(name: "TMP", boards: ["TEST", "WXCAM"]),
            ])

            let check = Parsers.check(PageText(terminal: try d.run("CHECK", transcript: transcript("term-check"), chunk: chunk).text))
            XCTAssertEqual(check.count, 6)
            XCTAssertEqual(check.first?.ref, MessageRef(board: "WXCAM", number: 1))
            XCTAssertEqual(check.first?.subject, "(BIN) Webcam Test")
            XCTAssertEqual(check.first?.hasAttachment, true)
            XCTAssertEqual(check.last?.ref, MessageRef(board: "TEST", number: 1))

            let amsat = Parsers.boardDirectory(PageText(terminal: try d.run("DIR AMSAT -100", transcript: transcript("term-dir-amsat"), chunk: chunk).text))
            XCTAssertEqual(amsat.map(\.ref), [MessageRef(board: "AMSAT", number: 1), MessageRef(board: "AMSAT", number: 2)])
            XCTAssertEqual(amsat.last?.subject, "SO-50 Bahn")

            let mails = Parsers.mailbox(PageText(terminal: try d.run("DIR DB1ABC", transcript: transcript("term-dir-mailbox"), chunk: chunk).text), owner: "DB1ABC")
            XCTAssertEqual(mails.count, 4)
            XCTAssertEqual(mails[1].from, "DL1XYZ")
            XCTAssertEqual(mails[1].ref, MessageRef(board: "DB1ABC", number: 2))
            XCTAssertEqual(mails[1].isRead, true)

            let empty = try d.run("DIR TMP -100", transcript: transcript("term-dir-empty"), chunk: chunk)
            XCTAssertEqual(Parsers.boardDirectory(PageText(terminal: empty.text)), [])
            XCTAssertEqual(PageText(terminal: empty.text).text.trimmingCharacters(in: .whitespacesAndNewlines),
                           "No messages found for TMP.", "menu line and prompt are gone")

            let ref = MessageRef(board: "AMSAT", number: 1)
            let read = try d.run("READ -X AMSAT 1", transcript: transcript("term-read-amsat"), chunk: chunk)
            let message = try XCTUnwrap(Parsers.message(PageText(terminal: read.text), ref: ref))
            XCTAssertEqual(message.from, "DB1ABC")
            XCTAssertEqual(message.subject, "ISS Ueberflug heute")
            XCTAssertEqual(message.bid, "5S0DB0TST008")
            XCTAssertEqual(message.senderName, "Max")
            XCTAssertEqual(message.lifetime, 60)
            XCTAssertEqual(message.body, "ISS ueberfliegt DL um 21:40.")
            XCTAssertEqual(message.files, [])

            let wx = MessageRef(board: "WXCAM", number: 1)
            let wxRead = try d.run("READ -X WXCAM 1", transcript: transcript("term-read-x-wxcam"), chunk: chunk)
            let wxMessage = try XCTUnwrap(Parsers.message(PageText(terminal: wxRead.text), ref: wx))
            XCTAssertEqual(wxMessage.files, [Attachment(name: "webcam.jpg", path: "autobin:WXCAM/1/webcam.jpg",
                                                        kind: .image, sizeKB: 1)])
            XCTAssertEqual(wxMessage.body, "")
            XCTAssertEqual(Parsers.autoBINRef("autobin:WXCAM/1/webcam.jpg"), wx)

            let latin = try d.run("READ -X DB1ABC 4", transcript: transcript("term-read-latin1"), chunk: chunk)
            XCTAssertEqual(Parsers.message(PageText(terminal: latin.text), ref: MessageRef(board: "DB1ABC", number: 4))?.body,
                           "Grüße aus München äöü")
            let dos = try d.run("READ -X DB1ABC 3", transcript: transcript("term-read-cp437"), chunk: chunk)
            XCTAssertEqual(Parsers.message(PageText(terminal: dos.text), ref: MessageRef(board: "DB1ABC", number: 3))?.body,
                           "Grüße aus München, schöne Grüße äöü")

            let erase = try d.run("ERASE TEST 99", transcript: transcript("term-erase-missing"), chunk: chunk)
            XCTAssertEqual(PageText(terminal: erase.text).text.trimmingCharacters(in: .whitespacesAndNewlines),
                           "No such message found.")
        }
    }

    func testPagePromptIsAnsweredWithoutChangingLines() throws {
        var d = CoreDriver()
        try d.login(ax25: true)
        d.start(.command("DIR AMSAT", binary: false))
        _ = d.takeSent()
        d.feed(Data("\rline 1\rline 2\r+?>".utf8))
        XCTAssertEqual(d.takeSent(), "C\r")
        d.wait(10)
        XCTAssertTrue(d.takeResults().isEmpty, "the page prompt is no end")
        d.feed(Data("line 3\r(AMSAT)-->".utf8))
        d.wait(1)
        guard case let .finished(reply) = d.takeResults().last else { return XCTFail("no reply") }
        XCTAssertEqual(PageText(terminal: reply.text).lines.map(\.text), ["line 1", "line 2", "line 3", ""])
    }

    func testListLineSplitAfterArrowIsNoPrompt() throws {
        var d = CoreDriver()
        try d.login(ax25: true)
        XCTAssertTrue(d.core.hasStandardPrompt)
        d.start(.command("DIR AMSAT -100", binary: false))
        _ = d.takeSent()
        // A frame ends right after the `>`, the next one is late.
        d.feed(Data("\r   1  DB1ABC >".utf8))
        d.wait(30)
        XCTAssertTrue(d.takeResults().isEmpty)
        d.feed(Data(" AMSAT    05.12.26    1 #60  @DL     ISS\r(AMSAT)-->".utf8))
        d.wait(1)
        guard case let .finished(reply) = d.takeResults().last else { return XCTFail("no reply") }
        XCTAssertEqual(Parsers.boardDirectory(PageText(terminal: reply.text)).count, 1)
    }

    func testPasswordChallenge() throws {
        var d = CoreDriver(TerminalConfiguration(password: "geheim7"))
        d.up()
        d.feed(Data("\rDB0TST>  3 1 4 5 2\r".utf8))
        XCTAssertEqual(d.takeSent(), "hgeie\r")
        d.feed(Data("\rOpenBCM V1.13\r(DB1ABC)-->".utf8))
        d.wait(1)
        guard case .ready = d.takeResults().first else { return XCTFail("not ready") }

        var without = CoreDriver()
        without.up()
        without.feed(Data("\rDB0TST>  3 1 4 5 2\r".utf8))
        XCTAssertEqual(without.takeResults(), [.failed(.unauthorized)])
        XCTAssertFalse(without.core.isUp)
    }

    func testOwnPromptNeedsQuiet() throws {
        var d = CoreDriver()
        d.up()
        d.feed(Data("\rOpenBCM\rDB0TST>".utf8))
        d.wait(1)
        XCTAssertTrue(d.takeResults().isEmpty)
        d.wait(5)
        guard case .ready = d.takeResults().first else { return XCTFail("not ready") }
    }

    func testSendStored() throws {
        var d = CoreDriver(TerminalConfiguration(telnetLineEnds: true))
        try d.login(ax25: false)
        d.start(.send(to: "DB1ABC", subject: "Fixture", text: "Zeile 1", lifetime: nil))
        XCTAssertEqual(d.takeSent(), "SEND DB1ABC\r")
        let parts = String(decoding: try fixtureData("term-send-stored"), as: UTF8.self)
            .components(separatedBy: "<<SUBJECT+TEXT>>")
        d.feed(Data(parts[0].utf8))
        d.wait(1)
        XCTAssertEqual(d.takeSent(), "Fixture\rZeile 1\rNNNN\r")
        d.feed(Data(parts[1].utf8))
        d.wait(1)
        guard case let .finished(reply) = d.takeResults().last else { return XCTFail("no reply") }
        XCTAssertFalse(reply.sendRefused)
        let result = Parsers.sendResult(PageText(terminal: reply.text))
        XCTAssertEqual(result.outcome, .stored)
        XCTAssertEqual(result.number, 6)
        XCTAssertFalse(result.text.contains("Help Dir"))
    }

    func testSendWithLifetimeAndSafeText() throws {
        var d = CoreDriver()
        try d.login(ax25: true)
        d.start(.send(to: "TEST @ ALL", subject: "Betreff\r\nzwei", text: "a\nNNNN\nb", lifetime: 7))
        XCTAssertEqual(d.takeSent(), "SEND TEST @ ALL #7\r")
        d.feed(Data("\rSubject >".utf8))
        d.wait(1)
        XCTAssertEqual(d.takeSent(), "Betreff  zwei\ra\r NNNN\rb\rNNNN\r")
    }

    func testSendRefusedBeforeSubject() throws {
        var d = CoreDriver(TerminalConfiguration(telnetLineEnds: true))
        try d.login(ax25: false)
        d.start(.send(to: "...", subject: "x", text: "y", lifetime: nil))
        _ = d.takeSent()
        d.feed(try fixtureData("term-send-refused"))
        d.wait(1)
        XCTAssertEqual(d.takeSent(), "", "no subject, no text")
        guard case let .finished(reply) = d.takeResults().last else { return XCTFail("no reply") }
        XCTAssertTrue(reply.sendRefused)
        XCTAssertEqual(PageText(terminal: reply.text).text.trimmingCharacters(in: .whitespacesAndNewlines),
                       "No, board not wanted")
    }

    func testSendRefusedAtOwnPromptSendsNoText() throws {
        // A mailbox with a prompt of its own (not ending in the suffix).
        var d = CoreDriver()
        d.up()
        d.feed(Data("\rOpenBCM\rDB0TST (12:01)>".utf8))
        d.wait(10)
        guard case .ready = d.takeResults().first else { return XCTFail("not ready") }
        _ = d.takeSent()
        d.start(.send(to: "XX", subject: "x", text: "e 1", lifetime: nil))
        _ = d.takeSent()
        d.feed(Data("\rInvalid address\rDB0TST (12:02)>".utf8))
        d.wait(10)
        XCTAssertEqual(d.takeSent(), "", "no subject, no text at the prompt")
        guard case let .finished(reply) = d.takeResults().last else { return XCTFail("no reply") }
        XCTAssertTrue(reply.sendRefused)
    }

    func testLinkLostWhileSendingIsUnclear() throws {
        var d = CoreDriver()
        try d.login(ax25: true)
        d.start(.send(to: "DL1XYZ", subject: "s", text: "t", lifetime: nil))
        d.feed(Data("\rSubject >".utf8))
        d.wait(1)
        _ = d.takeSent()
        let lost = d.core.handle(.linkDown(nil))
        d.record(lost)
        guard case let .failed(.link(code, _)) = d.takeResults().last else { return XCTFail("no failure") }
        XCTAssertEqual(code, -1005, "connection lost: may be stored")

        var early = CoreDriver()
        try early.login(ax25: true)
        early.start(.send(to: "DL1XYZ", subject: "s", text: "t", lifetime: nil))
        let gone = early.core.handle(.linkDown(nil))
        early.record(gone)
        guard case let .failed(.link(earlyCode, _)) = early.takeResults().last else { return XCTFail("no failure") }
        XCTAssertEqual(earlyCode, -1004, "nothing went out: can be sent again")
    }

    func testTimeout() throws {
        var d = CoreDriver()
        try d.login(ax25: true)
        d.start(.command("CHECK", binary: false))
        d.wait(60)
        XCTAssertTrue(d.takeResults().isEmpty)
        d.wait(31)
        guard case let .failed(.link(code, _)) = d.takeResults().last else { return XCTFail("no timeout") }
        XCTAssertEqual(code, -1001)
        XCTAssertFalse(d.core.isUp)
    }

    func testAutoBINOverTelnet() throws {
        var d = CoreDriver(TerminalConfiguration(telnetLineEnds: true))
        try d.login(ax25: false)
        let transcript = telnetDecoded(try fixtureData("term-read-wxcam", "bin"))
        let text = String(decoding: transcript, as: UTF8.self)
        XCTAssertTrue(text.contains("#BIN#677#|16535#webcam.jpg"))
        let reply = try d.run("READ WXCAM 1", transcript: transcript, binary: true, chunk: 100)
        let file = try XCTUnwrap(reply.file)
        XCTAssertEqual(file.name, "webcam.jpg")
        XCTAssertEqual(file.data, try fixtureData("webcam", "jpg"))
        XCTAssertEqual(file.result?.isVerified, true)
        XCTAssertEqual(file.result?.trailerCRC, 16535)
        let page = PageText(terminal: reply.text)
        XCTAssertTrue(page.text.contains("Subj: Webcam Test"))
        XCTAssertTrue(page.text.contains("BIN-TX OK"))
        XCTAssertFalse(page.text.contains("Help Dir"))
    }

    func testAutoBINOverAX25() throws {
        var d = CoreDriver()
        try d.login(ax25: true)
        let jpg = try fixtureData("webcam", "jpg")
        d.start(.command("READ WXCAM 1", binary: true))
        XCTAssertEqual(d.takeSent(), "READ WXCAM 1\r")
        d.feed(Data("\rDB1ABC > WXCAM    05.12.26 22:25z 0 Lines 677 Bytes #999 (0) @ FFL\rSubj: Webcam Test\r\r#BIN#677#|16535#webcam.jpg\r".utf8))
        XCTAssertEqual(d.takeSent(), "#OK#\r", "the mailbox waits for this")
        var rest = jpg
        rest.append(Data("\rBIN-TX OK 16535/4097h\r\rHelp Dir Read Erase Check REPly Send Alter Quit\r(TMP/WXCAM)-->".utf8))
        d.feed(rest, chunk: 64)
        d.wait(1)
        guard case let .finished(reply) = d.takeResults().last else { return XCTFail("no reply") }
        XCTAssertEqual(reply.file?.data, jpg)
        XCTAssertEqual(reply.file?.isComplete, true)
        XCTAssertEqual(reply.file?.result?.isVerified, true)
    }

    func testBinaryNotAskedForIsRefused() throws {
        var d = CoreDriver()
        try d.login(ax25: true)
        d.start(.command("READ WXCAM 1", binary: false))
        _ = d.takeSent()
        d.feed(Data("\rSubj: Webcam Test\r\r#BIN#677#|16535#webcam.jpg\r".utf8))
        XCTAssertEqual(d.takeSent(), "#NO#\r")
        d.feed(Data("\rBIN-TX aborted\r(TMP/WXCAM)-->".utf8))
        d.wait(1)
        guard case let .finished(reply) = d.takeResults().last else { return XCTFail("no reply") }
        XCTAssertNil(reply.file)
        XCTAssertTrue(PageText(terminal: reply.text).text.contains("BIN-TX aborted"))
    }

    func testTerminalTextKeepsAngleBrackets() {
        let page = PageText(terminal: Data("a <b> &amp; c\r\rd".utf8))
        XCTAssertEqual(page.lines.map(\.text), ["a <b> &amp; c", "", "d"])
    }
}

final class SysopTests: XCTestCase {
    func testDigests() {
        XCTAssertEqual(MD5.hex(Array("".utf8)), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(MD5.hex(Array("abc".utf8)), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(MD2.hex(Array("".utf8)), "8350e5a3e24c153df2275c9f80692773")
        XCTAssertEqual(MD2.hex(Array("abc".utf8)), "da853b0d3f88d99b30283a69e6ded6bb")
    }

    func testAnswers() {
        XCTAssertEqual(SysopMethod.baycom.answer(to: "DB0TST> 3 1 5 2 4", password: "abcde"), "caebd")
        XCTAssertEqual(SysopMethod.md5.answer(to: "DB0TST> [1234567890]", password: "geheim"),
                       MD5.hex(Array("1234567890geheim".utf8)))
        XCTAssertNil(SysopMethod.md5.answer(to: "DB0TST> 3 1 5 2 4", password: "x"))
    }

    func testSysopDialog() {
        var core = TerminalCore(configuration: TerminalConfiguration(promptSettle: 0))
        let t0 = Date()
        _ = core.handle(.linkUp(now: t0))
        _ = core.handle(.received(Data("Hallo\r(DB1ABC)-->".utf8), now: t0))
        XCTAssertTrue(core.isReady)
        var out = core.handle(.start(.sysop(.baycom, password: "abcde"), now: t0))
        XCTAssertEqual(out, [.send(Data("SYSOP\r".utf8))])
        out = core.handle(.received(Data("DB0TST> 2 2 4 1 5\r".utf8), now: t0))
        XCTAssertEqual(out, [.send(Data("bbdae\r".utf8))])
        out = core.handle(.received(Data("(DB1ABC)-->".utf8), now: t0))
        XCTAssertTrue(core.isReady)
        XCTAssertEqual(out.count, 1)
    }

    func testPsSysopMark() {
        let ps = """
        Task Event Kdeb  CPUt Create Input Name      Command
           3 246    000  0.1s    5h        logind
        s 10 235    101  3.5s   66m    0s  DL4STE   *ps
        """
        XCTAssertTrue(TerminalClient.isSysop(in: ps, callsign: "DL4STE"))
        XCTAssertFalse(TerminalClient.isSysop(in: ps.replacingOccurrences(of: "s 10", with: "  10"), callsign: "DL4STE"))
        // PS over HTTP (asysop.bcm), name with slash
        let web = "Task  CPUt Create Input Name      Command\ns  2  0.0s     0s    0s /DB1ABC   PS\n"
        XCTAssertTrue(TerminalClient.isSysop(in: web, callsign: "DB1ABC"))
        XCTAssertFalse(TerminalClient.isSysop(in: web, callsign: "DL4STE"))
    }
}
