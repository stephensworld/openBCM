// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Parsers for the terminal output of the mailbox.
///
/// They go by the layout of a line, never by its words: the words follow
/// the language the user chose on the mailbox. Lines that do not fit (list
/// headings, "no messages" notes) are skipped.
public enum Parsers {

    // MARK: Board list (`DIR BOARDS`)

    /// Each line holds a group, optionally followed by ` / ` and its sub-boards;
    /// every name is a link `d+NAME+-50`.
    public static func boards(_ page: PageText) -> [BoardGroup] {
        if page.source == .terminal { return terminalBoards(page) }
        var groups: [BoardGroup] = []
        for line in page.lines {
            // The newer web views put every group on one line, each in its
            // own `<span class="bgrp">`: one group per span.
            let spans = line.raw.components(separatedBy: "class=\"bgrp\"").dropFirst()
            if !spans.isEmpty {
                for span in spans {
                    let names = PageText.links(in: span).compactMap(boardName(ofLink:))
                    guard let first = names.first else { continue }
                    groups.append(BoardGroup(name: first, boards: Array(names.dropFirst())))
                }
                continue
            }
            let names = line.links.compactMap(boardName(ofLink:))
            guard !names.isEmpty else { continue }
            let continues = line.text.trimmingCharacters(in: .whitespaces).hasPrefix("/")
            if continues, var last = groups.popLast() {
                last.boards.append(contentsOf: names)
                groups.append(last)
            } else {
                groups.append(BoardGroup(name: names[0], boards: Array(names.dropFirst())))
            }
        }
        return groups
    }

    /// The board a `DIR <board>` link opens.
    private static func boardName(ofLink link: String) -> String? {
        guard let words = PageText.commandWords(ofLink: link), words.count >= 2,
              words[0].uppercased().hasPrefix("D") else { return nil }
        return words[1].uppercased()
    }

    // `DX       / DXNEWS`, continued as `         / MORE BOARDS`: only
    // board names (capitals, digits, `-`, `_`), headings have other characters.
    private static let boardWord = Pattern(#"^[A-Z0-9_-]+$"#)

    /// The board list as plain terminal text, without links.
    static func terminalBoards(_ page: PageText) -> [BoardGroup] {
        var groups: [BoardGroup] = []
        for line in page.lines {
            let text = line.text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            let continues = text.hasPrefix("/")
            let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            let head = continues ? [] : parts[0].split(separator: " ").map(String.init)
            let tail = (continues ? text.dropFirst() : (parts.count > 1 ? parts[1] : ""))
                .split(separator: " ").map(String.init)
            let names = head + tail
            guard !names.isEmpty, names.allSatisfy({ boardWord.match($0) != nil }) else { continue }
            if continues {
                guard var last = groups.popLast() else { continue }
                last.boards.append(contentsOf: names)
                groups.append(last)
            } else {
                guard head.count == 1 else { continue }
                groups.append(BoardGroup(name: head[0], boards: tail))
            }
        }
        return groups
    }

    // MARK: Erase answer

    /// The word every mailbox language puts into its erase confirmation
    /// (`Message will be erased.`, `Nachricht wird geloescht.`).
    private static let erasedWords = [
        "erased", "geloescht", "gelöscht", "gelescht", "glescht", "gleschd", "jeluesch",
        "gelaescht", "geleescht", "apagada", "borrado", "efface", "torolve", "obrisana",
        "cancellato", "gewist", "smazan", "zmazana", "skasowan", "brisano", "silindi",
    ]

    /// Did the mailbox confirm the erase? A refusal (`Permission denied.`,
    /// `No such message found.`) carries none of the words.
    public static func eraseConfirmed(_ text: String) -> Bool {
        let lower = text.lowercased()
        return erasedWords.contains { lower.contains($0) }
    }

    // MARK: Board statistics (`DIR BOARDS *`)

    // `VEREINE/FFL        999-999     1  14h`; empty boards end after the lifetime.
    private static let statLine = Pattern(
        #"^([A-Z0-9_/-]+)\s+\d+-\s*\d+(?:\s+(\d+)\s+(\d+[mhdy]))?\s*$"#)

    /// Message count and age of the newest message per board name.
    public static func boardStats(_ page: PageText) -> [String: BoardStat] {
        var stats: [String: BoardStat] = [:]
        for line in page.lines {
            guard let m = statLine.match(line.text) else { continue }
            let name = m[1].split(separator: "/").last.map(String.init) ?? m[1]
            stats[name] = BoardStat(count: Int(m[2]) ?? 0, age: m[3])
        }
        return stats
    }

    // MARK: Check (`CHECK`)

    // `     1 DL1XYZ > AMSAT.........2 05.12.26 WW        10  60 SO-50 Bahn`
    private static let checkLine = Pattern(
        #"^\s*(\d+)\s+(\S+)\s+>\s+([^\s.]+)\.*(\d+)\s+(\d\d\.\d\d\.\d\d)\s+(?:(\S+)\s+)?(\d+[kKmM]?)\s+(\d+) (.*)$"#)

    public static func check(_ page: PageText) -> [MessageSummary] {
        page.lines.compactMap { line in
            guard let m = checkLine.match(line.text) else { return nil }
            let board = PageText.readRef(in: line)?.board ?? m[3]
            let number = PageText.readRef(in: line)?.number ?? Int(m[4]) ?? 0
            return MessageSummary(
                ref: MessageRef(board: board, number: number),
                from: m[2].uppercased(), to: board.uppercased(), at: m[6],
                date: date(m[5]), subject: m[9].trimmingCharacters(in: .whitespaces),
                size: m[7], lifetime: Int(m[8]))
        }
    }

    // MARK: Board directory (`DIR <board>`)

    // `   1  DB1ABC > AMSAT    05.12.26    1 #60  @DL     ISS Ueberflug heute`
    private static let boardLine = Pattern(
        #"^\s*(\d+)(\S?)\s+(\S+)\s+>\s+(\S+)\s+(\d\d\.\d\d\.\d\d)\s+(\d+)\s+#(\d+)\s+@(\S*)\s?(.*)$"#)

    public static func boardDirectory(_ page: PageText) -> [MessageSummary] {
        page.lines.compactMap { line in
            guard let m = boardLine.match(line.text) else { return nil }
            let ref = PageText.readRef(in: line) ?? MessageRef(board: m[4], number: Int(m[1]) ?? 0)
            return MessageSummary(
                ref: ref, from: m[3].uppercased(), to: m[4].uppercased(), at: m[8],
                date: date(m[5]), subject: m[9].trimmingCharacters(in: .whitespaces),
                lines: Int(m[6]), lifetime: Int(m[7]))
        }
    }

    // MARK: Personal mailbox (`DIR`)

    // `   2) DL1XYZ 05.12.26 21:19    1 #999 @DB0TST Antwort von XYZ`
    private static let mailLine = Pattern(
        #"^\s*(\d+)(\S)\s*(\S+)\s+(\d\d\.\d\d\.\d\d)\s+(\d\d:\d\d)\s+(\d+)\s+#(\d+)\s+@(\S*)\s?(.*)$"#)

    /// - Parameter owner: callsign of the mailbox, used where a line has no link.
    public static func mailbox(_ page: PageText, owner: String) -> [MessageSummary] {
        page.lines.compactMap { line in
            guard let m = mailLine.match(line.text) else { return nil }
            let ref = PageText.readRef(in: line) ?? MessageRef(board: owner, number: Int(m[1]) ?? 0)
            return MessageSummary(
                ref: ref, from: m[3].uppercased(), to: owner.uppercased(), at: m[8],
                date: date(m[4]), time: m[5], subject: m[9].trimmingCharacters(in: .whitespaces),
                lines: Int(m[6]), lifetime: Int(m[7]),
                // `)` marks an unread mail; `R` read, other letters (forwarded,
                // held) are read as well.
                isRead: m[2] != ")")
        }
    }

    // MARK: Message (`READ <board> <number>`)

    // `DB1ABC > TEST     05.12.26 21:18z 2 Lines 74 Bytes #999 (0) @ ALL`
    private static let firstLine = Pattern(
        #"^(\S+)\s+>\s+(\S+)\s+(\d\d\.\d\d\.\d\d)\s+(\d\d:\d\d[A-Za-z]?)\s*(.*)$"#)
    private static let countPair = Pattern(#"^(\d+)\s+\S+\s+(\d+)\s+\S+"#)
    private static let lifetimeTag = Pattern(#"#(\d+)"#)
    private static let atTag = Pattern(#"@\s*(\S+)"#)
    private static let headerLine = Pattern(#"^([A-Za-z][A-Za-z0-9-]*)\s*:\s?(.*)$"#)
    private static let routingLine = Pattern(#"^R:\d{6}/\d{4}"#)

    public static func message(_ page: PageText, ref: MessageRef) -> Message? {
        // The box ends a message with its own navigation (`<BR><HR ...` or
        // `<BR><a href=...`); text of the message never starts with a raw tag.
        var lines = page.lines
        if page.source == .html,
           let end = lines.firstIndex(where: { $0.raw.uppercased().hasPrefix("<BR>") }) {
            lines = Array(lines[..<end])
        }
        // The binary part stands on its own line: as image or link on the
        // web page, as `*** #BIN#...` in the terminal (`READ -X`).
        var attachments: [Attachment] = []
        lines.removeAll { line in
            let found = page.source == .html ? attachment(in: line.raw) : terminalAttachment(in: line.text, ref: ref)
            guard let attachment = found else { return false }
            if !attachments.contains(attachment) { attachments.append(attachment) }
            return true
        }
        guard let startIndex = lines.firstIndex(where: { firstLine.match($0.text) != nil }),
              let first = firstLine.match(lines[startIndex].text) else { return nil }

        let rest = first[5]
        let counts = countPair.match(rest)
        var headers: [HeaderField] = []
        var index = startIndex + 1
        while index < lines.count {
            let text = lines[index].text
            if text.trimmingCharacters(in: .whitespaces).isEmpty { index += 1; break }
            if let first = text.first, first == " " || first == "\t", !headers.isEmpty {
                headers[headers.count - 1].value += " " + text.trimmingCharacters(in: .whitespaces)
            } else if let h = headerLine.match(text) {
                headers.append(HeaderField(name: h[1], value: h[2].trimmingCharacters(in: .whitespaces)))
            } else {
                break  // no header block: the text starts here
            }
            index += 1
        }

        // The mailbox stores lines with a trailing blank; trailing blanks carry nothing.
        var bodyLines = lines[index...].map { line -> String in
            var text = line.text
            while let last = text.last, last == " " || last == "\t" { text.removeLast() }
            return text
        }
        var routing: [String] = []
        while let line = bodyLines.first, routingLine.match(line) != nil {
            routing.append(line)
            bodyLines.removeFirst()
        }
        while let last = bodyLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            bodyLines.removeLast()
        }
        while let firstLine = bodyLines.first, firstLine.trimmingCharacters(in: .whitespaces).isEmpty {
            bodyLines.removeFirst()
        }

        func header(_ names: String...) -> String? {
            headers.first { h in names.contains { $0.caseInsensitiveCompare(h.name) == .orderedSame } }?.value
        }
        var senderName: String?
        if let from = header("From"), let open = from.lastIndex(of: "("), from.hasSuffix(")") {
            senderName = String(from[from.index(after: open)..<from.index(before: from.endIndex)])
        }
        return Message(
            ref: ref, from: first[1].uppercased(), to: first[2].uppercased(),
            at: atTag.match(rest)?[1] ?? "",
            date: date(first[3]), time: first[4],
            subject: header("Subj", "Subject") ?? "",
            bid: header("BID", "MID"), senderName: senderName,
            lines: counts.flatMap { Int($0[1]) }, bytes: counts.flatMap { Int($0[2]) },
            lifetime: lifetimeTag.match(rest).flatMap { Int($0[1]) },
            headers: headers, routing: routing,
            body: bodyLines.joined(separator: "\n"), attachments: attachments,
            boxLine: lines[startIndex].text.trimmingCharacters(in: .whitespaces))
    }

    // `<IMG SRC="/bread/x.jpg?read=WXCAM+1" ALT="x.jpg (112 kBytes)">`,
    // `7plus file: <A HREF="/bread/...">x.7pl</A> (3 kBytes) - parts`,
    // `Binary file: <A HREF="/bread/...">x.zip</A> (3 kBytes)`.
    private static let imageTag = Pattern(#"(?i)<img\s+src\s*=\s*"(/bread/[^"]+)""#)
    private static let fileLink = Pattern(#"(?i)(7plus file|binary file)\s*:\s*<a\s+href\s*=\s*"(/bread/[^"]+)""#)
    private static let sizeTag = Pattern(#"(?i)\((\d+)\s*kbytes\)"#)

    static func attachment(in raw: String) -> Attachment? {
        let kind: Attachment.Kind
        let path: String
        if let m = imageTag.match(raw) {
            kind = .image
            path = PageText.decodeEntities(m[1])
        } else if let m = fileLink.match(raw) {
            kind = m[1].lowercased().hasPrefix("7") ? .sevenPlus : .binary
            path = PageText.decodeEntities(m[2])
        } else {
            return nil
        }
        var name = String(path.dropFirst("/bread/".count))
        if let q = name.firstIndex(of: "?") { name = String(name[..<q]) }
        name = name.removingPercentEncoding ?? name
        return Attachment(name: name, path: path, kind: kind,
                          sizeKB: sizeTag.match(raw).flatMap { Int($0[1]) })
    }

    /// Path prefix of binary parts that come over the terminal as AutoBIN:
    /// `autobin:WXCAM/1/webcam.jpg` (board, number, file name).
    public static let autoBINPrefix = "autobin:"

    // `*** #BIN#677#|16535#webcam.jpg`: what `READ -X` shows instead of
    // the binary part.
    private static let binLine = Pattern(#"^\*\*\* (#BIN#\d+.*?)\s*$"#)

    static func terminalAttachment(in text: String, ref: MessageRef) -> Attachment? {
        guard let m = binLine.match(text),
              let header = AutoBINHeader.parseLine(Array(m[1].utf8)) else { return nil }
        let name = header.filename.map { AutoBINHeader.sanitizedFilename($0) } ?? "datei.bin"
        let ext = (name as NSString).pathExtension.lowercased()
        let kind: Attachment.Kind = ["jpg", "jpeg", "png", "gif", "bmp", "webp", "heic"].contains(ext) ? .image : .binary
        return Attachment(name: name, path: "\(autoBINPrefix)\(ref.board)/\(ref.number)/\(name)", kind: kind,
                          sizeKB: (header.length + 1023) / 1024)
    }

    /// Board and number of an AutoBIN path made by ``terminalAttachment(in:ref:)``.
    public static func autoBINRef(_ path: String) -> MessageRef? {
        guard path.hasPrefix(autoBINPrefix) else { return nil }
        let parts = path.dropFirst(autoBINPrefix.count).split(separator: "/", maxSplits: 2)
        guard parts.count >= 2, let number = Int(parts[1]) else { return nil }
        return MessageRef(board: String(parts[0]), number: number)
    }

    // MARK: Send (`/sendok`)

    // `1 lines stored for DL1XYZ @ DB0TST (3)` (English) or
    // `1 Zeilen fuer DF4JH @ DB0FFL (4) gespeichert.` (German): in every
    // language a count first, then the new number in parentheses, maybe
    // followed by a word.
    private static let storedLine = Pattern(#"^\s*\d+\s.*\((\d+)\)[^()]*$"#)

    // "No message stored." in the mailbox languages (messages.* line 12).
    private static let refusals = [
        "no message stored", "keine nachricht abgespeichert", "kenn nochricht abgschbeicherd",
        "kaeae nochricht abgschbeicherd", "koi brieafle abgspeichert", "nix obgspeichat",
        "neischt ofgespaeichert", "schaad, isch han nix fuer desch", "message non enregistre",
        "nessun messaggio memorizzato", "ningun mensaje memorizado", "nenhuma mensagem registada",
        "geen bericht gesaved", "brak zapisanych informacji", "brez sporocil", "poruka nije upisana",
        "sprava nie je ulozena", "zprava neni ulozena", "nincs uzenet eltarolva",
    ]

    /// Reads the answer to `POST /sendok`. Only a clear confirmation counts
    /// as stored, only a known "nothing stored" as refused.
    public static func sendResult(_ page: PageText) -> SendResult {
        let text = page.lines.map(\.text).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let joined = text.joined(separator: "\n")
        for line in text.reversed() {
            if let m = storedLine.match(line) {
                return SendResult(number: Int(m[1]), outcome: .stored, text: joined)
            }
        }
        let lower = joined.lowercased()
            .folding(options: [.diacriticInsensitive], locale: nil)
        let refused = refusals.contains { lower.contains($0) }
        return SendResult(number: nil, outcome: refused ? .refused : .unclear, text: joined)
    }

    // MARK: Guest login

    // `You can log in as user 'GAST' with password 'gast' for read-only access!`
    private static let guestHint = Pattern(#"user\s+'([^']+)'\s+with\s+password\s+'([^']*)'"#)

    /// Guest login named on the 401 page of mailboxes with a guest account.
    public static func guestLogin(_ html: String) -> (callsign: String, password: String)? {
        guard let m = guestHint.match(PageText.plain(html)) else { return nil }
        return (m[1], m[2])
    }

    // MARK: Helpers

    /// `05.12.26` as midnight UTC of that day.
    static func date(_ s: String) -> Date? {
        let parts = s.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var c = DateComponents()
        c.day = parts[0]
        c.month = parts[1]
        c.year = parts[2] < 80 ? 2000 + parts[2] : 1900 + parts[2]
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: c)
    }
}

/// Small wrapper around `NSRegularExpression` returning capture groups as strings.
struct Pattern: @unchecked Sendable {
    private let regex: NSRegularExpression

    init(_ pattern: String) {
        regex = try! NSRegularExpression(pattern: pattern)
    }

    struct Match {
        fileprivate let groups: [String]
        subscript(i: Int) -> String { i < groups.count ? groups[i] : "" }
    }

    func match(_ s: String) -> Match? {
        let ns = s as NSString
        guard let m = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var groups: [String] = []
        for i in 0..<m.numberOfRanges {
            let r = m.range(at: i)
            groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
        }
        return Match(groups: groups)
    }
}
