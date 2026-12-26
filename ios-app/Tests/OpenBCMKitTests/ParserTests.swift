// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import OpenBCMKit

/// The fixtures are answers of real mailboxes: an unchanged OpenBCM 1.13
/// in English (`en-`) and German (`de-`), and DB0FFL with its plain text
/// view (`db0ffl-`).
func fixture(_ name: String) throws -> PageText {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "html", subdirectory: "Fixtures"))
    return PageText(data: try Data(contentsOf: url))
}

final class ParserTests: XCTestCase {

    func testBoards() throws {
        for name in ["en-boards", "de-boards"] {
            let groups = Parsers.boards(try fixture(name))
            XCTAssertEqual(groups, [
                BoardGroup(name: "AMSAT", boards: []),
                BoardGroup(name: "DX", boards: ["DXNEWS"]),
                BoardGroup(name: "INFO", boards: ["BBS"]),
            ], name)
        }
    }

    func testBoardsDB0FFL() throws {
        let html = Parsers.boards(try fixture("db0ffl-boards"))
        let term = Parsers.boards(PageText(terminal: try fixtureData("term-db0ffl-boards")))
        for groups in [html, term] {
            let vereine = try XCTUnwrap(groups.first { $0.name == "VEREINE" })
            XCTAssertTrue(vereine.boards.contains("FFL"))
            XCTAssertTrue(vereine.boards.contains("OEVSV"))
            XCTAssertEqual(groups.first { $0.name == "BUS" }?.boards.suffix(2), ["RTTY", "SSTV"])
            XCTAssertEqual(groups.map(\.name), ["AKTUELL", "BUS", "HUMOR", "INTERNET", "UKW", "VEREINE", "WETTER", "WP"])
        }
    }

    func testBoardsWebGroups() throws {
        XCTAssertEqual(Parsers.boards(try fixture("db0ffl-boards-web")), [
            BoardGroup(name: "HUMOR", boards: []),
            BoardGroup(name: "VEREINE", boards: ["AARA", "FCF", "FFL", "FFR"]),
            BoardGroup(name: "WP", boards: []),
        ])
    }

    func testEraseConfirmed() {
        XCTAssertTrue(Parsers.eraseConfirmed("Message will be erased."))
        XCTAssertTrue(Parsers.eraseConfirmed("Nachricht wird geloescht."))
        XCTAssertFalse(Parsers.eraseConfirmed("Permission denied."))
        XCTAssertFalse(Parsers.eraseConfirmed("Zugriff verweigert."))
        XCTAssertFalse(Parsers.eraseConfirmed("Keine Nachricht gefunden."))
    }

    func testBoardStats() throws {
        let stats = Parsers.boardStats(try fixture("db0ffl-boards-star"))
        XCTAssertEqual(stats.count, 7)
        XCTAssertEqual(stats["NEWS"], BoardStat(count: 3191, age: "10h"))
        XCTAssertEqual(stats["AUSSIE"], BoardStat(count: 0, age: ""))
        XCTAssertEqual(stats["DISTRIKT"], BoardStat(count: 1520, age: "59h"))
        XCTAssertEqual(stats["FFL"], BoardStat(count: 1, age: "14h"))
        XCTAssertEqual(stats["WXCAM"], BoardStat(count: 1, age: "31m"))
    }

    func testCheck() throws {
        for name in ["en-check", "de-check"] {
            let list = Parsers.check(try fixture(name))
            XCTAssertGreaterThanOrEqual(list.count, 4, name)
            let first = list[0]
            XCTAssertEqual(first.ref, MessageRef(board: "AMSAT", number: 2))
            XCTAssertEqual(first.from, "DL1XYZ")
            XCTAssertEqual(first.to, "AMSAT")
            XCTAssertEqual(first.at, "WW")
            XCTAssertEqual(first.size, "10")
            XCTAssertEqual(first.lifetime, 60)
            XCTAssertEqual(first.subject, "SO-50 Bahn")
            XCTAssertEqual(first.date, Parsers.date("05.12.26"))
        }
    }

    func testCheckDB0FFL() throws {
        let list = Parsers.check(try fixture("db0ffl-check"))
        XCTAssertEqual(list.count, 5)
        XCTAssertEqual(list[0].ref, MessageRef(board: "WXCAM", number: 1))
        XCTAssertEqual(list[0].size, "110k")
        XCTAssertEqual(list[0].lifetime, 1)
        XCTAssertTrue(list[0].hasAttachment)
        XCTAssertEqual(list[1].ref, MessageRef(board: "NEWS", number: 3176))
        XCTAssertEqual(list[1].from, "LU9DCE")
        XCTAssertEqual(list[1].subject, "DX NEWS 05-DEC")
        XCTAssertEqual(list[4].ref, MessageRef(board: "CHESS", number: 59))
    }

    func testBoardDirectory() throws {
        for name in ["en-dir-amsat", "de-dir-amsat"] {
            let list = Parsers.boardDirectory(try fixture(name))
            XCTAssertEqual(list.count, 2, name)
            XCTAssertEqual(list[0].ref, MessageRef(board: "AMSAT", number: 1))
            XCTAssertEqual(list[0].from, "DB1ABC")
            XCTAssertEqual(list[0].at, "DL")
            XCTAssertEqual(list[0].lines, 1)
            XCTAssertEqual(list[0].lifetime, 60)
            XCTAssertEqual(list[0].subject, "ISS Ueberflug heute")
        }
        XCTAssertEqual(Parsers.boardDirectory(try fixture("en-dir-empty")), [])
        XCTAssertEqual(Parsers.boardDirectory(try fixture("de-dir-empty")), [])
    }

    func testBoardDirectoryDB0FFL() throws {
        let list = Parsers.boardDirectory(try fixture("db0ffl-dir-pota"))
        XCTAssertEqual(list.count, 4)
        XCTAssertEqual(list[3].ref, MessageRef(board: "POTA", number: 4))
        XCTAssertEqual(list[3].from, "EA4RKC")
        XCTAssertEqual(list[3].lines, 31)
        XCTAssertEqual(list[3].lifetime, 59)
        XCTAssertEqual(list[3].subject, "POTA Worldwide Weekend Acti")
    }

    func testMailbox() throws {
        let list = Parsers.mailbox(try fixture("en-mailbox"), owner: "DB1ABC")
        XCTAssertEqual(list.count, 4)
        XCTAssertEqual(list[0].ref, MessageRef(board: "DB1ABC", number: 1))
        XCTAssertEqual(list[0].isRead, true)
        XCTAssertEqual(list[1].isRead, false)
        XCTAssertEqual(list[1].from, "DL1XYZ")
        XCTAssertEqual(list[1].time, "21:19")
        XCTAssertEqual(list[1].subject, "Antwort von XYZ")
        let de = Parsers.mailbox(try fixture("de-mailbox"), owner: "DL1XYZ")
        XCTAssertEqual(de.first?.subject, "Test aus App äö")
    }

    func testReadBulletin() throws {
        let ref = MessageRef(board: "DXNEWS", number: 1)
        let m = try XCTUnwrap(Parsers.message(try fixture("en-read-dxnews"), ref: ref))
        XCTAssertEqual(m.from, "DB1ABC")
        XCTAssertEqual(m.to, "DXNEWS")
        XCTAssertEqual(m.at, "EU")
        XCTAssertEqual(m.time, "21:28z")
        XCTAssertEqual(m.subject, "3Y0 aktiv")
        XCTAssertEqual(m.bid, "5S0DB0TST009")
        XCTAssertEqual(m.senderName, "Max")
        XCTAssertEqual(m.lines, 3)
        XCTAssertEqual(m.bytes, 66)
        XCTAssertEqual(m.lifetime, 30)
        XCTAssertEqual(m.body, "Bouvet QRV auf 20m CW.\n  Band   Mode   Zeit\n  20m    CW     1200z")
        XCTAssertTrue(m.prefersMonospace)
    }

    func testReadEscapesAndCharsets() throws {
        let test = try XCTUnwrap(Parsers.message(try fixture("en-read-latin1"), ref: MessageRef(board: "DB1ABC", number: 4)))
        XCTAssertEqual(test.body, "Grüße aus München äöü")
        let cp = try XCTUnwrap(Parsers.message(try fixture("en-read-cp437"), ref: MessageRef(board: "DB1ABC", number: 3)))
        XCTAssertEqual(cp.body, "Grüße aus München, schöne Grüße äöü")
        let utf = try XCTUnwrap(Parsers.message(try fixture("de-read-utf8"), ref: MessageRef(board: "DL1XYZ", number: 1)))
        XCTAssertEqual(utf.subject, "Test aus App äö")
        XCTAssertEqual(utf.body, "Zeile 1 mit Ümlaut\nZeile 2")
    }

    func testReadDB0FFL() throws {
        let m = try XCTUnwrap(Parsers.message(try fixture("db0ffl-read-pota"), ref: MessageRef(board: "POTA", number: 1)))
        XCTAssertEqual(m.from, "EA4RKC")
        XCTAssertEqual(m.time, "09:33l")
        XCTAssertEqual(m.bid, "70_EA4RKC")
        XCTAssertEqual(m.subject, "POTA Worldwide Weekend Activations (22 Nov 2026) - EA4RKC")
        let path = try XCTUnwrap(m.headers.first { $0.name == "Path" })
        XCTAssertTrue(path.value.hasPrefix("DB0FFL<OE2XZR<"))
        XCTAssertTrue(path.value.hasSuffix("F1OYP<EA4RKC"))
        XCTAssertTrue(m.body.hasPrefix("===="))
        XCTAssertTrue(m.body.hasSuffix("73 de EA4RKC / EA2NN - Casillas Radio Club (Caceres, Spain)"))
        XCTAssertFalse(m.body.contains("Lese"))
        XCTAssertTrue(m.prefersMonospace)
    }

    /// The time the mailbox stored the message, from its first line.
    func testStoredTime() throws {
        let page = PageText(terminal: Data("""
            DB0FFL > WXCAM    26.12.26 14:00l 3 Lines 212333 Bytes #1 (1) @ FFL\r\
            BID : QS0DB0FFL014\rSubj: WEBCAM\rSent: 261226/1300z @:DB0FFL.#BAY.DEU.EU\r\rText\r
            """.utf8))
        var m = try XCTUnwrap(Parsers.message(page, ref: MessageRef(board: "WXCAM", number: 1)))
        XCTAssertEqual(m.time, "14:00l")
        XCTAssertNil(m.storedAt, "local time without a zone")
        XCTAssertEqual(m.titleLine, "DB0FFL > WXCAM    26.12.26 14:00l 3 Lines 212333 Bytes #1 (1) @ FFL")
        // Cached by an older version, without the line itself.
        m.boxLine = nil
        XCTAssertEqual(m.titleLine, "DB0FFL > WXCAM 26.12.26 14:00l 3 Lines 212333 Bytes #1 @ FFL")

        let utc = try XCTUnwrap(Parsers.message(try fixture("en-read-dxnews"), ref: MessageRef(board: "DXNEWS", number: 1)))
        XCTAssertEqual(utc.storedAt, Parsers.date("05.12.26")?.addingTimeInterval(21 * 3600 + 28 * 60))
    }

    func testSendResult() throws {
        let r = Parsers.sendResult(try fixture("en-sendok"))
        XCTAssertTrue(r.stored)
        XCTAssertEqual(r.number, 3)
    }

    func testBinaryMessage() throws {
        let m = try XCTUnwrap(Parsers.message(try fixture("en-read-binary"), ref: MessageRef(board: "WXCAM", number: 1)))
        XCTAssertEqual(m.subject, "Webcam Test")
        XCTAssertEqual(m.body, "")
        XCTAssertEqual(m.files, [Attachment(name: "webcam.jpg", path: "/bread/webcam.jpg?read=WXCAM+1", kind: .image, sizeKB: 1)])
        XCTAssertTrue(m.files[0].isImage)
    }

    func testAttachmentLinks() {
        let seven = Parsers.attachment(in: #"7plus file: <A HREF="/bread/prog.7pl?read=SOFT+3">prog.7pl</A> (12 kBytes) - 1 of 2"#)
        XCTAssertEqual(seven, Attachment(name: "prog.7pl", path: "/bread/prog.7pl?read=SOFT+3", kind: .sevenPlus, sizeKB: 12))
        let bin = Parsers.attachment(in: #"Binary file: <A HREF="/bread/bild.png?read=DL1XYZ+7">bild.png</A> (110 kBytes)"#)
        XCTAssertEqual(bin?.kind, .binary)
        XCTAssertEqual(bin?.sizeKB, 110)
        XCTAssertEqual(bin?.isImage, true)
        XCTAssertNil(Parsers.attachment(in: "Normal text with /bread/ in it"))
    }

    func testSendResultLanguages() {
        func result(_ pre: String) -> SendResult {
            Parsers.sendResult(PageText(data: Data("<html><body><pre class=\"textfeld\">\n\(pre)\n</pre></body></html>".utf8)))
        }
        // German mailbox, as reported from DB0FFL.
        let de = result("""
            Nachricht fuer DF4JH @ DB0FFL.#BAY.DEU.EU (Hans) senden,
            Beenden mit NNNN oder /EX oder CTRL-Z, Abbruch mit /AB oder CTRL-X:
            1 Zeilen fuer DF4JH @ DB0FFL (4) gespeichert.
            """)
        XCTAssertEqual(de.outcome, .stored)
        XCTAssertEqual(de.number, 4)
        XCTAssertEqual(result("3 lignes enregistrees pour DB1ABC @ DB0TST (12)").number, 12)
        XCTAssertEqual(result("Keine Nachricht abgespeichert.").outcome, .refused)
        XCTAssertEqual(result("No message stored.").outcome, .refused)
        // Anything else may or may not be stored: never resend by itself.
        XCTAssertEqual(result("Nachricht fuer DF4JH @ DB0FFL (Hans) senden,").outcome, .unclear)
        XCTAssertEqual(result("").outcome, .unclear)
    }

    func testEntitiesAndLinks() {
        XCTAssertEqual(PageText.plain("<a href=\"/x\">DB1ABC</a> &gt; TEST &amp; &lt;b&gt; & mehr"), "DB1ABC > TEST & <b> & mehr")
        XCTAssertEqual(PageText.commandWords(ofLink: "/cmd?cmd=READ+amsat+2"), ["READ", "amsat", "2"])
    }

    // MARK: Users

    func testUserSearch() throws {
        let text = PageText(terminal: try fixtureData("term-u-all")).text
        let search = Parsers.users(text)
        XCTAssertEqual(search.total, 6)
        XCTAssertEqual(search.found, 4)
        XCTAssertEqual(search.users.map(\.call), ["DB1ABC", "DL1XYZ", "GAST", "DL4STE"])
        let max = search.users[0]
        XCTAssertEqual(max.mybbs, "@DB0TST")
        XCTAssertEqual(max.name, "Max Muster")
        XCTAssertEqual(max.qth, "Lands hut")
        XCTAssertEqual(max.zip, "85256")
        XCTAssertEqual(max.logins, 135)
        XCTAssertEqual(max.via, "HTTP")
        XCTAssertTrue(max.hasTTYPassword)
        XCTAssertEqual(search.users[3].mybbs, "?")
        XCTAssertEqual(search.users[3].name, "")
        XCTAssertEqual(search.users[3].via, "TELNET")
    }

    func testUserDetails() throws {
        let text = PageText(terminal: try fixtureData("term-a-user")).text
        let user = try XCTUnwrap(Parsers.userDetails(text, call: "db1abc"))
        XCTAssertEqual(user.call, "DB1ABC")
        XCTAssertEqual(user.value("N"), "Max Muster")
        XCTAssertEqual(user.value("C"), "D")
        XCTAssertEqual(user.value("QT"), "Lands hut")
        XCTAssertEqual(user.value("F"), "@DB0TST.#BAY.DEU.EU (05.12.2026 21:18:20z)")
        XCTAssertEqual(user.value("ST"), "0")
        XCTAssertEqual(user.value("TTY"), "7")
        XCTAssertEqual(user.value("FBB"), "0")
        XCTAssertEqual(user.value("FD"), "0 min")
        XCTAssertEqual(user.value("R"), "")
        XCTAssertEqual(user.settings.first { $0.code == "S" }?.label, "Sprache")
        XCTAssertTrue(user.info.contains { $0.hasPrefix("Logins") })
        XCTAssertTrue(user.info.contains { $0.hasPrefix("HTTP-Surface") })
        XCTAssertFalse(user.info.contains { $0.hasSuffix(">") })
        XCTAssertNil(Parsers.userDetails("DB9XXX ist hier nicht bekannt.\n", call: "DB9XXX"))
    }

    func testSysopCall() {
        XCTAssertEqual(Parsers.sysopCall("Info for BBS DB0TST.#BAY.DEU.EU [OpenBCM]\nSysop:       DB1ABC (Max Muster) \nLogincall:   DB0TST\n"), "DB1ABC")
        XCTAssertNil(Parsers.sysopCall("Invalid command"))
    }
}
