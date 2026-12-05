// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What a byte stream reports after it was opened.
public enum ByteStreamEvent: Sendable, Equatable {
    /// Received bytes, in order.
    case data(Data)
    /// The link ended: by `close()` (nil) or because it failed or the
    /// remote ended it.
    case closed(BoxError?)
}

/// A connected, ordered byte stream to a mailbox: an AX.25 link (over AXUDP)
/// or, for tests, a telnet connection.
public protocol ByteStream: AnyObject, Sendable {
    /// Sets up the link. Returns once it is up; everything received after
    /// that comes through the returned sequence, which ends with `.closed`.
    func open() async throws -> AsyncStream<ByteStreamEvent>
    /// Queues bytes for sending; the order of calls is kept.
    func send(_ data: Data)
    /// Ends the link (gracefully where the protocol has a way) and returns
    /// once it is down.
    func close() async
}

extension BoxError {
    // `URLError` codes, so that the app treats link errors like those of
    // the web interface (an outbox message stays queued if nothing went out).

    /// The link could not be set up: nothing reached the mailbox.
    public static func cannotConnect(_ text: String) -> BoxError { .link(code: -1004, text: text) }
    /// No answer in time.
    public static func timedOut(_ text: String) -> BoxError { .link(code: -1001, text: text) }
    /// The link broke down while in use.
    public static func connectionLost(_ text: String) -> BoxError { .link(code: -1005, text: text) }
    /// The host name could not be resolved.
    public static func hostNotFound(_ text: String) -> BoxError { .link(code: -1003, text: text) }
}
