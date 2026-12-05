// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import OpenBCMKit

/// The mailbox end of an AXUDP link, in memory: its own ``AX25Connection``
/// answers our frames (SABM, I, RR, DISC) like a mailbox would, and a script
/// answers the received text.
final class FakeMailboxChannel: DatagramChannel, @unchecked Sendable {
    let user: AX25Address
    let mailbox: AX25Address
    /// Digipeaters between us and the mailbox: our frames reach the mailbox
    /// with their H bits set, its answers come back the reverse way.
    let digipeaters: [AX25Address]
    /// Text the mailbox sends once the link is up.
    var greeting = Data()
    /// Answers each received line (without its CR); nil answers nothing.
    var script: (String) -> Data? = { _ in nil }
    /// Drops every n-th frame in both directions (0: none).
    var dropEvery = 0
    var acceptsLinks = true

    private let queue = DispatchQueue(label: "fake-mailbox")
    private var peer: AX25Connection
    private var receive: (@Sendable (Data) -> Void)?
    private var timer: DispatchSourceTimer?
    private var lineBuffer = Data()
    private var frameCount = 0
    private(set) var receivedText = Data()
    private(set) var framesFromUser: [AX25Packet] = []

    init(user: AX25Address, mailbox: AX25Address, digipeaters: [AX25Address] = []) {
        self.user = user
        self.mailbox = mailbox
        self.digipeaters = digipeaters
        peer = AX25Connection(local: mailbox, remote: user, path: digipeaters.reversed(),
                              parameters: .axudp, acceptsIncoming: true)
    }

    var state: AX25Connection.State { queue.sync { peer.state } }
    var textFromUser: String { queue.sync { String(decoding: receivedText, as: UTF8.self) } }
    var frames: [AX25Packet] { queue.sync { framesFromUser } }

    func open(receive: @escaping @Sendable (Data) -> Void, failed: @escaping @Sendable (BoxError) -> Void) async throws {
        queue.sync {
            peer.acceptsIncoming = acceptsLinks
            self.receive = receive
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(20))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                self.apply(self.peer.handle(.tick(now: Date())))
            }
            timer.resume()
            self.timer = timer
        }
    }

    func send(_ datagram: Data) {
        queue.async { [self] in
            guard !drop(), var packet = try? AX25Packet(axudpDatagram: datagram) else { return }
            framesFromUser.append(packet)
            // The digipeaters repeat it on the way.
            packet.digipeaters = packet.digipeaters.map { var d = $0; d.flag = true; return d }
            guard packet.destination == mailbox else { return }
            apply(peer.handle(.received(packet, now: Date())))
        }
    }

    func close() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            receive = nil
        }
    }

    /// The mailbox ends the link (as after `QUIT`).
    func hangUp() {
        queue.async { [self] in apply(peer.handle(.disconnect(now: Date()))) }
    }

    private func drop() -> Bool {
        frameCount += 1
        return dropEvery > 0 && frameCount % dropEvery == 0
    }

    private func apply(_ effects: [AX25Connection.Effect]) {
        for effect in effects {
            switch effect {
            case let .transmit(packet):
                guard !drop() else { continue }
                var repeated = packet
                repeated.digipeaters = packet.digipeaters.map { var d = $0; d.flag = true; return d }
                receive?(repeated.axudpDatagram())
            case let .deliver(data):
                receivedText.append(data)
                lineBuffer.append(data)
                while let end = lineBuffer.firstIndex(of: 0x0D) {
                    let line = String(decoding: lineBuffer[lineBuffer.startIndex..<end], as: UTF8.self)
                    lineBuffer = Data(lineBuffer[(end + 1)...])
                    if let answer = script(line) {
                        apply(peer.handle(.send(answer, now: Date())))
                    }
                }
            case let .stateChanged(state, _):
                if state == .connected, !greeting.isEmpty {
                    apply(peer.handle(.send(greeting, now: Date())))
                }
            case .linkStatistics:
                break
            }
        }
    }
}

final class AX25LinkTests: XCTestCase {
    let user = try! AX25Address("DL4STE-7")
    let box = try! AX25Address("DB0TST")

    /// Two connections wired to each other, without any I/O.
    func testTwoConnectionsTalk() throws {
        var a = AX25Connection(local: user, remote: box, parameters: .axudp, acceptsIncoming: false)
        var b = AX25Connection(local: box, remote: user, parameters: .axudp, acceptsIncoming: true)
        var now = Date(timeIntervalSince1970: 0)
        var toA: [AX25Packet] = []
        var toB: [AX25Packet] = []
        var atA = Data()
        var atB = Data()
        func collect(_ effects: [AX25Connection.Effect], into frames: inout [AX25Packet], data: inout Data) {
            for effect in effects {
                if case let .transmit(packet) = effect { frames.append(packet) }
                if case let .deliver(bytes) = effect { data.append(bytes) }
            }
        }
        func run(_ seconds: TimeInterval) {
            let end = now + seconds
            while now < end {
                while !toA.isEmpty || !toB.isEmpty {
                    let forB = toB
                    toB = []
                    for packet in forB {
                        // Through the wire format, FCS included.
                        let wire = try! AX25Packet(axudpDatagram: packet.axudpDatagram())
                        collect(b.handle(.received(wire, now: now)), into: &toA, data: &atB)
                    }
                    let forA = toA
                    toA = []
                    for packet in forA {
                        collect(a.handle(.received(packet, now: now)), into: &toB, data: &atA)
                    }
                }
                now += 0.01
                collect(a.handle(.tick(now: now)), into: &toB, data: &atA)
                collect(b.handle(.tick(now: now)), into: &toA, data: &atB)
            }
        }
        collect(a.handle(.connect(now: now)), into: &toB, data: &atA)
        run(1)
        XCTAssertEqual(a.state, .connected)
        XCTAssertEqual(b.state, .connected)
        collect(a.handle(.send(Data("DIR\r".utf8), now: now)), into: &toB, data: &atA)
        let long = Data((0..<2000).map { UInt8($0 % 251) })
        collect(b.handle(.send(long, now: now)), into: &toA, data: &atB)
        run(5)
        XCTAssertEqual(atB, Data("DIR\r".utf8))
        XCTAssertEqual(atA, long)
        collect(a.handle(.disconnect(now: now)), into: &toB, data: &atA)
        run(1)
        XCTAssertEqual(a.state, .disconnected)
        XCTAssertEqual(b.state, .disconnected)
    }

    func testStreamConnectsSendsReceivesAndDisconnects() async throws {
        let fake = FakeMailboxChannel(user: user, mailbox: box)
        fake.greeting = Data("\rOpenBCM\r(DL4STE)-->".utf8)
        fake.script = { line in Data("you said \(line)\r(DL4STE)-->".utf8) }
        let stream = AX25Stream(configuration: AX25LinkConfiguration(local: user, remote: box), channel: fake)
        let events = try await stream.open()
        XCTAssertEqual(stream.state, .connected)
        XCTAssertEqual(fake.state, .connected)
        stream.send(Data("DIR\r".utf8))

        var received = Data()
        var iterator = events.makeAsyncIterator()
        while !String(decoding: received, as: UTF8.self).contains("you said DIR") {
            guard case let .data(data) = await iterator.next() else { return XCTFail("stream ended") }
            received.append(data)
        }
        XCTAssertTrue(String(decoding: received, as: UTF8.self).hasPrefix("\rOpenBCM\r(DL4STE)-->"))
        XCTAssertEqual(fake.textFromUser, "DIR\r")

        await stream.close()
        XCTAssertEqual(stream.state, .disconnected)
        XCTAssertEqual(fake.state, .disconnected)
        var last: ByteStreamEvent?
        while let event = await iterator.next() { last = event }
        XCTAssertEqual(last, .closed(nil))
        let controls = fake.frames.map(\.control)
        XCTAssertEqual(controls.first, .sabm)
        XCTAssertEqual(controls.last, .disc)
    }

    func testRefusedLink() async throws {
        let fake = FakeMailboxChannel(user: user, mailbox: box)
        fake.acceptsLinks = false
        let stream = AX25Stream(configuration: AX25LinkConfiguration(local: user, remote: box), channel: fake)
        do {
            _ = try await stream.open()
            XCTFail("expected an error")
        } catch let error as BoxError {
            guard case .link(-1004, _) = error else { return XCTFail("\(error)") }
        }
    }

    func testMailboxHangsUp() async throws {
        let fake = FakeMailboxChannel(user: user, mailbox: box)
        let stream = AX25Stream(configuration: AX25LinkConfiguration(local: user, remote: box), channel: fake)
        let events = try await stream.open()
        fake.hangUp()
        var last: ByteStreamEvent?
        for await event in events { last = event }
        guard case .closed(.link(-1005, _))? = last else { return XCTFail("\(String(describing: last))") }
    }

    /// The whole client over AX.25: login greeting, commands, a binary part
    /// with its `#OK#` handshake, sending; over a digipeater and with lost
    /// frames.
    func testClientOverAX25WithDigipeaterAndLoss() async throws {
        let digi = try AX25Address("DB0DIG")
        let fake = FakeMailboxChannel(user: user, mailbox: box, digipeaters: [digi])
        fake.dropEvery = 7
        let mailbox = try ScriptedMailbox()
        fake.greeting = mailbox.greeting
        fake.script = { line in mailbox.answer(line) }
        let link = AX25LinkConfiguration(local: user, remote: box, digipeaters: [digi])
        let session = TerminalSession(configuration: ScriptedMailbox.fastConfiguration, tickInterval: 0.02) {
            AX25Stream(configuration: link, channel: fake)
        }
        let client = TerminalClient(callsign: "DL4STE", session: session)

        let boards = try await client.boards()
        XCTAssertEqual(boards.map(\.name), ["AMSAT", "DX", "INFO", "TMP"])
        let message = try await client.read(MessageRef(board: "WXCAM", number: 1))
        let file = try XCTUnwrap(message.files.first)
        let data = try await client.download(file)
        XCTAssertEqual(data, try fixtureData("webcam", "jpg"))
        let result = try await client.send(OutgoingMessage(to: "DB1ABC", subject: "Fixture", text: "Zeile 1"))
        XCTAssertEqual(result.outcome, .stored, result.text + " / " + mailbox.received.joined(separator: "|"))
        XCTAssertEqual(result.number, 6)
        // Every frame of ours names the digipeater.
        XCTAssertTrue(fake.frames.allSatisfy { $0.digipeaters.map(\.callsign) == ["DB0DIG"] })
        await client.disconnect()
        XCTAssertEqual(fake.state, .disconnected)
    }
}
