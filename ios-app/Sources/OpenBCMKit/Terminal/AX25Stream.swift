// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A channel that carries one AX.25 frame per datagram (AXUDP: the frame
/// followed by its FCS). Implemented over UDP by ``AXUDPChannel``; tests
/// use a fake peer.
public protocol DatagramChannel: AnyObject, Sendable {
    /// Opens the channel. `receive` gets every datagram that arrives,
    /// `failed` a fatal error after the channel was open.
    func open(receive: @escaping @Sendable (Data) -> Void,
              failed: @escaping @Sendable (BoxError) -> Void) async throws
    func send(_ datagram: Data)
    func close()
}

/// Addresses and timing of one AX.25 link to a mailbox.
public struct AX25LinkConfiguration: Sendable, Hashable {
    /// The own callsign with SSID (`DL4STE-7`).
    public var local: AX25Address
    /// The mailbox (`DB0FFL`).
    public var remote: AX25Address
    /// Digipeaters on the way to the mailbox, in order.
    public var digipeaters: [AX25Address]
    public var parameters: AX25Connection.Parameters
    /// How often the link's timers are looked at.
    public var tickInterval: TimeInterval
    /// How long a disconnect waits for the mailbox's answer.
    public var disconnectTimeout: TimeInterval

    public init(local: AX25Address, remote: AX25Address, digipeaters: [AX25Address] = [],
                parameters: AX25Connection.Parameters = .axudp, tickInterval: TimeInterval = 0.05,
                disconnectTimeout: TimeInterval = 10) {
        self.local = local
        self.remote = remote
        self.digipeaters = digipeaters
        self.parameters = parameters
        self.tickInterval = tickInterval
        self.disconnectTimeout = disconnectTimeout
    }
}

/// A connected AX.25 link as a byte stream: drives an ``AX25Connection``
/// with the frames of a ``DatagramChannel`` and a timer.
///
/// All state is kept under one lock; frames are handed to the channel and
/// received bytes to the event stream while it is held, so their order is
/// kept whatever thread the channel calls back on.
public final class AX25Stream: ByteStream, @unchecked Sendable {
    public let configuration: AX25LinkConfiguration
    private let channel: DatagramChannel
    private let clock: @Sendable () -> Date
    /// Records frames and link states, if set.
    public var log: LinkLog?

    private let lock = NSLock()
    private var connection: AX25Connection
    private var events: AsyncStream<ByteStreamEvent>.Continuation?
    private var openWaiter: CheckedContinuation<Void, Error>?
    private var closeWaiters: [CheckedContinuation<Void, Never>] = []
    private var ticker: Task<Void, Never>?
    private var isOpen = false
    private var isFinished = false

    public init(configuration: AX25LinkConfiguration, channel: DatagramChannel,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.configuration = configuration
        self.channel = channel
        self.clock = clock
        connection = AX25Connection(local: configuration.local, remote: configuration.remote,
                                    path: configuration.digipeaters, parameters: configuration.parameters,
                                    acceptsIncoming: false)
    }

    /// The link's state, for display and tests.
    public var state: AX25Connection.State {
        lock.withLock { connection.state }
    }

    public var statistics: AX25Connection.Statistics {
        lock.withLock { connection.statistics }
    }

    public func open() async throws -> AsyncStream<ByteStreamEvent> {
        let alreadyUsed = lock.withLock { () -> Bool in
            defer { isOpen = true }
            return isOpen
        }
        guard !alreadyUsed else { throw BoxError.cannotConnect("Die Verbindung wurde schon benutzt.") }
        do {
            try await channel.open(
                receive: { [weak self] datagram in self?.receive(datagram) },
                failed: { [weak self] error in self?.fail(error) })
        } catch {
            channel.close()
            lock.withLock { isFinished = true }
            throw error
        }
        let (stream, continuation) = AsyncStream<ByteStreamEvent>.makeStream(bufferingPolicy: .unbounded)
        lock.withLock { events = continuation }
        let interval = UInt64(max(configuration.tickInterval, 0.01) * 1_000_000_000)
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard let self, self.tick() else { return }
            }
        }
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
            lock.withLock {
                guard !isFinished else {
                    waiter.resume(throwing: BoxError.cannotConnect("Die Verbindung wurde getrennt."))
                    return
                }
                openWaiter = waiter
                apply(connection.handle(.connect(now: clock())))
            }
        }
        return stream
    }

    public func send(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.withLock {
            guard !isFinished else { return }
            apply(connection.handle(.send(data, now: clock())))
        }
    }

    public func close() async {
        let timeout = configuration.disconnectTimeout
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            lock.withLock {
                guard !isFinished else {
                    waiter.resume()
                    return
                }
                closeWaiters.append(waiter)
                if connection.state == .disconnected {
                    finish(nil)
                } else {
                    apply(connection.handle(.disconnect(now: clock())))
                }
            }
            // A mailbox that does not answer the DISC: give up after a while.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.lock.withLock { self?.finish(nil) }
            }
        }
    }

    // MARK: Driving the link

    private func receive(_ datagram: Data) {
        guard let packet = try? AX25Packet(axudpDatagram: datagram) else { return }
        // Only frames of our link that have passed all their digipeaters.
        guard packet.control != .ui, packet.isFullyRepeated,
              packet.destination == configuration.local.withoutFlag,
              packet.source == configuration.remote.withoutFlag else { return }
        log?.frame("RX", packet)
        lock.withLock {
            guard !isFinished else { return }
            apply(connection.handle(.received(packet, now: clock())))
        }
    }

    /// Returns false once the stream has ended.
    private func tick() -> Bool {
        lock.withLock {
            guard !isFinished else { return false }
            apply(connection.handle(.tick(now: clock())))
            return !isFinished
        }
    }

    private func fail(_ error: BoxError) {
        lock.withLock {
            guard !isFinished else { return }
            _ = connection.handle(.disconnect(now: clock(), immediately: true))
            finish(error)
        }
    }

    /// Carries out the connection's effects. Called with the lock held.
    private func apply(_ effects: [AX25Connection.Effect]) {
        for effect in effects {
            switch effect {
            case let .transmit(packet):
                log?.frame("TX", packet)
                channel.send(packet.axudpDatagram())
            case let .deliver(data):
                events?.yield(.data(data))
            case let .stateChanged(state, reason):
                log?.note("Link: \(state) (\(reason))")
                switch state {
                case .connected:
                    openWaiter?.resume()
                    openWaiter = nil
                case .disconnected:
                    finish(Self.error(for: reason))
                case .awaitingConnection, .awaitingRelease:
                    break
                }
            case .linkStatistics:
                break
            }
        }
    }

    /// Ends the stream. Called with the lock held.
    private func finish(_ error: BoxError?) {
        guard !isFinished else { return }
        isFinished = true
        ticker?.cancel()
        ticker = nil
        channel.close()
        if let openWaiter {
            openWaiter.resume(throwing: error ?? BoxError.cannotConnect("Die Verbindung wurde getrennt."))
            self.openWaiter = nil
        } else {
            events?.yield(.closed(error))
        }
        events?.finish()
        events = nil
        for waiter in closeWaiters { waiter.resume() }
        closeWaiters = []
    }

    static func error(for reason: AX25Connection.Reason) -> BoxError? {
        switch reason {
        case .disconnected, .disconnectRequested:
            return nil
        case .connectRefused:
            return .cannotConnect("Die Mailbox hat die Verbindung abgelehnt (DM).")
        case .retriesExceeded:
            return .timedOut("Die Mailbox antwortet nicht (keine Antwort auf AX.25-Ebene).")
        case .disconnectedByPeer, .disconnectedModeReceived:
            return .connectionLost("Die Mailbox hat die Verbindung getrennt.")
        default:
            return .connectionLost("Die AX.25-Verbindung ist abgebrochen.")
        }
    }
}

extension AX25Address {
    var withoutFlag: AX25Address {
        var copy = self
        copy.flag = false
        return copy
    }
}
