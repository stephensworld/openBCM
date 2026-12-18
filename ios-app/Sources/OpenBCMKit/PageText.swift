// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Turns a page of the mailbox's web interface into the lines of terminal
/// text it carries.
///
/// The mailbox runs the command and writes its terminal output into a
/// `<pre>` block. It escapes `<` and `>` of the text (not always `&`) and
/// adds links to message numbers and boards. Each line is kept both raw
/// (to read the links) and as plain text.
public struct PageText: Sendable {
    public struct Line: Sendable {
        /// The line as sent, with tags and entities.
        public var raw: String
        /// The line without tags, entities decoded.
        public var text: String
        /// Targets of the links on this line, in order.
        public var links: [String]
    }

    /// Where the lines come from.
    public enum Source: Sendable {
        /// A page of the web interface: lines may carry tags and links.
        case html
        /// Plain terminal output (AX.25 or telnet): no tags, no links.
        case terminal
    }

    public var lines: [Line]
    public var source: Source = .html

    /// Text of all lines, joined with newlines.
    public var text: String { lines.map(\.text).joined(separator: "\n") }

    public init(data: Data) {
        self.init(html: TextDecoding.decodeLines(data))
    }

    public init(html: String) {
        let block = PageText.preBlock(in: html)
        let normalized = block.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map { raw in
            let raw = String(raw)
            return Line(raw: raw, text: PageText.plain(raw), links: PageText.links(in: raw))
        }
        // Drop the empty first line right after `<pre>`.
        while let first = lines.first, first.text.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }
    }

    /// Terminal output as received over a connected link: line ends CR,
    /// LF or CR LF; text kept exactly, `<` and `&` included.
    public init(terminal data: Data) {
        self.init(terminalText: TextDecoding.decodeTerminal(data))
    }

    public init(terminalText text: String) {
        source = .terminal
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map { raw in
            let text = String(raw.filter { $0 != "\u{0}" })
            return Line(raw: text, text: text, links: [])
        }
        while let first = lines.first, first.text.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }
    }

    /// Content of the terminal block: from the first `<pre` (after its `>`)
    /// to the last `</pre>`. Pages without such a block yield all their text.
    static func preBlock(in html: String) -> String {
        guard let open = html.range(of: "<pre", options: .caseInsensitive),
              let openEnd = html.range(of: ">", range: open.upperBound..<html.endIndex)
        else { return html }
        let rest = openEnd.upperBound..<html.endIndex
        if let close = html.range(of: "</pre>", options: [.caseInsensitive, .backwards], range: rest) {
            return String(html[openEnd.upperBound..<close.lowerBound])
        }
        return String(html[rest])
    }

    /// Removes tags and decodes entities.
    static func plain(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        var inTag = false
        for ch in raw {
            if inTag {
                if ch == ">" { inTag = false }
            } else if ch == "<" {
                inTag = true
            } else {
                out.append(ch)
            }
        }
        return decodeEntities(out)
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if ch == "&", let semi = s[i...].prefix(10).firstIndex(of: ";") {
                let name = s[s.index(after: i)..<semi]
                if let decoded = entity(String(name)) {
                    out.append(decoded)
                    i = s.index(after: semi)
                    continue
                }
            }
            out.append(ch)
            i = s.index(after: i)
        }
        return out
    }

    private static func entity(_ name: String) -> Character? {
        switch name.lowercased() {
        case "lt": return "<"
        case "gt": return ">"
        case "amp": return "&"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        default:
            if name.hasPrefix("#x") || name.hasPrefix("#X"), let v = UInt32(name.dropFirst(2), radix: 16),
               let u = Unicode.Scalar(v) { return Character(u) }
            if name.hasPrefix("#"), let v = UInt32(name.dropFirst()), let u = Unicode.Scalar(v) {
                return Character(u)
            }
            return nil
        }
    }

    /// `href` targets of the links on a raw line.
    static func links(in raw: String) -> [String] {
        var result: [String] = []
        var search = raw.startIndex..<raw.endIndex
        while let r = raw.range(of: "href=\"", options: .caseInsensitive, range: search) {
            guard let end = raw[r.upperBound...].firstIndex(of: "\"") else { break }
            result.append(decodeEntities(String(raw[r.upperBound..<end])))
            search = raw.index(after: end)..<raw.endIndex
        }
        return result
    }

    /// The mailbox command carried by a link such as `/cmd?cmd=READ+AMSAT+2`,
    /// as words (`["READ", "AMSAT", "2"]`).
    static func commandWords(ofLink link: String) -> [String]? {
        guard let q = link.range(of: "cmd=") else { return nil }
        var value = String(link[q.upperBound...])
        if let amp = value.firstIndex(of: "&") { value = String(value[..<amp]) }
        value = value.replacingOccurrences(of: "+", with: " ")
        value = value.removingPercentEncoding ?? value
        return value.split(separator: " ").map(String.init)
    }

    /// The message a `READ` link on this line points to.
    static func readRef(in line: Line) -> MessageRef? {
        for link in line.links {
            guard let words = commandWords(ofLink: link), words.count >= 3,
                  words[0].uppercased().hasPrefix("R"),
                  let number = Int(words[2]) else { continue }
            return MessageRef(board: words[1], number: number)
        }
        return nil
    }
}

/// Decoding of the bytes the mailbox sends. Text is stored as it arrived:
/// mostly ISO 8859-1, newer messages often UTF-8, all without a charset.
public enum TextDecoding {
    /// Text as ISO 8859-1 bytes, the way mailboxes and classic terminals
    /// expect it. Characters beyond it are spelled in ASCII where that is
    /// usual (`€` → `EUR`, typographic quotes and dashes), else `?`.
    public static func latin1(_ text: String) -> [UInt8] {
        var bytes: [UInt8] = []
        // "a" + combining diaeresis (pasted text) → "ä".
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar.value < 0x100 {
                bytes.append(UInt8(scalar.value))
                continue
            }
            let ascii: String
            switch scalar {
            case "\u{20AC}": ascii = "EUR"
            case "\u{2018}", "\u{2019}", "\u{201A}", "\u{2032}": ascii = "'"
            case "\u{201C}", "\u{201D}", "\u{201E}", "\u{2033}": ascii = "\""
            case "\u{2013}", "\u{2014}", "\u{2212}": ascii = "-"
            case "\u{2026}": ascii = "..."
            case "\u{2022}": ascii = "*"
            case "\u{202F}", "\u{2009}": ascii = " "
            default:
                // Letters with marks that ISO 8859-1 lacks: without the mark.
                let base = String(scalar).folding(options: .diacriticInsensitive, locale: nil)
                ascii = base.unicodeScalars.allSatisfy { $0.value < 0x80 } && !base.isEmpty ? base : "?"
            }
            bytes.append(contentsOf: ascii.utf8)
        }
        return bytes
    }

    public static func decode(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        // Byte for byte as Windows-1252 (ISO 8859-1 plus the € and quotes
        // some programs put into 0x80...0x9F). Done by hand: not every
        // Foundation knows these encodings.
        var scalars = String.UnicodeScalarView()
        for byte in data {
            if (0x80...0x9F).contains(byte), let mapped = cp1252[Int(byte - 0x80)] {
                scalars.append(mapped)
            } else {
                scalars.append(Unicode.Scalar(byte))
            }
        }
        return String(scalars)
    }

    private static let cp1252: [Unicode.Scalar?] = [
        "\u{20AC}", nil, "\u{201A}", "\u{0192}", "\u{201E}", "\u{2026}", "\u{2020}", "\u{2021}",
        "\u{02C6}", "\u{2030}", "\u{0160}", "\u{2039}", "\u{0152}", nil, "\u{017D}", nil,
        nil, "\u{2018}", "\u{2019}", "\u{201C}", "\u{201D}", "\u{2022}", "\u{2013}", "\u{2014}",
        "\u{02DC}", "\u{2122}", "\u{0161}", "\u{203A}", "\u{0153}", nil, "\u{017E}", "\u{0178}",
    ]

    /// Terminal output, line by line: UTF-8, else CP437 where a line looks
    /// like DOS text (the web interface converts that, the terminal sends
    /// it as stored), else Windows-1252.
    public static func decodeTerminal(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        var out = ""
        var start = data.startIndex
        func flush(_ end: Data.Index) {
            let line = Data(data[start..<end])
            out += looksLikeCP437(line) ? decodeCP437(line) : decode(line)
        }
        for i in data.indices where data[i] == 0x0A || data[i] == 0x0D {
            flush(data.index(after: i))
            start = data.index(after: i)
        }
        if start < data.endIndex { flush(data.endIndex) }
        return out
    }

    /// German letters of CP437 (ä ö ü Ä Ö Ü ß) outnumber letters of
    /// ISO 8859-1. A byte counts only next to an ASCII letter, as letters in
    /// words are; 0x84 and 0x94 (also „ and ” in Windows-1252) only between
    /// two letters; 0xE1 (ß, but á in ISO 8859-1) only along with another
    /// CP437 umlaut. Every ISO 8859-1 letter (0xC0...0xFF) counts against.
    static func looksLikeCP437(_ line: Data) -> Bool {
        if String(data: line, encoding: .utf8) != nil { return false }
        let bytes = [UInt8](line)
        func letter(_ i: Int) -> Bool {
            guard bytes.indices.contains(i) else { return false }
            let b = bytes[i] | 0x20
            return b >= 0x61 && b <= 0x7A
        }
        var dos = 0, sharpS = 0, latin = 0
        for (i, b) in bytes.enumerated() where b >= 0x80 {
            let before = letter(i - 1), after = letter(i + 1)
            switch b {
            case 0x84, 0x94: if before && after { dos += 1 }
            case 0x81, 0x8E, 0x99, 0x9A: if before || after { dos += 1 }
            case 0xE1: if before || after { sharpS += 1 }
            case 0xC0...0xFF: if before || after { latin += 1 }
            default: break
            }
        }
        guard dos > 0 else { return false }
        return dos + sharpS > latin
    }

    static func decodeCP437(_ data: Data) -> String {
        var scalars = String.UnicodeScalarView()
        for byte in data {
            scalars.append(byte < 0x80 ? Unicode.Scalar(byte) : cp437High[Int(byte - 0x80)])
        }
        return String(scalars)
    }

    /// CP437 0x80...0xFF.
    private static let cp437High: [Unicode.Scalar] = Array(
        "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u{00A0}".unicodeScalars)

    /// Decodes each line on its own (UTF-8, CP437 or Windows-1252): mixed messages (an ISO 8859-1 header
    /// with a UTF-8 text) are common after forwarding.
    public static func decodeLines(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        var out = ""
        var start = data.startIndex
        // CR as well: over AX.25 lines end with CR alone.
        // Messages written in DOS terminals arrive as CP437: the mailbox
        // passes them on unconverted, over the web too.
        func line(_ d: Data) -> String { looksLikeCP437(d) ? decodeCP437(d) : decode(d) }
        for i in data.indices where data[i] == 0x0A || data[i] == 0x0D {
            out += line(Data(data[start...i]))
            start = data.index(after: i)
        }
        if start < data.endIndex { out += line(Data(data[start...])) }
        return out
    }
}
