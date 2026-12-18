// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import OpenBCMKit

private final class FakeTransport: BoxTransport, @unchecked Sendable {
    var requests: [URLRequest] = []
    var answer: (Data, Int)
    /// Answers given before `answer`, one per request.
    var queue: [(Data, Int)] = []

    static func data(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "html", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    init(fixture name: String? = nil, status: Int = 200) throws {
        if let name {
            let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "html", subdirectory: "Fixtures"))
            answer = (try Data(contentsOf: url), status)
        } else {
            answer = (Data(), status)
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        requests.append(request)
        return queue.isEmpty ? answer : queue.removeFirst()
    }
}

final class ClientTests: XCTestCase {
    private let account = BoxAccount(host: "db0tst.example", port: 8080, callsign: "db1abc", password: "geheim")

    func testRequestCarriesLoginAndTextViewHeader() async throws {
        let fake = try FakeTransport(fixture: "en-dir-amsat")
        let client = BoxClient(account: account, transport: fake)
        let list = try await client.list(board: "amsat", newest: 50)
        XCTAssertEqual(list.count, 2)
        let request = try XCTUnwrap(fake.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "http://db0tst.example:8080/cmd?cmd=DIR+AMSAT+-50")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
                       "Basic " + Data("DB1ABC:geheim".utf8).base64EncodedString())
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-BCM-Client"), "app")
    }

    func testUnauthorized() async throws {
        let client = BoxClient(account: account, transport: try FakeTransport(fixture: "en-401", status: 401))
        do {
            _ = try await client.mailbox()
            XCTFail("expected an error")
        } catch let error as BoxError {
            XCTAssertEqual(error, .unauthorized)
        }
    }

    func testRejectsOddBoardNames() async throws {
        let client = BoxClient(account: account, transport: try FakeTransport())
        do {
            _ = try await client.list(board: "AMSAT; ERASE")
            XCTFail("expected an error")
        } catch let error as BoxError {
            XCTAssertEqual(error, .invalidName("AMSAT; ERASE"))
        }
    }

    func testSendForm() async throws {
        let fake = try FakeTransport(fixture: "en-sendok")
        let client = BoxClient(account: account, transport: fake)
        let result = try await client.send(OutgoingMessage(to: "DL1XYZ", subject: "Grüße & mehr",
                                                           text: "Hallo\nnnnn\nEnde", lifetime: nil))
        XCTAssertEqual(result.number, 3)
        let request = try XCTUnwrap(fake.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/sendok")
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertEqual(body, "to=DL1XYZ&subj=Gr%FC%DFe+%26+mehr&life=&text=Hallo%0A+nnnn%0AEnde")
    }

    func testGuestUsesLoginNamedOnPage() async throws {
        let fake = try FakeTransport(fixture: "en-boards")
        fake.queue = [(try FakeTransport.data("en-401-guest"), 401)]
        let guest = BoxClient(account: BoxAccount(host: "db0tst.example", callsign: "", password: ""), transport: fake)
        let groups = try await guest.boards()
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(fake.requests.count, 2)
        XCTAssertNil(fake.requests[0].value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(fake.requests[1].value(forHTTPHeaderField: "Authorization"),
                       "Basic " + Data("GAST:gast".utf8).base64EncodedString())
    }

    func testGuestFirstMailboxNeedsNoLogin() async throws {
        let fake = try FakeTransport(fixture: "en-check")
        let guest = BoxClient(account: BoxAccount(host: "db0tst.example", callsign: "", password: ""), transport: fake)
        let list = try await guest.check()
        XCTAssertFalse(list.isEmpty)
        XCTAssertEqual(fake.requests.count, 1)
    }

    func testNoGuestAccess() async throws {
        let guest = BoxClient(account: BoxAccount(host: "db0tst.example", callsign: "", password: ""),
                              transport: try FakeTransport(fixture: "en-401", status: 401))
        do {
            _ = try await guest.boards()
            XCTFail("expected an error")
        } catch let error as BoxError {
            XCTAssertEqual(error, .noGuestAccess)
        }
    }

    func testReplyAndComment() throws {
        let page = try fixture("en-read-dxnews")
        let m = try XCTUnwrap(Parsers.message(page, ref: MessageRef(board: "DXNEWS", number: 1)))
        let reply = OutgoingMessage.reply(to: m, quote: true)
        XCTAssertEqual(reply.to, "DB1ABC")
        XCTAssertEqual(reply.subject, "Re: 3Y0 aktiv")
        XCTAssertTrue(reply.text.contains("> Bouvet QRV auf 20m CW."))
        XCTAssertTrue(reply.isPersonal)
        let comment = OutgoingMessage.comment(on: m, quote: false)
        XCTAssertEqual(comment.to, "DXNEWS @ EU")
        XCTAssertEqual(comment.lifetime, 30)
        XCTAssertFalse(comment.isPersonal)
        XCTAssertEqual(OutgoingMessage.replySubject("Re: Hallo"), "Re: Hallo")
        XCTAssertTrue(OutgoingMessage(to: "DL1XYZ @ DB0ABC", subject: "", text: "").isPersonal)
        XCTAssertTrue(OutgoingMessage(to: "OE5HPM", subject: "", text: "").isPersonal)
        XCTAssertFalse(OutgoingMessage(to: "AMSAT @ DL", subject: "", text: "").isPersonal)
    }

    /// Runs against a real mailbox when `OPENBCM_TEST_HOST` is set
    /// (`host:port:CALL:password`), for example a local test box. Only on
    /// Apple platforms: `URLSession` of the open-source Foundation does not
    /// finish requests from async tests.
    func testLiveMailbox() async throws {
        #if os(Linux)
        try XCTSkipIf(true, "live test runs on macOS")
        #endif
        guard let spec = ProcessInfo.processInfo.environment["OPENBCM_TEST_HOST"] else {
            throw XCTSkip("OPENBCM_TEST_HOST not set")
        }
        let parts = spec.split(separator: ":").map(String.init)
        let client = BoxClient(account: BoxAccount(host: parts[0], port: Int(parts[1]) ?? 8080,
                                                   callsign: parts[2], password: parts[3]))
        let boards = try await client.boards()
        XCTAssertFalse(boards.isEmpty)
        let check = try await client.check()
        XCTAssertFalse(check.isEmpty)
        let message = try await client.read(check[0].ref)
        XCTAssertEqual(message.subject.isEmpty, false)
        let wrong = BoxClient(account: BoxAccount(host: parts[0], port: Int(parts[1]) ?? 8080,
                                                  callsign: parts[2], password: "falsch"))
        do {
            try await wrong.verifyLogin()
            XCTFail("expected an error")
        } catch let error as BoxError {
            XCTAssertEqual(error, .unauthorized)
        }
    }

    func testDownloadAttachment() async throws {
        let fake = try FakeTransport()
        let bytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00])
        fake.answer = (bytes, 200)
        let client = BoxClient(account: account, transport: fake)
        let file = Attachment(name: "web cam.jpg", path: "/bread/web cam.jpg?read=WXCAM+1", kind: .image, sizeKB: 1)
        let data = try await client.download(file)
        XCTAssertEqual(data, bytes)
        let request = try XCTUnwrap(fake.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "http://db0tst.example:8080/bread/web%20cam.jpg?read=WXCAM+1")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
        do {
            _ = try await client.download(Attachment(name: "x", path: "/cmd?cmd=KILL", kind: .binary, sizeKB: nil))
            XCTFail("only /bread/ paths")
        } catch BoxError.invalidAddress {}
    }

    // MARK: Sysop over the web

    private func sysopFake(_ names: [String]) throws -> FakeTransport {
        let fake = try FakeTransport()
        fake.queue = try names.map { (try FakeTransport.data($0), 200) }
        return fake
    }

    func testWebSysopChallenge() async throws {
        let fake = try sysopFake(["sysop-md5-challenge", "sysop-ps-sysop"])
        let client = BoxClient(account: account, transport: fake)
        let way = try await client.verifySysop(method: .md5, password: "geheimmd5")
        XCTAssertEqual(way, .challenge)
        XCTAssertEqual(fake.requests.map { $0.url?.query ?? "" }, ["cmd=MD5", "cmd=PS"])
        XCTAssertEqual(fake.requests[1].value(forHTTPHeaderField: "X-BCM-Sysop"),
                       MD5.hex(Array("8275528268geheimmd5".utf8)))
        XCTAssertNil(fake.requests[0].value(forHTTPHeaderField: "X-BCM-Sysop"))
    }

    func testWebSysopAsysop() async throws {
        let fake = try sysopFake(["sysop-old-refused", "sysop-ps-sysop", "sysop-ps-sysop"])
        let client = BoxClient(account: account, transport: fake)
        let way = try await client.verifySysop(method: .baycom, password: "x")
        XCTAssertEqual(way, .always)
        XCTAssertEqual(fake.requests.count, 3)
    }

    func testWebSysopOldMailbox() async throws {
        let fake = try sysopFake(["sysop-old-refused", "sysop-ps-user"])
        let client = BoxClient(account: account, transport: fake)
        do {
            _ = try await client.sysopCommand("MKBOARD / X", method: .md5, password: "x")
            XCTFail("expected notOffered")
        } catch let error as BoxClient.SysopError {
            XCTAssertEqual(error, .notOffered)
        }
    }

    func testWebSysopWrongPassword() async throws {
        // A new mailbox refuses a wrong password, even where the call is
        // in asysop.bcm (PS would show sysop).
        let fake = try sysopFake(["sysop-md5-challenge", "sysop-wrong"])
        let client = BoxClient(account: account, transport: fake)
        do {
            _ = try await client.sysopCommand("MKBOARD / X", method: .md5, password: "falsch")
            XCTFail("expected rejected")
        } catch let error as BoxClient.SysopError {
            XCTAssertEqual(error, .rejected)
        }
    }

    func testWebSysopWithoutPassword() async throws {
        // No password: only asysop.bcm, never a challenge.
        let fake = try sysopFake(["sysop-ps-sysop", "sysop-ps-sysop"])
        let way = try await BoxClient(account: account, transport: fake).verifySysop(method: .md5, password: "")
        XCTAssertEqual(way, .always)
        XCTAssertEqual(fake.requests.map { $0.url?.query ?? "" }, ["cmd=PS", "cmd=PS"])

        let user = try sysopFake(["sysop-ps-user"])
        do {
            _ = try await BoxClient(account: account, transport: user).sysopCommand("MKBOARD / X", method: .md5, password: "")
            XCTFail("expected rejected")
        } catch let error as BoxClient.SysopError {
            XCTAssertEqual(error, .rejected)
        }
        XCTAssertEqual(user.requests.count, 1)
    }

    func testUmlautsSentAsLatin1() {
        XCTAssertEqual(BoxClient.formEncode([("text", "Grüße über DB0FFL")]), "text=Gr%FC%DFe+%FCber+DB0FFL")
        XCTAssertEqual(TextDecoding.latin1("5 € – „gut“ … č"), Array("5 EUR - \"gut\" ... c".utf8))
    }

    func testDecodeLinesPerCharset() {
        // CP437 from a DOS terminal, ISO 8859-1, Windows-1252 quotes and dash, UTF-8.
        let data = Data([0x47,0x72,0x81,0xE1,0x65,0x20,0x81,0x62,0x65,0x72,0x0D,0x0A]
            + [0x47,0x72,0xFC,0xDF,0x65,0x0D,0x0A]
            + [0x84,0x67,0x75,0x74,0x94,0x20,0x96,0x20,0x6A,0x61,0x0D,0x0A]
            + Array("Grüße".utf8))
        XCTAssertEqual(TextDecoding.decodeLines(data), "Grüße über\r\nGrüße\r\n„gut” – ja\r\nGrüße")
    }

    func testForeignLatin1NotTakenForDOS() {
        // Spanish "más información" in ISO 8859-1.
        let spanish = Data("Hola, m".utf8) + Data([0xE1]) + Data("s informaci".utf8) + Data([0xF3]) + Data("n".utf8)
        XCTAssertEqual(TextDecoding.decodeLines(spanish), "Hola, más información")
        let short = Data("m".utf8) + Data([0xE1]) + Data("s".utf8)
        XCTAssertEqual(TextDecoding.decodeLines(short), "más")
        // German CP437 with ß still CP437.
        XCTAssertEqual(TextDecoding.decodeLines(Data([0x47, 0x72, 0x81, 0xE1, 0x65])), "Grüße")
    }

    func testDecomposedUmlautsSentAsLatin1() {
        XCTAssertEqual(TextDecoding.latin1("Gru\u{0308}ße"), [0x47, 0x72, 0xFC, 0xDF, 0x65])
    }

    func testPersonalOrBulletin() {
        for call in ["DL4STE", "dl1xyz @ db0abc", "2E0ABC", "9A1AA", "G4ABC", "DHH841", "OE5HPM-1"] {
            XCTAssertTrue(OutgoingMessage(to: call, subject: "", text: "").isPersonal, call)
        }
        for board in ["70CM @ DL", "23CM", "13CM", "10GHZ", "AX25", "AMSAT @ DL", "DX", "WX"] {
            XCTAssertFalse(OutgoingMessage(to: board, subject: "", text: "").isPersonal, board)
        }
    }
}
