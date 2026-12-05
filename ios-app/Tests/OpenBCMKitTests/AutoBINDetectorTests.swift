// Copyright 2026 the ios-aprs authors
// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

@testable import OpenBCMKit
import Foundation
import XCTest

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

final class AutoBINDetectorTests: XCTestCase {
    private func feed(_ detector: inout AutoBINDetector, _ chunks: [String], now: Date = t0)
        -> (text: String, detection: AutoBINDetector.Detection?) {
        var text = Data()
        for chunk in chunks {
            let output = detector.receive(Data(chunk.utf8), now: now)
            text += output.text
            if let detection = output.detection { return (String(decoding: text, as: UTF8.self), detection) }
        }
        return (String(decoding: text, as: UTF8.self), nil)
    }

    func testPlainTextPassesAtOnce() {
        var detector = AutoBINDetector()
        let output = detector.receive(Data("Hello\rWorld # not\r".utf8), now: t0)
        XCTAssertEqual(output.text, Data("Hello\rWorld # not\r".utf8))
        XCTAssertNil(output.detection)
        XCTAssertEqual(detector.pendingByteCount, 0)
    }

    func testPartialLineWithoutHashIsNotDelayed() {
        var detector = AutoBINDetector()
        XCTAssertEqual(detector.receive(Data("DB0AAB> ".utf8), now: t0).text, Data("DB0AAB> ".utf8))
    }

    func testDetectsHeaderWithTextBeforeAndDataAfter() throws {
        var detector = AutoBINDetector(atLineStart: false)
        let (text, detection) = feed(&detector, ["Reading 17\r\r#BIN#4#|1#a.jpg\r\u{0D}#\u{00}X"])
        XCTAssertEqual(text, "Reading 17\r\r")
        let found = try XCTUnwrap(detection)
        XCTAssertEqual(found.header.length, 4)
        XCTAssertEqual(found.header.filename, "a.jpg")
        XCTAssertEqual(found.remainder, Data([0x0D, 0x23, 0x00, 0x58]))
    }

    func testHeaderSplitAtEveryByte() throws {
        let stream = "Text\r#BIN#121034#|4711#$5A6E792D#FOTO.JPG\r"
        for split in 1 ..< stream.utf8.count {
            var detector = AutoBINDetector(atLineStart: false)
            let bytes = Array(stream.utf8)
            let first = detector.receive(Data(bytes[..<split]), now: t0)
            XCTAssertNil(first.detection)
            let second = detector.receive(Data(bytes[split...]), now: t0)
            XCTAssertEqual(String(decoding: first.text + second.text, as: UTF8.self), "Text\r", "split \(split)")
            XCTAssertEqual(second.detection?.header.length, 121_034, "split \(split)")
            XCTAssertEqual(second.detection?.remainder, Data())
        }
    }

    func testOneByteAtATime() throws {
        var detector = AutoBINDetector()
        let chunks = "x\r#BIN#2#n\rAB".map { String($0) }
        let (text, detection) = feed(&detector, chunks)
        XCTAssertEqual(text, "x\r")
        XCTAssertEqual(detection?.header.length, 2)
    }

    func testNULPaddingBeforeHeader() {
        var detector = AutoBINDetector(atLineStart: false)
        let output = detector.receive(Data([0x0D, 0x00, 0x00]) + Data("#BIN#3\r".utf8) + Data([1, 2, 3]), now: t0)
        XCTAssertEqual(output.detection?.header.length, 3)
        XCTAssertEqual(output.text, Data([0x0D, 0x00, 0x00]))
        XCTAssertEqual(output.detection?.remainder, Data([1, 2, 3]))
    }

    func testNoFalsePositives() {
        let texts = [
            "Use #BIN#12#x to send\r",
            "foo #BIN#12\r",
            "#BIN\r",
            "#BIN#\r",
            "#BIN#abc\r",
            "#BIN# 12\r",
            "#BIN#12 bytes\r",
            "#bin#12\r",
            "##BIN#12\r",
            " #BIN#12\r",
            "#BIN#12#name\nmore\r",
            "#OK#1234\r",
            "#5 is my favourite\r",
        ]
        for text in texts {
            var detector = AutoBINDetector(atLineStart: false)
            let all = detector.receive(Data(("\r" + text).utf8), now: t0)
            XCTAssertNil(all.detection, text)
            XCTAssertEqual(all.text, Data(("\r" + text).utf8), text)
            // Byte by byte as well.
            var single = AutoBINDetector(atLineStart: false)
            var collected = Data()
            for byte in ("\r" + text).utf8 {
                let output = single.receive(Data([byte]), now: t0)
                XCTAssertNil(output.detection, text)
                collected += output.text
            }
            XCTAssertEqual(collected, Data(("\r" + text).utf8), text)
            XCTAssertEqual(single.pendingByteCount, 0, text)
        }
    }

    func testHeaderInMiddleOfLineAfterTextChunk() {
        var detector = AutoBINDetector(atLineStart: true)
        _ = detector.receive(Data("Look: ".utf8), now: t0)
        let output = detector.receive(Data("#BIN#5#x\r".utf8), now: t0)
        XCTAssertNil(output.detection)
        XCTAssertEqual(output.text, Data("#BIN#5#x\r".utf8))
    }

    func testFailedCandidateEndingInCRAllowsNextLineHeader() {
        var detector = AutoBINDetector()
        let output = detector.receive(Data("#BIN\r#BIN#1\rZ".utf8), now: t0)
        XCTAssertEqual(output.text, Data("#BIN\r".utf8))
        XCTAssertEqual(output.detection?.header.length, 1)
        XCTAssertEqual(output.detection?.remainder, Data("Z".utf8))
    }

    func testPendingPrefixIsHeldOnlyWhileItMatches() {
        var detector = AutoBINDetector()
        XCTAssertEqual(detector.receive(Data("#BI".utf8), now: t0).text, Data())
        XCTAssertEqual(detector.pendingByteCount, 3)
        XCTAssertEqual(detector.receive(Data("G news".utf8), now: t0).text, Data("#BIG news".utf8))
        XCTAssertEqual(detector.pendingByteCount, 0)
    }

    func testPendingBufferIsBounded() {
        var detector = AutoBINDetector(configuration: .init(maximumHeaderLength: 64))
        var text = Data()
        text += detector.receive(Data("#BIN#1#".utf8), now: t0).text
        for _ in 0 ..< 100 {
            text += detector.receive(Data("a".utf8), now: t0).text
            XCTAssertLessThan(detector.pendingByteCount, 64)
        }
        XCTAssertEqual(text.count + detector.pendingByteCount, 107)
        XCTAssertEqual(text.prefix(7), Data("#BIN#1#".utf8))
    }

    func testHoldTimeoutReleasesPrefix() {
        var detector = AutoBINDetector(configuration: .init(holdTimeout: 30))
        XCTAssertEqual(detector.receive(Data("#BIN#12".utf8), now: at(0)).text, Data())
        XCTAssertEqual(detector.nextDeadline, at(30))
        XCTAssertEqual(detector.tick(now: at(29)), Data())
        XCTAssertEqual(detector.tick(now: at(30)), Data("#BIN#12".utf8))
        XCTAssertNil(detector.nextDeadline)
        // Released text is mid-line: the rest does not make a header.
        let output = detector.receive(Data("#x\r".utf8), now: at(31))
        XCTAssertNil(output.detection)
        XCTAssertEqual(output.text, Data("#x\r".utf8))
    }

    func testNoHoldTimeout() {
        var detector = AutoBINDetector(configuration: .init(holdTimeout: nil))
        _ = detector.receive(Data("#BIN#12".utf8), now: at(0))
        XCTAssertNil(detector.nextDeadline)
        XCTAssertEqual(detector.tick(now: at(10000)), Data())
        XCTAssertEqual(detector.flush(), Data("#BIN#12".utf8))
    }

    func testResetAfterDetection() {
        var detector = AutoBINDetector()
        XCTAssertNotNil(detector.receive(Data("#BIN#1\r".utf8), now: t0).detection)
        XCTAssertEqual(detector.pendingByteCount, 0)
        detector.reset(atLineStart: true)
        XCTAssertNotNil(detector.receive(Data("#BIN#2\r".utf8), now: t0).detection)
    }
}
