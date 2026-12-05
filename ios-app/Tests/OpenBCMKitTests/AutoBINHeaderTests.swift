// Copyright 2026 the ios-aprs authors
// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

@testable import OpenBCMKit
import Foundation
import XCTest

final class CRC16XModemTests: XCTestCase {
    func testAutoBINVariantCheckValue() {
        XCTAssertEqual(CRC16AutoBIN.checksum(Data("123456789".utf8)), 0xBEEF)
        XCTAssertEqual(CRC16AutoBIN.checksum(Data()), 0)
        // The variant equals XMODEM without the final 16 zero bits.
        XCTAssertEqual(CRC16AutoBIN.checksum(Data("123456789".utf8) + Data([0, 0])), 0x31C3)
        var crc = CRC16AutoBIN()
        crc.update(Data("1234".utf8))
        for byte in "56789".utf8 { crc.update(byte) }
        XCTAssertEqual(crc.value, 0xBEEF)
    }

    func testCheckValue() {
        XCTAssertEqual(CRC16XModem.checksum(Data("123456789".utf8)), 0x31C3)
        XCTAssertEqual(CRC16XModem.checksum([UInt8]("123456789".utf8)), 0x31C3)
    }

    func testKnownVectors() {
        XCTAssertEqual(CRC16XModem.checksum(Data()), 0x0000)
        XCTAssertEqual(CRC16XModem.checksum(Data("A".utf8)), 0x58E5)
        XCTAssertEqual(CRC16XModem.checksum(Data([0x00])), 0x0000)
        XCTAssertEqual(CRC16XModem.checksum(Data([0xFF])), 0x1EF0)
        XCTAssertEqual(CRC16XModem.checksum(Data([0x01])), 0x1021)
    }

    func testTableMatchesBitwiseComputation() {
        func bitwise(_ bytes: [UInt8]) -> UInt16 {
            var crc: UInt16 = 0
            for byte in bytes {
                crc ^= UInt16(byte) << 8
                for _ in 0 ..< 8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
            }
            return crc
        }
        var generator = SplitMix(seed: 7)
        for length in [1, 2, 17, 256, 1000] {
            let bytes = (0 ..< length).map { _ in UInt8.random(in: 0 ... 255, using: &generator) }
            XCTAssertEqual(CRC16XModem.checksum(bytes), bitwise(bytes), "length \(length)")
        }
    }

    func testIncrementalEqualsOneShot() {
        let bytes = [UInt8]("The quick brown fox jumps over the lazy dog\r#BIN#\r".utf8)
        let whole = CRC16XModem.checksum(bytes)
        for split in 0 ... bytes.count {
            var crc = CRC16XModem()
            crc.update(Data(bytes[..<split]))
            crc.update(Array(bytes[split...]))
            XCTAssertEqual(crc.value, whole)
        }
        var single = CRC16XModem()
        for byte in bytes { single.update(byte) }
        XCTAssertEqual(single.value, whole)
    }

    func testSlicedDataUsesOnlyTheSlice() {
        let data = Data("xx123456789yy".utf8)
        let slice = data[data.startIndex + 2 ..< data.endIndex - 2]
        XCTAssertEqual(CRC16XModem.checksum(slice), 0x31C3)
    }
}

final class AutoBINHeaderTests: XCTestCase {
    private func bytes(_ string: String) -> [UInt8] { Array(string.utf8) }

    // MARK: parseLine

    func testFullHeader() throws {
        let header = try XCTUnwrap(AutoBINHeader.parseLine(bytes("#BIN#121034#|12345#$5A3B6C21#FOTO.JPG")))
        XCTAssertEqual(header.length, 121_034)
        XCTAssertEqual(header.crc, 12345)
        XCTAssertEqual(header.timestamp, "5A3B6C21")
        XCTAssertEqual(header.filename, "FOTO.JPG")
        XCTAssertEqual(header.unrecognizedFields, [])
    }

    func testOnlyLength() throws {
        let header = try XCTUnwrap(AutoBINHeader.parseLine(bytes("#BIN#42")))
        XCTAssertEqual(header, AutoBINHeader(length: 42))
        XCTAssertEqual(try XCTUnwrap(AutoBINHeader.parseLine(bytes("#BIN#42#"))), AutoBINHeader(length: 42))
    }

    func testMissingOptionalFieldsInAnyCombination() throws {
        XCTAssertEqual(AutoBINHeader.parseLine(bytes("#BIN#7#a.bin")), AutoBINHeader(length: 7, filename: "a.bin"))
        XCTAssertEqual(AutoBINHeader.parseLine(bytes("#BIN#7#|99")), AutoBINHeader(length: 7, crc: 99))
        XCTAssertEqual(AutoBINHeader.parseLine(bytes("#BIN#7#$ABCDEF01")),
                       AutoBINHeader(length: 7, timestamp: "ABCDEF01"))
        XCTAssertEqual(AutoBINHeader.parseLine(bytes("#BIN#7#$ABCDEF01#|5#x")),
                       AutoBINHeader(length: 7, crc: 5, timestamp: "ABCDEF01", filename: "x"))
    }

    func testFilenameRunsToEndOfLineIncludingHash() {
        XCTAssertEqual(AutoBINHeader.parseLine(bytes("#BIN#3#|1#my#file.txt"))?.filename, "my#file.txt")
        XCTAssertEqual(AutoBINHeader.parseLine(bytes("#BIN#3#C:\\TEMP\\A B.JPG"))?.filename, "C:\\TEMP\\A B.JPG")
    }

    func testBadCRCIsKeptAsUnrecognized() throws {
        let header = try XCTUnwrap(AutoBINHeader.parseLine(bytes("#BIN#10#|70000#|abc#f")))
        XCTAssertNil(header.crc)
        XCTAssertEqual(header.unrecognizedFields, ["|70000", "|abc"])
        XCTAssertEqual(header.filename, "f")
    }

    func testNULsInsideTheLineAreIgnored() {
        XCTAssertEqual(AutoBINHeader.parseLine([0x23, 0x00] + bytes("BIN#1") + [0, 0] + bytes("2#|3#n") + [0, 0]),
                       AutoBINHeader(length: 12, crc: 3, filename: "n"))
    }

    func testLatin1Filename() {
        XCTAssertEqual(AutoBINHeader.parseLine(bytes("#BIN#1#") + [0x46, 0xF6, 0x6F])?.filename, "F\u{F6}o")
        XCTAssertEqual(AutoBINHeader.parseLine(bytes("#BIN#1#Föo"))?.filename, "Föo")
    }

    func testGarbageIsNoHeader() {
        for text in ["", "#", "#BIN", "#BIN#", "#BIN#x", "#BIN# 12", "#bin#12", "BIN#12", "#BIN#12x", "#BIN#12 #a",
                     "#BIN#1234567890123456", "#BIN#12\n"] {
            XCTAssertNil(AutoBINHeader.parseLine(bytes(text)), text)
        }
    }

    // MARK: encode

    func testEncode() {
        let header = AutoBINHeader(length: 121_034, crc: 4711, timestamp: "5A3B6C21", filename: "FOTO.JPG")
        XCTAssertEqual(header.encoded(), Data("#BIN#121034#|4711#FOTO.JPG\r".utf8))
        XCTAssertEqual(header.encoded(fields: [.crc, .timestamp, .filename]),
                       Data("#BIN#121034#|4711#$5A3B6C21#FOTO.JPG\r".utf8))
        XCTAssertEqual(header.encoded(fields: []), Data("#BIN#121034\r".utf8))
        XCTAssertEqual(AutoBINHeader(length: 0).encoded(), Data("#BIN#0\r".utf8))
    }

    func testEncodeParseRoundTrip() {
        let header = AutoBINHeader(length: 99, crc: 65535, timestamp: "00210000", filename: "a.b")
        let line = header.encoded(fields: [.crc, .timestamp, .filename])
        XCTAssertEqual(AutoBINHeader.parseLine(line.dropLast()), header)
    }

    func testRecognizer() {
        var recognizer = AutoBINHeader.Recognizer()
        for byte in bytes("#BIN#12#a") { XCTAssertEqual(recognizer.feed(byte), .incomplete) }
        XCTAssertEqual(recognizer.feed(0x0D), .complete)
        var bad = AutoBINHeader.Recognizer()
        XCTAssertEqual(bad.feed(UInt8(ascii: "#")), .incomplete)
        XCTAssertEqual(bad.feed(UInt8(ascii: "B")), .incomplete)
        XCTAssertEqual(bad.feed(UInt8(ascii: "X")), .invalid)
        XCTAssertEqual(bad.feed(UInt8(ascii: "#")), .invalid)
    }

    // MARK: file names

    func testSanitizedFilename() {
        let cases: [(String?, String)] = [
            ("FOTO.JPG", "FOTO.JPG"),
            ("C:\\DOWNLOAD\\FOTO.JPG", "FOTO.JPG"),
            ("/etc/passwd", "passwd"),
            ("../../x/y.jpg", "y.jpg"),
            ("..\\..\\evil.exe", "evil.exe"),
            (".hidden", "hidden"),
            ("...", "download.bin"),
            ("dir/", "download.bin"),
            ("", "download.bin"),
            (nil, "download.bin"),
            ("  spaced name.txt  ", "spaced name.txt"),
            ("a\u{07}b\u{1B}c.txt", "abc.txt"),
            ("what?<>|*.txt", "what_____.txt"),
            ("C:", "download.bin"),
        ]
        for (raw, expected) in cases {
            XCTAssertEqual(AutoBINHeader.sanitizedFilename(raw), expected, raw ?? "nil")
        }
    }

    func testSanitizedFilenameLengthKeepsExtension() {
        let name = String(repeating: "x", count: 100) + ".jpeg"
        let safe = AutoBINHeader.sanitizedFilename(name, maximumLength: 20)
        XCTAssertEqual(safe, String(repeating: "x", count: 15) + ".jpeg")
        XCTAssertEqual(AutoBINHeader.sanitizedFilename(String(repeating: "y", count: 80)).count, 64)
    }

}

/// Deterministic random numbers for tests.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
