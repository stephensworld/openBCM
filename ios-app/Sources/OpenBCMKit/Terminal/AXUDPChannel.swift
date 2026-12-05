// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

#if canImport(Network)
import Foundation
import Network

/// AXUDP over Network.framework: AX.25 frames as UDP datagrams to
/// `host:port`, received on the same socket.
///
/// The local port is the one the mailbox (or the node in front of it)
/// sends its answers to: 0 lets the system choose one, which works with
/// peers that answer to the sender's port; peers configured with a fixed
/// port for this station need that port here.
public final class AXUDPChannel: DatagramChannel, @unchecked Sendable {
    public let host: String
    public let port: UInt16
    public let localPort: UInt16

    private let queue = DispatchQueue(label: "openbcm.axudp")
    private let lock = NSLock()
    private var connection: NWConnection?
    private var receiveHandler: (@Sendable (Data) -> Void)?
    private var failHandler: (@Sendable (BoxError) -> Void)?
    private var isReady = false

    public init(host: String, port: UInt16, localPort: UInt16 = 0) {
        self.host = host.trimmingCharacters(in: .whitespaces)
        self.port = port
        self.localPort = localPort
    }

    public func open(receive: @escaping @Sendable (Data) -> Void,
                     failed: @escaping @Sendable (BoxError) -> Void) async throws {
        guard !host.isEmpty, port != 0, let remotePort = NWEndpoint.Port(rawValue: port) else {
            throw BoxError.invalidAddress
        }
        let parameters = NWParameters.udp
        if localPort != 0, let local = NWEndpoint.Port(rawValue: localPort) {
            parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.any), port: local)
            parameters.allowLocalEndpointReuse = true
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: remotePort, using: parameters)
        lock.withLock {
            self.connection = connection
            receiveHandler = receive
            failHandler = failed
        }
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
            let once = Once(waiter)
            connection.stateUpdateHandler = { [weak self] state in
                let wasReady = self?.lock.withLock { self?.isReady ?? false } ?? false
                switch state {
                case .ready:
                    self?.lock.withLock { self?.isReady = true }
                    once.resume(.success(()))
                case let .waiting(error):
                    // UDP has no handshake: waiting means no route (offline).
                    if wasReady {
                        self?.report(.connectionLost("Das Netz ist weg (\(error.localizedDescription))."))
                    } else {
                        once.resume(.failure(BoxError.cannotConnect("Kein Netz für AXUDP (\(error.localizedDescription)).")))
                    }
                case let .failed(error):
                    if wasReady {
                        self?.report(.connectionLost("Die AXUDP-Verbindung ist abgebrochen (\(error.localizedDescription))."))
                    } else if case .dns = error {
                        once.resume(.failure(BoxError.hostNotFound("Die Adresse des AXUDP-Partners wurde nicht gefunden.")))
                    } else {
                        once.resume(.failure(BoxError.cannotConnect("AXUDP-Verbindung fehlgeschlagen (\(error.localizedDescription)).")))
                    }
                case .cancelled:
                    once.resume(.failure(BoxError.cannotConnect("Abgebrochen.")))
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
        receiveNext(on: connection)
    }

    public func send(_ datagram: Data) {
        let connection = lock.withLock { isReady ? self.connection : nil }
        connection?.send(content: datagram, completion: .contentProcessed { _ in
            // Lost datagrams are recovered by AX.25 itself.
        })
    }

    public func close() {
        let connection = lock.withLock { () -> NWConnection? in
            defer {
                self.connection = nil
                receiveHandler = nil
                failHandler = nil
                isReady = false
            }
            return self.connection
        }
        connection?.stateUpdateHandler = nil
        connection?.cancel()
    }

    private func receiveNext(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let handler = self.lock.withLock { self.receiveHandler }
                handler?(data)
            }
            if let error {
                // ICMP "port unreachable" and the like: the socket goes on.
                if case .posix(let code) = error, code == .ECONNREFUSED || code == .EHOSTUNREACH
                    || code == .ENETUNREACH || code == .EHOSTDOWN {
                    self.receiveNext(on: connection)
                } else {
                    self.report(.connectionLost("Die AXUDP-Verbindung ist abgebrochen (\(error.localizedDescription))."))
                }
                return
            }
            let current = self.lock.withLock { self.connection === connection }
            if current { self.receiveNext(on: connection) }
        }
    }

    private func report(_ error: BoxError) {
        let handler = lock.withLock { failHandler }
        handler?(error)
    }
}

/// Resumes a continuation once, from whichever callback comes first.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Void, Error>?

    init(_ waiter: CheckedContinuation<Void, Error>) {
        self.waiter = waiter
    }

    func resume(_ result: Result<Void, Error>) {
        let pending = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            defer { waiter = nil }
            return waiter
        }
        pending?.resume(with: result)
    }
}
#endif
