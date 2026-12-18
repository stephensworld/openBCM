// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A terminal link to one mailbox that stays open between requests.
///
/// Opens the stream on the first request, logs in and runs one request at
/// a time (callers wait their turn). The link is closed after
/// ``idleTimeout`` without requests, by ``disconnect()`` (e.g. when the app
/// goes to the background) or when anything goes wrong; the next request
/// opens it again.
public actor TerminalSession {
    public nonisolated let configuration: TerminalConfiguration
    /// Close the link after this long without requests.
    public nonisolated let idleTimeout: TimeInterval
    private let makeStream: @Sendable () throws -> ByteStream
    private let tickInterval: TimeInterval

    private var core: TerminalCore
    private var stream: ByteStream?
    private var generation = 0
    private var pump: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var waiter: CheckedContinuation<TerminalReply?, Error>?
    private var busy = false
    private var queue: [CheckedContinuation<Void, Never>] = []
    private var lastUse = Date()
    /// Records the text both ways, if set.
    public nonisolated let log: LinkLog?

    public init(configuration: TerminalConfiguration, idleTimeout: TimeInterval = 120,
                tickInterval: TimeInterval = 0.1, log: LinkLog? = nil,
                makeStream: @escaping @Sendable () throws -> ByteStream) {
        self.log = log
        self.configuration = configuration
        self.idleTimeout = idleTimeout
        self.tickInterval = tickInterval
        self.makeStream = makeStream
        core = TerminalCore(configuration: configuration)
    }

    /// Whether the link is open.
    public var isConnected: Bool { stream != nil }

    /// Number of the current link; changes with every new connection.
    public var linkNumber: Int { generation }

    /// Runs a request at the mailbox's prompt, connecting first if needed.
    /// With `link`, only on that very link (sysop rights belong to it): if
    /// it was lost meanwhile, throws instead of connecting again.
    public func perform(_ request: TerminalRequest, onLink link: Int? = nil) async throws -> TerminalReply {
        await acquire()
        defer { release() }
        if let link, stream == nil || !core.isReady || generation != link {
            throw BoxError.cannotConnect("Verbindung während der Sysop-Arbeit abgebrochen. Bitte noch einmal versuchen.")
        }
        if stream == nil || !core.isReady {
            await closeStream()
            try await connect()
        }
        lastUse = Date()
        defer { lastUse = Date() }
        let effects = core.handle(.start(request, now: Date()))
        let reply = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TerminalReply?, Error>) in
            waiter = continuation
            apply(effects)
        }
        return reply ?? TerminalReply(text: Data())
    }

    /// Closes the link now; a running request fails.
    public func disconnect() async {
        await closeStream()
    }

    // MARK: Link

    private func connect() async throws {
        log?.note("Verbinde …")
        let stream = try makeStream()
        generation += 1
        let current = generation
        let events: AsyncStream<ByteStreamEvent>
        do {
            events = try await stream.open()
        } catch let error as BoxError {
            throw error
        } catch {
            throw BoxError.cannotConnect(error.localizedDescription)
        }
        // Closed while the link came up (app went to the background):
        // this stream belongs to nobody, its events would be dropped and
        // the request would wait for ever.
        guard current == generation else {
            await stream.close()
            throw BoxError.cannotConnect("Verbindung wurde beim Aufbau geschlossen.")
        }
        self.stream = stream
        core = TerminalCore(configuration: configuration)
        pump = Task { [weak self] in
            for await event in events {
                await self?.ingest(event, generation: current)
            }
        }
        let interval = UInt64(max(tickInterval, 0.01) * 1_000_000_000)
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                await self?.tick(generation: current)
            }
        }
        let effects = core.handle(.linkUp(now: Date()))
        do {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TerminalReply?, Error>) in
                waiter = continuation
                apply(effects)
            }
        } catch {
            await closeStream()
            throw error
        }
    }

    private func ingest(_ event: ByteStreamEvent, generation current: Int) {
        guard current == generation else { return }
        switch event {
        case let .data(data):
            log?.text("<<", data)
            apply(core.handle(.received(data, now: Date())))
        case let .closed(error):
            log?.note("Verbindung zu Ende: \(error.map { "\($0)" } ?? "normal")")
            stream = nil
            stopTasks()
            apply(core.handle(.linkDown(error)))
        }
    }

    private func tick(generation current: Int) {
        guard current == generation, stream != nil else { return }
        let now = Date()
        apply(core.handle(.tick(now: now)))
        if !busy, core.isReady, now.timeIntervalSince(lastUse) > idleTimeout {
            Task { await self.disconnectIfIdle() }
        }
    }

    private func disconnectIfIdle() async {
        guard !busy, stream != nil, Date().timeIntervalSince(lastUse) > idleTimeout else { return }
        await closeStream()
    }

    private func apply(_ effects: [TerminalCore.Effect]) {
        for effect in effects {
            switch effect {
            case let .send(data):
                log?.text(">>", data)
                stream?.send(data)
            case .ready:
                resume(.success(nil))
            case let .finished(reply):
                resume(.success(reply))
            case let .failed(error):
                log?.note("Fehler: \(error)")
                resume(.failure(error))
                if !core.isUp {
                    // Out of step with the mailbox: start over next time.
                    Task { await self.closeStream() }
                }
            }
        }
    }

    private func resume(_ result: Result<TerminalReply?, Error>) {
        let pending = waiter
        waiter = nil
        pending?.resume(with: result)
    }

    private func closeStream() async {
        let old = stream
        stream = nil
        generation += 1
        stopTasks()
        if core.isUp {
            apply(core.handle(.linkDown(nil)))
        }
        resume(.failure(BoxError.connectionLost("Die Verbindung wurde getrennt.")))
        await old?.close()
    }

    private func stopTasks() {
        ticker?.cancel()
        ticker = nil
        pump?.cancel()
        pump = nil
    }

    // MARK: One request at a time

    private func acquire() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { continuation in
            queue.append(continuation)
        }
    }

    private func release() {
        if queue.isEmpty {
            busy = false
        } else {
            queue.removeFirst().resume()
        }
    }
}
