// Copyright 2026 Stephan Eichmeier (DL4STE)
// Copyright 2026 the ios-aprs authors
// SPDX-License-Identifier: Apache-2.0

#if canImport(Darwin)
import Darwin
import Foundation

/// AXUDP over one UDP socket: AX.25 frames as datagrams to `host:port`,
/// answers received on the same socket.
///
/// One BSD socket for both directions is the only way to be sure that own
/// datagrams leave from the port the peer answers to; Network.framework
/// gave no such guarantee for a fixed local port. The socket is bound
/// before anything is sent and is not connected, so datagrams from any
/// sender arrive and late ICMP errors do not end it.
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
    private var socketFD: Int32 = -1
    private var source: DispatchSourceRead?
    private var peer: [UInt8] = []
    private var receiveHandler: (@Sendable (Data) -> Void)?
    private var failHandler: (@Sendable (BoxError) -> Void)?

    /// A port still held by a socket of this app that is just closing is
    /// free again a moment later: bind is retried that often.
    private static let bindAttempts = 10
    private static let bindRetryDelay: UInt64 = 200_000_000
    private static let maximumDatagram = 65_536

    public init(host: String, port: UInt16, localPort: UInt16 = 0) {
        self.host = host.trimmingCharacters(in: .whitespaces)
        self.port = port
        self.localPort = localPort
    }

    deinit {
        close()
    }

    public func open(receive: @escaping @Sendable (Data) -> Void,
                     failed: @escaping @Sendable (BoxError) -> Void) async throws {
        close()
        guard !host.isEmpty, port != 0 else { throw BoxError.invalidAddress }
        let host = self.host, port = self.port, localPort = self.localPort
        // Name resolution may block.
        let (remote, local) = try await Task.detached(priority: .userInitiated) {
            try Self.resolve(host: host, port: port, localPort: localPort)
        }.value

        var attempt = 1
        var fd: Int32 = -1
        while true {
            fd = socket(Int32(remote.family), SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else {
                throw BoxError.cannotConnect("AXUDP: kein Socket (\(Self.describe(errno))).")
            }
            var one: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            var buffer: Int32 = 512 * 1024
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &buffer, socklen_t(MemoryLayout<Int32>.size))
            let bound = local.bytes.withUnsafeBytes { raw in
                bind(fd, raw.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(local.bytes.count))
            }
            if bound == 0 { break }
            let error = errno
            Darwin.close(fd)
            if error == EADDRINUSE {
                if attempt < Self.bindAttempts {
                    attempt += 1
                    try await Task.sleep(nanoseconds: Self.bindRetryDelay)
                    continue
                }
                throw BoxError.cannotConnect("Der eigene Port \(localPort) ist schon belegt, vermutlich von einer anderen App (z. B. einem Packet-Terminal wie PacketPilot). Beende die andere Verbindung oder wähle im Profil einen anderen eigenen Port oder 0.")
            }
            throw BoxError.cannotConnect("Der eigene Port \(localPort) lässt sich nicht öffnen (\(Self.describe(error))).")
        }
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable(fd) }
        source.setCancelHandler { Darwin.close(fd) }
        lock.withLock {
            socketFD = fd
            self.source = source
            peer = remote.bytes
            receiveHandler = receive
            failHandler = failed
        }
        source.resume()
    }

    public func send(_ datagram: Data) {
        let (fd, peer) = lock.withLock { (socketFD, self.peer) }
        guard fd >= 0, !peer.isEmpty else { return }
        let sent = datagram.withUnsafeBytes { bytes in
            peer.withUnsafeBytes { address in
                sendto(fd, bytes.baseAddress, bytes.count, 0,
                       address.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(peer.count))
            }
        }
        guard sent < 0 else { return }
        let error = errno
        // Unreachable hosts or full buffers: AX.25 repeats the frame. A
        // socket that is gone ends the link.
        if [EBADF, ENOTSOCK, EPIPE].contains(error) {
            report(.connectionLost("Die AXUDP-Verbindung ist abgebrochen (\(Self.describe(error)))."))
        }
    }

    public func close() {
        let (source, fd) = lock.withLock { () -> (DispatchSourceRead?, Int32) in
            defer {
                self.source = nil
                socketFD = -1
                peer = []
                receiveHandler = nil
                failHandler = nil
            }
            return (self.source, socketFD)
        }
        if let source {
            // The cancel handler closes the descriptor.
            source.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
        }
    }

    // MARK: Private

    private func readAvailable(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: Self.maximumDatagram)
        while lock.withLock({ socketFD == fd }) {
            let count = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if count > 0 {
                let handler = lock.withLock { receiveHandler }
                handler?(Data(buffer[0 ..< count]))
                continue
            }
            if count == 0 { continue }
            let error = errno
            switch error {
            case EINTR, ECONNREFUSED, EHOSTUNREACH, ENETUNREACH, EHOSTDOWN:
                // Late ICMP errors of earlier datagrams: the socket is fine.
                continue
            case EAGAIN, EWOULDBLOCK:
                return
            default:
                report(.connectionLost("Die AXUDP-Verbindung ist abgebrochen (\(Self.describe(error)))."))
                return
            }
        }
    }

    private func report(_ error: BoxError) {
        let handler = lock.withLock { failHandler }
        handler?(error)
    }

    private struct Address: Sendable {
        let family: Int32
        let bytes: [UInt8]
    }

    /// The peer, and the wildcard address of the local port in its family.
    private static func resolve(host: String, port: UInt16, localPort: UInt16) throws -> (Address, Address) {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_flags = AI_V4MAPPED_CFG | AI_ADDRCONFIG
        var list: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &list)
        guard status == 0, let first = list else {
            if status == EAI_NONAME || status == EAI_NODATA {
                throw BoxError.hostNotFound("Die Adresse des AXUDP-Partners „\(host)“ wurde nicht gefunden.")
            }
            throw BoxError.cannotConnect("Kein Netz für AXUDP (\(String(cString: gai_strerror(status)))).")
        }
        defer { freeaddrinfo(list) }
        var entry: UnsafeMutablePointer<addrinfo>? = first
        var remote: Address?
        while let current = entry {
            let family = current.pointee.ai_family
            if family == AF_INET || family == AF_INET6, let address = current.pointee.ai_addr {
                remote = Address(family: family, bytes: Array(UnsafeRawBufferPointer(
                    start: UnsafeRawPointer(address), count: Int(current.pointee.ai_addrlen))))
                break
            }
            entry = current.pointee.ai_next
        }
        guard let remote else {
            throw BoxError.hostNotFound("Für „\(host)“ gibt es keine IP-Adresse.")
        }

        var localHints = addrinfo()
        localHints.ai_family = remote.family
        localHints.ai_socktype = SOCK_DGRAM
        localHints.ai_flags = AI_PASSIVE | AI_NUMERICSERV
        var localList: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(nil, String(localPort), &localHints, &localList) == 0,
              let local = localList, let address = local.pointee.ai_addr else {
            if let localList { freeaddrinfo(localList) }
            throw BoxError.invalidAddress
        }
        defer { freeaddrinfo(localList) }
        let localAddress = Address(family: remote.family, bytes: Array(UnsafeRawBufferPointer(
            start: UnsafeRawPointer(address), count: Int(local.pointee.ai_addrlen))))
        return (remote, localAddress)
    }

    private static func describe(_ error: Int32) -> String {
        String(cString: strerror(error))
    }
}
#endif
