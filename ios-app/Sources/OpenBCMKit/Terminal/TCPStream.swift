// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A telnet connection to a mailbox as a byte stream: plain TCP, telnet
/// commands (IAC) taken out of the data. Used for sysop work with a
/// mailbox read over its web interface, whose requests keep no state.
public final class TCPStream: ByteStream, @unchecked Sendable {
    let host: String
    let port: UInt16
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var continuation: AsyncStream<ByteStreamEvent>.Continuation?

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    /// A TCP connection to `host:port` is possible.
    public static func isOpen(host: String, port: UInt16) -> Bool {
        let fd = connectSocket(host: host, port: port)
        guard fd >= 0 else { return false }
        _ = closeSocket(fd)
        return true
    }

    public func open() async throws -> AsyncStream<ByteStreamEvent> {
        let fd = Self.connectSocket(host: host, port: port)
        guard fd >= 0 else { throw BoxError.cannotConnect("Keine Telnet-Verbindung zu \(host):\(port).") }
        let (stream, continuation) = AsyncStream<ByteStreamEvent>.makeStream()
        lock.withLock {
            self.fd = fd
            self.continuation = continuation
        }
        let thread = Thread { [weak self] in self?.readLoop(fd) }
        thread.start()
        return stream
    }

    public func send(_ data: Data) {
        let fd = lock.withLock { self.fd }
        guard fd >= 0 else { return }
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = Self.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                if n <= 0 { return }
                offset += n
            }
        }
    }

    public func close() async {
        let fd = lock.withLock { () -> Int32 in
            defer { self.fd = -1 }
            return self.fd
        }
        if fd >= 0 {
            _ = shutdown(fd, Int32(SHUT_RDWR))
        }
    }

    private func readLoop(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var iac = TCPTelnetFilter()
        while true {
            let n = buffer.withUnsafeMutableBytes { Self.read(fd, $0.baseAddress!, $0.count) }
            if n <= 0 { break }
            let data = iac.filter(buffer[0..<n])
            if !data.isEmpty {
                lock.withLock { _ = continuation?.yield(.data(data)) }
            }
        }
        _ = Self.closeSocket(fd)
        lock.withLock {
            continuation?.yield(.closed(nil))
            continuation?.finish()
            continuation = nil
        }
    }

    // MARK: Sockets

    private static func connectSocket(host: String, port: UInt16) -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &list) == 0, let first = list else { return -1 }
        defer { freeaddrinfo(first) }
        var entry: UnsafeMutablePointer<addrinfo>? = first
        while let info = entry {
            let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            if fd >= 0 {
                if connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 { return fd }
                _ = closeSocket(fd)
            }
            entry = info.pointee.ai_next
        }
        return -1
    }

    private static func closeSocket(_ fd: Int32) -> Int32 {
        #if canImport(Glibc)
        return Glibc.close(fd)
        #else
        return Darwin.close(fd)
        #endif
    }

    private static func read(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
        #if canImport(Glibc)
        return Glibc.read(fd, buffer, count)
        #else
        return Darwin.read(fd, buffer, count)
        #endif
    }

    private static func write(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Glibc)
        return Glibc.write(fd, buffer, count)
        #else
        return Darwin.write(fd, buffer, count)
        #endif
    }
}

/// Takes telnet commands out of the received bytes; `IAC IAC` is a 0xFF byte.
struct TCPTelnetFilter {
    private var state = 0  // 0 data, 1 after IAC, 2 option byte follows

    mutating func filter(_ bytes: ArraySlice<UInt8>) -> Data {
        var out = Data()
        for byte in bytes {
            switch state {
            case 1:
                if byte == 0xFF { out.append(0xFF); state = 0 } else { state = byte >= 251 ? 2 : 0 }
            case 2:
                state = 0
            default:
                if byte == 0xFF { state = 1 } else { out.append(byte) }
            }
        }
        return out
    }
}

