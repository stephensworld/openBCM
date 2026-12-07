// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One line of the mailbox's user search (`U -a`, `U c=DB1`).
public struct UserSummary: Hashable, Sendable, Identifiable {
    public var call: String
    /// Home mailbox; `@` set by the user, `?` guessed by the mailbox.
    public var mybbs: String
    public var name: String
    public var qth: String
    public var zip: String
    public var logins: Int?
    /// Time since the last login as the mailbox says it: `5s`, `40m`, `37h`, `12d`.
    public var lastLogin: String
    public var via: String
    /// `PTHRSUNAFS` flags, e.g. `012000000`, then the language.
    public var flags: String

    public var id: String { call }

    /// Has a login password (P = 1).
    public var hasPassword: Bool { flag(0) == "1" }
    /// Has a TTY password (T = 1).
    public var hasTTYPassword: Bool { flag(1) == "1" }
    /// Status: 0 normal, 1 no quota, 2 locked.
    public var status: Int { Int(String(flag(4) ?? "0")) ?? 0 }

    private func flag(_ i: Int) -> Character? {
        let chars = Array(flags)
        return i < chars.count ? chars[i] : nil
    }

    public init(call: String, mybbs: String = "", name: String = "", qth: String = "", zip: String = "",
                logins: Int? = nil, lastLogin: String = "", via: String = "", flags: String = "") {
        self.call = call
        self.mybbs = mybbs
        self.name = name
        self.qth = qth
        self.zip = zip
        self.logins = logins
        self.lastLogin = lastLogin
        self.via = via
        self.flags = flags
    }
}

/// The result of a user search.
public struct UserSearch: Sendable, Equatable {
    public var users: [UserSummary]
    /// Users in the mailbox's database.
    public var total: Int?
    /// Users that match.
    public var found: Int?
}

/// One setting of a user as `A <call>` shows it, with its ALTER code.
public struct UserSetting: Hashable, Sendable, Identifiable {
    /// The mailbox's own label, in its language (`Name`, `Heimat-MYBBS`).
    public var label: String
    /// The ALTER/SETU code (`N`, `F`, `QT`, `ST`).
    public var code: String
    public var value: String

    public var id: String { code }
}

/// What `A <call>` shows about a user.
public struct UserDetails: Sendable, Equatable {
    public var call: String
    public var settings: [UserSetting]
    /// Lines without a code: last login, counters.
    public var info: [String]

    public func value(_ code: String) -> String? {
        settings.first { $0.code == code }?.value
    }
}

extension Parsers {
    /// `U` output: a header line `Call   Mybbs   Name ...`, one line per
    /// user, then `5 Benutzer, 4 gefunden.` (or the same in English).
    public static func users(_ text: String) -> UserSearch {
        let lines = text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        var users: [UserSummary] = []
        var total: Int?
        var found: Int?
        var columns: [String: Int]?
        for line in lines {
            let words = line.split(separator: " ")
            if words.first == "Call", words.count > 2, words[1] == "Mybbs" {
                var cols: [String: Int] = [:]
                for name in ["Name", "QTH", "ZIP", "Logs"] {
                    if let r = line.range(of: name) { cols[name] = line.distance(from: line.startIndex, to: r.lowerBound) }
                }
                columns = cols
                continue
            }
            if let m = countPattern.match(line) {
                total = Int(m[1])
                found = Int(m[2])
                continue
            }
            guard let cols = columns, words.count >= 6,
                  let first = words.first, first.count >= 3, first.count <= 9,
                  first.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber || $0 == "-") }),
                  first.contains(where: \.isNumber) || first.count >= 3
            else { continue }
            let chars = Array(line)
            func slice(_ from: Int?, _ to: Int?) -> String {
                guard let from, from < chars.count else { return "" }
                let end = min(to ?? chars.count, chars.count)
                return end > from ? String(chars[from..<end]).trimmingCharacters(in: .whitespaces) : ""
            }
            // From the right: flags, via, last login, number of logins.
            let tail = Array(words.suffix(4))
            users.append(UserSummary(
                call: String(first),
                mybbs: String(words[1]),
                name: slice(cols["Name"], cols["QTH"]),
                qth: slice(cols["QTH"], cols["ZIP"]),
                zip: slice(cols["ZIP"], cols["Logs"]).split(separator: " ").first.map(String.init) ?? "",
                logins: Int(tail[0]),
                lastLogin: String(tail[1]),
                via: String(tail[2]),
                flags: String(tail[3])))
        }
        return UserSearch(users: users, total: total, found: found)
    }

    // `5 Benutzer, 4 gefunden.` / `5 users, 4 found.`
    private static let countPattern = Pattern(#"^\s*(\d+)\s+\S+,\s+(\d+)\s+\S+\.?\s*$"#)

    /// `A <call>` as sysop: lines like `Name...........(A N).Max`, two per
    /// line in places. Nil if the mailbox does not know the user.
    public static func userDetails(_ text: String, call: String) -> UserDetails? {
        var settings: [UserSetting] = []
        var info: [String] = []
        for raw in text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            var rest = Substring(line)
            var any = false
            while let open = rest.range(of: "(A ") {
                guard let close = rest[open.upperBound...].firstIndex(of: ")") else { break }
                let code = String(rest[open.upperBound..<close])
                guard !code.isEmpty, code.allSatisfy({ $0.isUppercase }) else { break }
                let label = rest[..<open.lowerBound]
                    .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                var after = rest[rest.index(after: close)...]
                if after.first == "." { after = after.dropFirst() }
                // The value ends at a run of two or more spaces (next column).
                let end = after.range(of: "  ")?.lowerBound ?? after.endIndex
                let value = after[..<end].trimmingCharacters(in: .whitespaces)
                settings.append(UserSetting(label: String(label), code: code, value: value))
                any = true
                rest = after[end...].drop(while: { $0 == " " })
            }
            if any {
                let leftover = rest.trimmingCharacters(in: .whitespaces)
                if leftover.contains("..") { info.append(leftover) }
            } else if settings.isEmpty {
                continue // heading before the settings
            } else if line.contains("...") || line.first?.isLetter == true {
                info.append(line)
            }
        }
        guard !settings.isEmpty else { return nil }
        return UserDetails(call: call.uppercased(), settings: settings,
                           info: info.filter { !isPrompt($0) })
    }

    /// The sysop's callsign from `INFO`: `Sysop:       DB1ABC (Max Muster)`.
    public static func sysopCall(_ text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            if words.count >= 2, words[0] == "Sysop:" {
                let call = String(words[1]).uppercased()
                if call.contains(where: \.isNumber), call.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) { return call }
            }
        }
        return nil
    }

    /// Menu and prompt lines a terminal link may leave at the end.
    private static func isPrompt(_ line: String) -> Bool {
        line.hasSuffix(">") || line.hasPrefix("Help ") || line.hasPrefix("Hilfe ")
    }
}
