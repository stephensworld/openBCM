// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// How a terminal session talks to the mailbox.
public struct TerminalConfiguration: Sendable, Hashable {
    /// Typed at a `login:` prompt (telnet). Over AX.25 the mailbox takes the
    /// callsign from the link and asks nothing.
    public var loginCallsign: String?
    /// Answers the mailbox's password challenge (`DB0ABC>  3 1 4 5 2`: the
    /// characters at these positions). Most users over radio never get one.
    public var password: String?
    /// A line ending with this, without line end, is the mailbox's prompt
    /// (`(DB1ABC)-->`).
    public var promptSuffix: String
    /// The prompt counts once nothing more came for this long (a line of
    /// text split between two frames can end the same way for a moment).
    public var promptSettle: TimeInterval
    /// Any other line ending with `>` and without line end counts as prompt
    /// after this long without data (for a prompt the user changed).
    public var quietPrompt: TimeInterval
    /// Up to the first prompt.
    public var loginTimeout: TimeInterval
    /// A command fails after this long without any data from the mailbox.
    public var responseTimeout: TimeInterval
    /// The mailbox sends CR LF at line ends, also after an AutoBIN header
    /// (telnet); over AX.25 it is CR alone.
    public var telnetLineEnds: Bool
    /// Larger binary parts are refused.
    public var maximumFileSize: Int

    public init(loginCallsign: String? = nil, password: String? = nil, promptSuffix: String = "-->",
                promptSettle: TimeInterval = 0.3, quietPrompt: TimeInterval = 5,
                loginTimeout: TimeInterval = 90, responseTimeout: TimeInterval = 90,
                telnetLineEnds: Bool = false, maximumFileSize: Int = 8 * 1024 * 1024) {
        self.loginCallsign = loginCallsign
        self.password = password
        self.promptSuffix = promptSuffix
        self.promptSettle = promptSettle
        self.quietPrompt = quietPrompt
        self.loginTimeout = loginTimeout
        self.responseTimeout = responseTimeout
        self.telnetLineEnds = telnetLineEnds
        self.maximumFileSize = maximumFileSize
    }
}

/// How the mailbox checks the sysop password (`passwd.bcm`: line 1 for
/// `SYSOP`, line 2 for `MD2`, line 3 for `MD5`).
public enum SysopMethod: String, Sendable, Hashable, Codable, CaseIterable {
    /// `SYSOP`: five positions, answered with the characters there.
    case baycom
    case md2
    case md5

    var command: String {
        switch self {
        case .baycom: return "SYSOP"
        case .md2: return "MD2"
        case .md5: return "MD5"
        }
    }

    /// The answer to the mailbox's challenge line (`DB0ABC>  3 1 4 5 2` or
    /// `DB0ABC> [1234567890]`), or nil if the line is no challenge.
    public func answer(to line: String, password: String) -> String? {
        switch self {
        case .baycom:
            guard let positions = TerminalCore.challenge(line) else { return nil }
            let chars = Array(password)
            return String(positions.map { $0 >= 1 && $0 <= chars.count ? chars[$0 - 1] : "x" })
        case .md2, .md5:
            guard let digits = TerminalCore.mdChallenge(line) else { return nil }
            let input = Array((digits + password).utf8)
            return self == .md2 ? MD2.hex(input) : MD5.hex(input)
        }
    }
}

/// One thing to do at the mailbox's prompt.
public enum TerminalRequest: Sendable, Hashable {
    /// Asks for sysop rights (`SYSOP`, `MD2`, `MD5`) and answers the
    /// challenge with the password. Whether the mailbox took it, it does
    /// not say: check afterwards (``TerminalClient``).
    case sysop(SysopMethod, password: String)
    /// A command; its output up to the next prompt. With `binary`, an
    /// AutoBIN part in the output is received (otherwise refused).
    case command(String, binary: Bool)
    /// `SEND <to> [#lifetime]`, the subject at the mailbox's question,
    /// the text and `NNNN`.
    case send(to: String, subject: String, text: String, lifetime: Int?)
}

/// A binary part received with AutoBIN.
public struct ReceivedFile: Sendable, Hashable {
    public var name: String?
    public var data: Data
    /// Set once all data arrived.
    public var result: AutoBINReceiveResult?
    public var failure: FileTransferFailure?

    public var isComplete: Bool { result != nil && failure == nil }
}

/// What the mailbox answered to a request.
public struct TerminalReply: Sendable, Hashable {
    /// The output up to the prompt, without the prompt line and the
    /// mailbox's menu line before it. For `send`, only what came after the
    /// text (the confirmation), unless ``sendRefused``.
    public var text: Data
    public var file: ReceivedFile?
    /// `send`: the mailbox came back to its prompt instead of asking for the
    /// subject; nothing was stored. ``text`` holds its words.
    public var sendRefused: Bool

    public init(text: Data, file: ReceivedFile? = nil, sendRefused: Bool = false) {
        self.text = text
        self.file = file
        self.sendRefused = sendRefused
    }
}

/// The dialog with an OpenBCM mailbox over a connected byte stream, as a
/// pure state machine: inputs are the bytes received, the time and the
/// requests; outputs are bytes to send and results. The host owns the
/// stream and a timer (``TerminalSession``).
///
/// - Login: answers `login:` with the callsign (telnet) and a password
///   challenge if a password is set, and waits for the first prompt.
/// - Commands run one at a time; their output is collected up to the next
///   prompt. The mailbox's page prompt `+?>` is answered with `C`
///   (continue to the end of this output), so the user's `ALTER LINES`
///   setting does not matter and is not changed.
/// - AutoBIN parts are received when asked for, otherwise refused (`#NO#`).
public struct TerminalCore: Sendable {
    public enum Input: Sendable {
        /// The stream is open; the mailbox's greeting follows.
        case linkUp(now: Date)
        case received(Data, now: Date)
        case tick(now: Date)
        /// Start a request; only when ``isReady``.
        case start(TerminalRequest, now: Date)
        /// The stream ended.
        case linkDown(BoxError?)
    }

    public enum Effect: Sendable, Equatable {
        case send(Data)
        /// Logged in, at the first prompt; carries the greeting.
        case ready(greeting: Data)
        case finished(TerminalReply)
        /// The login or the running request failed. After a login failure
        /// the stream should be closed.
        case failed(BoxError)
    }

    private enum Step: Sendable {
        case output
        /// `send`: waiting for the subject question.
        case subject
        /// `send`: text sent, waiting for the confirmation and the prompt.
        case stored
        /// `sysop`: waiting for the challenge line.
        case challenge
    }

    private struct Job: Sendable {
        var request: TerminalRequest
        var step: Step
        var binary: Bool
        /// Where the answer to `send` starts in the text.
        var replyStart = 0
        var detector: AutoBINDetector?
        var receiver: AutoBINReceiver?
        var file: ReceivedFile?
        /// Telnet: the LF after the header's CR is not data.
        var dropLineFeed = false
        /// `sysop`: lines of the text before this index were looked at.
        var scanned = 0
    }

    private enum Phase: Sendable {
        case down
        case login
        case idle
        case job(Job)
    }

    public let configuration: TerminalConfiguration
    private var phase: Phase = .down
    /// Text of the greeting or of the running request.
    private var text: [UInt8] = []
    /// Lines of `text` before this index were looked at (login).
    private var scanned = 0
    private var lastData = Date.distantPast
    private var started = Date.distantPast
    private var loginSent = false
    private var passwordLineSent = false
    private var challengeAnswered = false
    /// The mailbox's menu line before its prompt (help level 1 and 2),
    /// learned from the greeting.
    public private(set) var menuLine: String?
    /// The first prompt ended with ``TerminalConfiguration/promptSuffix``:
    /// other lines ending with `>` are then never taken for the prompt (a
    /// list line split after its `>`, with a pause on a slow path).
    public private(set) var hasStandardPrompt = false
    /// The mailbox prompt as seen after login, digits left out (a prompt
    /// may show the time).
    private var loginPrompt: String?

    public init(configuration: TerminalConfiguration = TerminalConfiguration()) {
        self.configuration = configuration
    }

    /// At the prompt, ready for a request.
    public var isReady: Bool {
        if case .idle = phase { return true }
        return false
    }

    public var isUp: Bool {
        if case .down = phase { return false }
        return true
    }

    // MARK: Inputs

    public mutating func handle(_ input: Input) -> [Effect] {
        var out: [Effect] = []
        switch input {
        case let .linkUp(now):
            phase = .login
            text = []
            scanned = 0
            lastData = now
            started = now
            loginSent = false
            passwordLineSent = false
            challengeAnswered = false
        case let .received(data, now):
            receive(data, now: now, &out)
        case let .tick(now):
            tick(now: now, &out)
        case let .start(request, now):
            start(request, now: now, &out)
        case let .linkDown(error):
            linkDown(error, &out)
        }
        return out
    }

    private mutating func start(_ request: TerminalRequest, now: Date, _ out: inout [Effect]) {
        guard case .idle = phase else {
            out.append(.failed(.unexpected("Die Mailbox ist noch beschäftigt.")))
            return
        }
        text = []
        lastData = now
        started = now
        switch request {
        case let .command(command, binary):
            var job = Job(request: request, step: .output, binary: binary)
            job.detector = AutoBINDetector(atLineStart: true)
            phase = .job(job)
            out.append(.send(Self.line(command)))
        case let .sysop(method, _):
            phase = .job(Job(request: request, step: .challenge, binary: false))
            out.append(.send(Self.line(method.command)))
        case let .send(to, _, _, lifetime):
            phase = .job(Job(request: request, step: .subject, binary: false))
            var command = "SEND \(to)"
            if let lifetime { command += " #\(lifetime)" }
            out.append(.send(Self.line(command)))
        }
    }

    private mutating func linkDown(_ error: BoxError?, _ out: inout [Effect]) {
        switch phase {
        case .down:
            return
        case .login:
            out.append(.failed(error ?? .cannotConnect("Die Mailbox hat die Verbindung getrennt.")))
        case .idle:
            break
        case let .job(job):
            if job.step == .stored {
                // The text went out: it may be stored.
                out.append(.failed(.connectionLost(error.map(Self.describe) ?? "Verbindung beim Senden abgebrochen.")))
            } else if job.step == .subject {
                // Nothing but the SEND command went out.
                out.append(.failed(.cannotConnect(error.map(Self.describe) ?? "Die Mailbox hat die Verbindung getrennt.")))
            } else if let file = job.file, file.isComplete {
                out.append(.finished(TerminalReply(text: Data(text), file: file)))
            } else {
                out.append(.failed(error ?? .connectionLost("Die Mailbox hat die Verbindung getrennt.")))
            }
        }
        phase = .down
        text = []
    }

    // MARK: Receiving

    private mutating func receive(_ data: Data, now: Date, _ out: inout [Effect]) {
        guard !data.isEmpty else { return }
        lastData = now
        switch phase {
        case .down, .idle:
            // Nothing asked: a broadcast or a late line; dropped.
            return
        case .login:
            appendText(data, now: now, &out)
        case var .job(job):
            if job.detector == nil {
                phase = .job(job)
                appendText(data, now: now, &out)
            } else {
                receiveWithDetector(data, now: now, job: &job, &out)
            }
        }
    }

    /// Output of a command: text, or an AutoBIN part within it.
    private mutating func receiveWithDetector(_ data: Data, now: Date, job: inout Job, _ out: inout [Effect]) {
        var data = data
        if job.dropLineFeed {
            job.dropLineFeed = false
            if data.first == 0x0A { data = data.dropFirst() }
            guard !data.isEmpty else {
                phase = .job(job)
                return
            }
        }
        if var receiver = job.receiver {
            let effects = receiver.handle(.received(data, now: now))
            job.receiver = receiver
            handleReceiver(effects, now: now, job: &job, &out)
            return
        }
        guard var detector = job.detector else { return }
        let output = detector.receive(data, now: now)
        job.detector = detector
        phase = .job(job)
        if !output.text.isEmpty { appendText(output.text, now: now, &out) }
        guard let detection = output.detection else { return }
        // A prompt candidate cannot come before a header.
        guard case var .job(current) = phase else { return }
        var remainder = detection.remainder
        if configuration.telnetLineEnds {
            if remainder.isEmpty {
                current.dropLineFeed = true
            } else if remainder.first == 0x0A {
                remainder = remainder.dropFirst()
            }
        }
        guard current.binary else {
            // Not asked for: the mailbox gives up on `#NO#` and goes on with text.
            out.append(.send(Data("#NO#\r".utf8)))
            current.detector?.reset(atLineStart: true)
            phase = .job(current)
            if !remainder.isEmpty { receive(Data(remainder), now: now, &out) }
            return
        }
        var receiver = AutoBINReceiver(header: detection.header,
                                       configuration: .init(maximumLength: configuration.maximumFileSize))
        current.file = ReceivedFile(name: detection.header.filename, data: Data())
        let effects = receiver.start(now: now)
        current.receiver = receiver
        handleReceiver(effects, now: now, job: &current, &out)
        if !remainder.isEmpty, case .job = phase {
            receive(Data(remainder), now: now, &out)
        }
    }

    private mutating func handleReceiver(_ effects: [AutoBINReceiver.Effect], now: Date, job: inout Job,
                                         _ out: inout [Effect]) {
        var passThrough = Data()
        for effect in effects {
            switch effect {
            case let .send(data):
                out.append(.send(data))
            case let .store(data):
                job.file?.data.append(data)
            case .discardStorage:
                job.file?.data = Data()
            case let .finished(result):
                job.file?.result = result
            case let .failed(failure):
                job.file?.failure = failure
            case let .passThrough(data):
                passThrough.append(data)
            case .ended:
                job.receiver = nil
                job.detector?.reset(atLineStart: true)
            case .finishStorage, .progress:
                break
            }
        }
        phase = .job(job)
        if !passThrough.isEmpty {
            receive(passThrough, now: now, &out)
        }
    }

    private mutating func appendText(_ data: Data, now: Date, _ out: inout [Effect]) {
        text.append(contentsOf: data)
        if case .login = phase { scanLogin(&out) }
        if case var .job(job) = phase, job.step == .challenge, case let .sysop(method, password) = job.request {
            while let end = text[job.scanned...].firstIndex(where: { $0 == 0x0D || $0 == 0x0A }) {
                let line = Self.string(text[job.scanned..<end])
                job.scanned = end + 1
                if let answer = method.answer(to: line, password: password) {
                    job.step = .output
                    // The challenge line is not part of the reply.
                    text.removeSubrange(..<job.scanned)
                    job.scanned = 0
                    out.append(.send(Self.line(answer)))
                    break
                }
            }
            phase = .job(job)
        }
        if let trailing = trailingLine(), trailing.text == "+?>" {
            // The page prompt: on to the end of this output.
            text.removeSubrange(trailing.start...)
            out.append(.send(Self.line("C")))
            return
        }
        checkPrompt(now: now, &out)
    }

    /// Login: answers `login:`, `Password:` and the password challenge.
    private mutating func scanLogin(_ out: inout [Effect]) {
        while let end = text[scanned...].firstIndex(where: { $0 == 0x0D || $0 == 0x0A }) {
            let line = Self.string(text[scanned..<end])
            scanned = end + 1
            if !challengeAnswered, let positions = Self.challenge(line) {
                challengeAnswered = true
                guard let password = configuration.password, !password.isEmpty else {
                    out.append(.failed(.unauthorized))
                    phase = .down
                    return
                }
                let chars = Array(password)
                let answer = String(positions.map { $0 >= 1 && $0 <= chars.count ? chars[$0 - 1] : "x" })
                out.append(.send(Self.line(answer)))
            }
        }
        guard let trailing = trailingLine() else { return }
        let lower = trailing.text.lowercased()
        if lower.hasSuffix("login:") || lower.hasSuffix("call:") || lower.hasSuffix("callsign:") {
            if !loginSent, let call = configuration.loginCallsign {
                loginSent = true
                out.append(.send(Self.line(call)))
            }
        } else if lower.hasSuffix("password:") || lower.hasSuffix("passwort:") {
            if !passwordLineSent {
                passwordLineSent = true
                // Telnet asks for the TTY password; over radio any line will
                // do (the challenge follows), and the password stays unsent.
                let answer = configuration.loginCallsign != nil ? (configuration.password ?? "") : ""
                out.append(.send(Self.line(answer)))
            }
        }
    }

    // MARK: Prompt

    private enum Candidate {
        case prompt
        case other
    }

    private func candidate() -> Candidate? {
        guard let trailing = trailingLine(), trailing.text.count <= 80 else { return nil }
        if !configuration.promptSuffix.isEmpty, trailing.text.hasSuffix(configuration.promptSuffix) {
            return .prompt
        }
        guard trailing.text.hasSuffix(">") else { return nil }
        if hasStandardPrompt, case let .job(job) = phase, job.step != .subject { return nil }
        return .other
    }

    /// How long a candidate must stand without more data.
    private func wait(for candidate: Candidate) -> TimeInterval {
        if candidate == .prompt { return configuration.promptSettle }
        // `send` waits for the subject question (`Subject >`).
        if case let .job(job) = phase, job.step == .subject { return configuration.promptSettle }
        return configuration.quietPrompt
    }

    private mutating func checkPrompt(now: Date, _ out: inout [Effect]) {
        guard let candidate = candidate() else { return }
        if wait(for: candidate) <= 0 { atPrompt(candidate, now: now, &out) }
    }

    private mutating func tick(now: Date, _ out: inout [Effect]) {
        switch phase {
        case .down, .idle:
            return
        case .login:
            if now.timeIntervalSince(started) > configuration.loginTimeout {
                out.append(.failed(.timedOut("Die Mailbox hat sich nicht gemeldet.")))
                phase = .down
                return
            }
        case var .job(job):
            if var receiver = job.receiver {
                let effects = receiver.handle(.tick(now: now))
                job.receiver = receiver
                handleReceiver(effects, now: now, job: &job, &out)
                return
            }
            if var detector = job.detector, detector.pendingByteCount > 0 {
                let released = detector.tick(now: now)
                job.detector = detector
                phase = .job(job)
                if !released.isEmpty { appendText(released, now: now, &out) }
            }
            if now.timeIntervalSince(lastData) > configuration.responseTimeout {
                let error = BoxError.timedOut("Die Mailbox antwortet nicht.")
                if job.step == .subject {
                    out.append(.failed(.cannotConnect("Die Mailbox antwortet nicht.")))
                } else {
                    out.append(.failed(error))
                }
                // The dialog is out of step: start over with a new link.
                phase = .down
                return
            }
        }
        guard let candidate = candidate() else { return }
        if now.timeIntervalSince(lastData) >= wait(for: candidate) {
            atPrompt(candidate, now: now, &out)
        }
    }

    private mutating func atPrompt(_ candidate: Candidate, now: Date, _ out: inout [Effect]) {
        guard let trailing = trailingLine() else { return }
        var lines = Array(text[..<trailing.start])
        switch phase {
        case .down, .idle:
            return
        case .login:
            menuLine = Self.lastLine(of: lines).flatMap { Self.looksLikeMenu($0) ? $0 : nil }
            hasStandardPrompt = candidate == .prompt
            loginPrompt = Self.promptShape(trailing.text)
            phase = .idle
            text = []
            out.append(.ready(greeting: Data(lines)))
        case var .job(job):
            switch job.step {
            case .subject:
                // The mailbox's own prompt (one not ending in the configured
                // suffix) means SEND was refused: the text must not go to
                // the prompt, where it would run as commands.
                if candidate == .prompt || Self.promptShape(trailing.text) == loginPrompt {
                    phase = .idle
                    text = []
                    out.append(.finished(TerminalReply(text: Data(stripMenu(lines)), sendRefused: true)))
                    return
                }
                guard case let .send(_, subject, body, _) = job.request else { return }
                job.step = .stored
                // The question is answered: it no longer stands at the end.
                text.append(0x0D)
                job.replyStart = text.count
                phase = .job(job)
                var payload = Self.line(subject.replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\n", with: " "))
                let safe = BoxClient.safeText(body)
                for line in safe.split(separator: "\n", omittingEmptySubsequences: false) {
                    payload.append(Self.line(String(line)))
                }
                payload.append(Self.line("NNNN"))
                out.append(.send(payload))
            case .stored, .output, .challenge:
                if job.step == .stored {
                    lines = Array(lines[min(job.replyStart, lines.count)...])
                }
                if var detector = job.detector {
                    lines.append(contentsOf: detector.flush())
                    job.detector = detector
                }
                phase = .idle
                text = []
                out.append(.finished(TerminalReply(text: Data(stripMenu(lines)), file: job.file)))
            }
        }
    }

    /// The output without the menu line the mailbox puts before its prompt.
    private func stripMenu(_ bytes: [UInt8]) -> [UInt8] {
        guard let menuLine, let last = Self.lastLine(of: bytes), last == menuLine else { return bytes }
        var end = bytes.count
        while end > 0, bytes[end - 1] == 0x0D || bytes[end - 1] == 0x0A { end -= 1 }
        while end > 0, bytes[end - 1] != 0x0D, bytes[end - 1] != 0x0A { end -= 1 }
        return Array(bytes[..<end])
    }

    // MARK: Helpers

    /// The last line of `text` if it has no line end yet, without trailing blanks.
    private func trailingLine() -> (start: Int, text: String)? {
        let start = (text.lastIndex(where: { $0 == 0x0D || $0 == 0x0A }) ?? -1) + 1
        guard start < text.count else { return nil }
        var line = Self.string(text[start...])
        while let last = line.last, last == " " || last == "\u{0}" { line.removeLast() }
        guard !line.isEmpty else { return nil }
        return (start, line)
    }

    /// A prompt without digits and blanks, to compare prompts that show
    /// the time or a message count.
    static func promptShape(_ line: String) -> String {
        String(line.filter { !$0.isNumber && !$0.isWhitespace && $0 != ":" })
    }

    static func lastLine(of bytes: [UInt8]) -> String? {
        let lines = string(bytes[...]).split(whereSeparator: \.isNewline)
        return lines.last.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// `Help Dir Read Erase Check REPly Send Alter Quit`: words of letters only.
    static func looksLikeMenu(_ line: String) -> Bool {
        let words = line.split(separator: " ")
        return words.count >= 4 && words.allSatisfy { $0.allSatisfy { $0.isLetter } }
    }

    // `DB0ABC> [1234567890]`
    private static let mdChallengePattern = Pattern(#"^\S+>\s+\[(\d{10})\]\s*$"#)

    static func mdChallenge(_ line: String) -> String? {
        mdChallengePattern.match(line).map { $0[1] }
    }

    // `DB0ABC>  3 1 4 5 2`
    private static let challengePattern = Pattern(#"^\S+>\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s*$"#)

    static func challenge(_ line: String) -> [Int]? {
        guard let m = challengePattern.match(line) else { return nil }
        return (1...5).compactMap { Int(m[$0]) }
    }

    static func line(_ text: String) -> Data {
        // ISO 8859-1 like classic terminals, not UTF-8.
        var data = Data(TextDecoding.latin1(text))
        data.append(0x0D)
        return data
    }

    /// Bytes as ISO 8859-1, for looking at prompts.
    static func string(_ bytes: ArraySlice<UInt8>) -> String {
        String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
    }

    static func describe(_ error: BoxError) -> String {
        if case let .link(_, text) = error { return text }
        if case let .network(_, text) = error { return text }
        return "\(error)"
    }
}
