// Copyright 2026 the ios-aprs authors
// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One AX.25 version 2.0 data link (modulo 8) between a local and a remote
/// address over a fixed digipeater path: the connected mode used by packet
/// radio terminals to talk to BBSes and nodes.
///
/// Like the other state machines of this package, the connection owns no
/// sockets and no timers. The host feeds it inputs (user requests, received
/// frames, the current time) and executes the returned effects (transmit a
/// frame, deliver data). The host calls `tick(now:)` at ``nextDeadline`` (or
/// regularly, e.g. every 100 ms).
///
/// Behaviour follows the AX.25 v2.0 procedures, using the SDL of the v2.2
/// specification as reference, without SABME/modulo 128, SREJ, XID negotiation
/// and segmentation:
///
/// - Link set-up with SABM/UA (T1 retries up to N2), refused by DM; incoming
///   SABM answered with UA (or DM when not accepting).
/// - Information transfer with window k, V(S)/V(R)/V(A), acknowledgement by
///   RR/RNR or piggy-backed N(R), and a response delay (T2) so that a burst of
///   I frames is acknowledged once.
/// - Go-back-N recovery: one REJ per sequence gap, T1 expiry polls the peer
///   with RR/RNR P=1 (timer recovery) and resends from the N(R) of its answer.
/// - Flow control: RNR from the peer stops transmission (the peer is polled on
///   T1); ``Input/setOwnBusy(_:now:)`` sends RNR and drops incoming I frames.
/// - T3 polls an idle link; N2 unanswered polls end the link (DM is sent).
/// - An invalid N(R) or a received FRMR re-establishes the link with SABM.
/// - A UA received while connected re-establishes the link too (as in v2.2),
///   but only once an I frame has been accepted since the link came up:
///   before that it is almost always a duplicate of the UA that set up the link
///   (common on paths with digipeaters) and is ignored. A UA that can still be
///   the late answer to one of our own repeated SABMs is ignored as well.
///
/// Deviations: when the link is reset, data that was sent but not yet
/// acknowledged is queued again in front of the pending data (instead of being
/// discarded); the peer may therefore receive it twice. A SABM received while
/// V(R) and V(A) are still 0 keeps the outstanding frames and their numbers
/// (it is usually a repeat after a slow or lost UA); if no I frame has been
/// exchanged yet, they are not even sent again at once (T1 recovers them if
/// the peer missed them), so that a burst of repeated SABMs does not send the
/// same data once per SABM. An N(R) outside the
/// window that equals a recently acknowledged sequence number is treated as a
/// stale frame overtaken by a newer one and ignored instead of resetting the
/// link. Like AX.25 itself, the connection assumes a channel that keeps frames
/// in order; with modulo 8 sequence numbers, strong reordering (as can happen
/// on IP links) can still confuse it, so AXUDP links should keep k small.
public struct AX25Connection: Sendable {
    // MARK: Types

    public enum State: Hashable, Sendable {
        case disconnected
        /// SABM sent, waiting for UA.
        case awaitingConnection
        /// Information transfer (see ``AX25Connection/isInTimerRecovery`` for the sub-state).
        case connected
        /// DISC sent, waiting for UA.
        case awaitingRelease
    }

    /// Why the state changed.
    public enum Reason: Hashable, Sendable {
        /// The user asked to connect; SABM sent.
        case connectRequested
        /// The peer answered our SABM with UA.
        case connected
        /// We accepted a SABM from the peer.
        case incomingConnection
        /// We sent SABM to reset the link after a protocol error.
        case linkReset(LinkResetCause)
        /// The link is up again after a reset we started.
        case reestablished
        /// The peer sent SABM while connected; sequence numbers start again at 0.
        case resetByPeer
        /// The user asked to disconnect; DISC sent.
        case disconnectRequested
        /// Our DISC was answered (or the user forced the disconnect).
        case disconnected
        /// The peer sent DISC.
        case disconnectedByPeer
        /// The peer answered our SABM with DM.
        case connectRefused
        /// The peer sent DM while the link was up.
        case disconnectedModeReceived
        /// N2 retries without an answer: link failure.
        case retriesExceeded
        /// The peer set up a new link to the same local address over another
        /// digipeater path; this one was dropped in favour of it (nothing sent).
        case replacedByPeer
        /// The host ended the link locally without sending anything, e.g.
        /// because the channel cannot transmit.
        case aborted
    }

    public enum LinkResetCause: Hashable, Sendable {
        /// A received N(R) acknowledged frames that were never sent.
        case invalidNR
        /// The peer sent FRMR.
        case frameRejectReceived
        /// The peer sent UA while the link was up and data had already flowed.
        case unexpectedUA
    }

    public enum Input: Sendable, Equatable {
        /// Start a link (SABM). Ignored unless disconnected.
        case connect(now: Date)
        /// Release the link. Data still queued or unacknowledged is sent first
        /// unless `immediately` is true (or a disconnect is already pending).
        case disconnect(now: Date, immediately: Bool = false)
        /// Queue bytes for transmission. Ignored while disconnected or releasing.
        case send(Data, now: Date)
        /// A frame from the remote station addressed to the local one.
        case received(AX25Packet, now: Date)
        /// Time update.
        case tick(now: Date)
        /// Own receiver busy (flow control): while true, incoming I frames are
        /// refused with RNR and must be retransmitted by the peer later.
        case setOwnBusy(Bool, now: Date)
    }

    public enum Effect: Sendable, Equatable {
        /// Send this frame on the channel.
        case transmit(AX25Packet)
        /// Received bytes, in order, for the user.
        case deliver(Data)
        case stateChanged(State, reason: Reason)
        /// The link's statistics, emitted when the link goes down.
        case linkStatistics(Statistics)
    }

    /// Link parameters. Out-of-range values are clamped.
    public struct Parameters: Sendable, Hashable {
        /// Maximum number of outstanding I frames (k), 1–7.
        public var windowSize: Int
        /// Maximum information field length of transmitted I frames (PACLEN), 1–256.
        public var packetLength: Int
        /// Maximum number of retries (N2), 1–31.
        public var maxRetries: Int
        /// Initial T1 per hop: the first T1 is `t1PerHop × (digipeaters + 1)`.
        public var t1PerHop: TimeInterval
        /// Lower and upper bounds of T1 (before the retry backoff, which is
        /// itself capped by ``maximumT1``).
        public var minimumT1: TimeInterval
        public var maximumT1: TimeInterval
        /// Whether T1 follows the smoothed round-trip time (FRACK adaptation).
        public var adaptiveT1: Bool
        /// T2: how long to wait after a received I frame before acknowledging it,
        /// so that several frames get one acknowledgement. 0 acknowledges at once.
        public var responseDelay: TimeInterval
        /// T3: poll the peer after this long without traffic.
        public var idleTimeout: TimeInterval
        /// Least time between two of our frames that carry different N(R)
        /// values (except answers to a poll); a later one waits. On an IP link
        /// two acknowledgements sent close together can arrive swapped, and a
        /// peer with a window of 7 takes the older N(R), coming after the newer,
        /// for an acknowledgement of its whole window: it then skips frames we
        /// never received. 0 sends at once (radio keeps frames in order).
        public var acknowledgementSpacing: TimeInterval

        public init(windowSize: Int = 4, packetLength: Int = 128, maxRetries: Int = 10,
                    t1PerHop: TimeInterval = 4, minimumT1: TimeInterval = 2, maximumT1: TimeInterval = 60,
                    adaptiveT1: Bool = true, responseDelay: TimeInterval = 1.5, idleTimeout: TimeInterval = 180,
                    acknowledgementSpacing: TimeInterval = 0) {
            self.acknowledgementSpacing = acknowledgementSpacing
            self.windowSize = windowSize
            self.packetLength = packetLength
            self.maxRetries = maxRetries
            self.t1PerHop = t1PerHop
            self.minimumT1 = minimumT1
            self.maximumT1 = maximumT1
            self.adaptiveT1 = adaptiveT1
            self.responseDelay = responseDelay
            self.idleTimeout = idleTimeout
        }

        /// Defaults for a half-duplex 1200 baud radio channel.
        public static let radio1200 = Parameters()

        /// Defaults for AXUDP over an IP network (short timers).
        ///
        /// The window is kept at 2: UDP may reorder datagrams, and a late frame
        /// can carry an old N(R) that still falls inside a larger window, where
        /// modulo 8 sequence numbers cannot tell it from a current one.
        public static let axudp = Parameters(windowSize: 2, packetLength: 256, maxRetries: 10,
                                             t1PerHop: 1, minimumT1: 0.3, maximumT1: 10,
                                             adaptiveT1: true, responseDelay: 0.05, idleTimeout: 120,
                                             acknowledgementSpacing: 0.1)

        var normalized: Parameters {
            func finite(_ value: TimeInterval, _ fallback: TimeInterval) -> TimeInterval {
                value.isFinite && value >= 0 ? value : fallback
            }
            var copy = self
            copy.windowSize = min(max(windowSize, 1), 7)
            copy.packetLength = min(max(packetLength, 1), 256)
            copy.maxRetries = min(max(maxRetries, 1), 31)
            copy.t1PerHop = max(finite(t1PerHop, 4), 0.01)
            copy.minimumT1 = max(finite(minimumT1, 2), 0.01)
            copy.maximumT1 = max(finite(maximumT1, 60), copy.minimumT1)
            copy.responseDelay = finite(responseDelay, 1.5)
            copy.idleTimeout = max(finite(idleTimeout, 180), 1)
            copy.acknowledgementSpacing = min(finite(acknowledgementSpacing, 0), 5)
            return copy
        }
    }

    public struct Statistics: Sendable, Hashable {
        public var framesSent = 0
        public var framesReceived = 0
        public var iFramesSent = 0
        /// I frames sent again (go-back-N after REJ or timer recovery).
        public var iFramesRetransmitted = 0
        /// I frames received in sequence and delivered.
        public var iFramesReceived = 0
        /// I frames dropped as out of sequence (lost predecessor or duplicate).
        public var iFramesOutOfSequence = 0
        /// I frames dropped because they carried the expected N(S) before the
        /// peer could have reused it: old copies overtaken on the way.
        public var iFramesStale = 0
        /// I frames dropped because the own receiver was busy.
        public var iFramesRefusedBusy = 0
        public var rejSent = 0
        public var rejReceived = 0
        public var rnrReceived = 0
        public var pollsSent = 0
        public var t1Timeouts = 0
        public var linkResets = 0
        /// Bytes acknowledged by the peer.
        public var bytesAcknowledged = 0
        /// Bytes delivered to the user.
        public var bytesDelivered = 0
        /// The smoothed round-trip time and the current T1 base value.
        public var smoothedRoundTripTime: TimeInterval = 0
        public var currentT1: TimeInterval = 0

        public init() {}
    }

    private struct AcknowledgedSequence: Sendable {
        var sequence: UInt8
        var at: Date
    }

    private struct RecentFrame: Sendable {
        var data: Data
        /// When a frame of ours first carried an N(R) beyond this frame.
        var acknowledgedAt: Date?
    }

    private struct OutstandingFrame: Sendable {
        var data: Data
        var firstSentAt: Date
        var retransmitted = false
    }

    // MARK: Properties

    public let localAddress: AX25Address
    public let remoteAddress: AX25Address
    /// The digipeaters our frames go through, in order (H bits cleared).
    public let path: [AX25Address]
    public let parameters: Parameters
    /// Whether a SABM is accepted while disconnected (otherwise it is answered with DM).
    public var acceptsIncoming: Bool

    public private(set) var state: State = .disconnected
    /// Timer recovery sub-state of ``State/connected``: a poll is outstanding.
    public private(set) var isInTimerRecovery = false
    public private(set) var statistics = Statistics()
    /// V(R): the next expected N(S).
    public private(set) var vr: UInt8 = 0
    /// V(A): the oldest unacknowledged N(S).
    public private(set) var va: UInt8 = 0
    /// The peer sent RNR.
    public private(set) var isPeerBusy = false
    public private(set) var isOwnBusy = false
    /// Retry count (RC).
    public private(set) var retryCount = 0
    /// The smoothed round-trip time.
    public private(set) var smoothedRoundTripTime: TimeInterval

    private var window: [OutstandingFrame] = []
    /// How many frames of `window` count as sent since the last retransmission request.
    private var windowSent = 0
    private var queue: [UInt8] = []
    private var queueHead = 0
    private var rejectException = false
    private var ackPending = false
    private var layer3Initiated = false
    private var releasePending = false
    private var t1Deadline: Date?
    private var t3Deadline: Date?
    private var ackDeadline: Date?
    /// N(R) values that were V(A) until recently, to recognise overtaken frames.
    private var recentlyAcknowledged: [AcknowledgedSequence] = []
    /// I frames accepted since the link was (re-)established; a UA received
    /// while connected resets the link only when this is not 0.
    private var iFramesAcceptedSinceEstablished = 0
    /// The last frame accepted under each N(S), and when our N(R) first
    /// acknowledged it, to recognise late copies of it (see ``receiveInformation(_:ns:nr:now:_:)``).
    private var recentFrames: [UInt8: RecentFrame] = [:]
    /// How long after our acknowledgement the peer's next frame with the same
    /// N(S) arrived, for the last few reuses: the peer cannot be quicker than a
    /// round trip, so half the shortest one bounds the "too early" test.
    private var reuseDelays: [TimeInterval] = []
    /// An N(S) whose in-sequence copy was dropped once as a likely stale copy;
    /// the next one with that N(S) is accepted (it is then a retransmission).
    private var droppedStaleCopy: UInt8?
    /// The time of the input being handled (frames are sent at it).
    private var transmitTime = Date.distantPast
    /// The last round-trip times measured, for recognising delayed N(R)s.
    private var roundTripSamples: [TimeInterval] = []
    /// N(R)s in a row that came too early to be current.
    private var earlyAcknowledgements = 0
    /// The N(R) and time of our last frame that carried one.
    private var lastNRSent: (nr: UInt8, at: Date)?
    /// A REJ that waits for ``Parameters/acknowledgementSpacing``; sent with
    /// the pending acknowledgement unless the gap was filled meanwhile.
    private var rejectDeferred = false
    /// SABMs sent in the current set-up attempt.
    private var sabmsSent = 0
    /// UAs still to be expected for repeated SABMs of the last set-up.
    private var lateUAsExpected = 0

    // MARK: Init

    /// A disconnected link. `path` is the digipeater path of our transmissions
    /// (H bits are cleared); at most eight digipeaters are used.
    public init(local: AX25Address, remote: AX25Address, path: [AX25Address] = [],
                parameters: Parameters = .radio1200, acceptsIncoming: Bool = true) {
        func plain(_ address: AX25Address) -> AX25Address {
            var copy = address
            copy.flag = false
            return copy
        }
        self.localAddress = plain(local)
        self.remoteAddress = plain(remote)
        self.path = path.prefix(AX25Packet.maxDigipeaters).map(plain)
        self.parameters = parameters.normalized
        self.acceptsIncoming = acceptsIncoming
        self.smoothedRoundTripTime = self.parameters.t1PerHop * Double(self.path.count + 1) / 2
        statistics.smoothedRoundTripTime = smoothedRoundTripTime
    }

    // MARK: Queries

    /// V(S): the N(S) of the next I frame to send.
    public var vs: UInt8 { UInt8((Int(va) + windowSent) & 7) }

    /// Number of bytes queued and not yet sent.
    public var queuedByteCount: Int { queue.count - queueHead }

    /// Number of sent I frames not yet acknowledged.
    public var unacknowledgedFrameCount: Int { window.count }

    /// Bytes of sent I frames not yet acknowledged.
    public var unacknowledgedByteCount: Int { window.reduce(0) { $0 + $1.data.count } }

    /// Bytes handed to the link that the peer has not acknowledged yet
    /// (queued plus sent but unacknowledged): what a sender that must not run
    /// ahead of the link (e.g. a file upload) still has in flight.
    public var pendingByteCount: Int { queuedByteCount + unacknowledgedByteCount }

    /// The next time at which `tick` has work to do.
    public var nextDeadline: Date? {
        [t1Deadline, t3Deadline, ackDeadline].compactMap { $0 }.min()
    }

    /// The current T1 value, including the retry backoff.
    public var currentT1: TimeInterval {
        let base: TimeInterval
        if parameters.adaptiveT1 {
            base = max(parameters.minimumT1, 2 * smoothedRoundTripTime)
        } else {
            base = max(parameters.minimumT1, parameters.t1PerHop * Double(path.count + 1))
        }
        let backoff = Double(1 << min(retryCount, 6))
        return min(base * backoff, max(parameters.maximumT1, base))
    }

    // MARK: Input handling

    public mutating func handle(_ input: Input) -> [Effect] {
        var out: [Effect] = []
        switch input {
        case let .connect(time), let .disconnect(time, _), let .send(_, time), let .received(_, time),
             let .tick(time), let .setOwnBusy(_, time):
            transmitTime = time
        }
        let now: Date
        switch input {
        case let .connect(time):
            now = time
            connect(now: now, &out)
        case let .disconnect(time, immediately):
            now = time
            disconnect(now: now, immediately: immediately, &out)
        case let .send(data, time):
            now = time
            if state == .connected || state == .awaitingConnection, !releasePending, !data.isEmpty {
                queue.append(contentsOf: data)
                pump(now: now, &out)
            }
        case let .received(packet, time):
            now = time
            if packet.destination == localAddress, packet.source == remoteAddress {
                statistics.framesReceived += 1
                receive(packet, now: now, &out)
            }
        case let .tick(time):
            now = time
            tick(now: now, &out)
        case let .setOwnBusy(busy, time):
            now = time
            setOwnBusy(busy, now: now, &out)
        }
        finish(now: now, &out)
        return out
    }

    // MARK: User requests

    private mutating func connect(now: Date, _ out: inout [Effect]) {
        guard state == .disconnected else { return }
        layer3Initiated = true
        releasePending = false
        resetLinkVariables()
        retryCount = 0
        isOwnBusy = false
        sabmsSent = 0
        lateUAsExpected = 0
        transmitSABM(&out)
        startT1(now: now)
        t3Deadline = nil
        enter(.awaitingConnection, .connectRequested, &out)
    }

    private mutating func disconnect(now: Date, immediately: Bool, _ out: inout [Effect]) {
        switch state {
        case .disconnected:
            return
        case .awaitingConnection:
            discardQueues()
            startRelease(now: now, &out)
        case .connected:
            if immediately || releasePending || (window.isEmpty && queuedByteCount == 0) {
                discardQueues()
                startRelease(now: now, &out)
            } else {
                releasePending = true
            }
        case .awaitingRelease:
            if immediately {
                goDisconnected(.disconnected, &out)
            }
        }
    }

    private mutating func startRelease(now: Date, _ out: inout [Effect]) {
        releasePending = false
        isInTimerRecovery = false
        retryCount = 0
        ackPending = false
        ackDeadline = nil
        t3Deadline = nil
        transmit(.disc, command: true, pollFinal: true, &out)
        startT1(now: now)
        enter(.awaitingRelease, .disconnectRequested, &out)
    }

    private mutating func setOwnBusy(_ busy: Bool, now: Date, _ out: inout [Effect]) {
        guard busy != isOwnBusy else { return }
        isOwnBusy = busy
        guard state == .connected else { return }
        // Tell the peer at once; RNR stops it, RR lets it resume.
        sendSupervisoryResponse(final: false, &out)
    }

    // MARK: Received frames

    private mutating func receive(_ packet: AX25Packet, now: Date, _ out: inout [Effect]) {
        let control = packet.control
        let poll = packet.isCommand && packet.pollFinal
        let pf = packet.pollFinal

        // TEST is answered in every state.
        if control == .test {
            if packet.isCommand {
                transmit(.test, command: false, pollFinal: pf, information: packet.information, &out)
            }
            return
        }

        switch state {
        case .disconnected:
            switch control {
            case .sabm where packet.isCommand:
                if acceptsIncoming {
                    transmit(.ua, command: false, pollFinal: pf, &out)
                    layer3Initiated = false
                    releasePending = false
                    resetLinkVariables()
                    isOwnBusy = false
                    retryCount = 0
                    startT3(now: now)
                    enter(.connected, .incomingConnection, &out)
                } else {
                    transmit(.dm, command: false, pollFinal: pf, &out)
                }
            case .sabme, .disc:
                if packet.isCommand { transmit(.dm, command: false, pollFinal: pf, &out) }
            default:
                if poll { transmit(.dm, command: false, pollFinal: true, &out) }
            }

        case .awaitingConnection:
            switch control {
            case .sabm where packet.isCommand:
                // Both sides connected at once: answer, and wait for the UA to our own SABM.
                transmit(.ua, command: false, pollFinal: pf, &out)
            case .sabme, .disc:
                if packet.isCommand { transmit(.dm, command: false, pollFinal: pf, &out) }
            case .ua where packet.isResponse:
                t1Deadline = nil
                lateUAsExpected = max(sabmsSent - 1, 0)
                sabmsSent = 0
                let reason: Reason = layer3Initiated ? .connected : .reestablished
                resetLinkVariables()
                retryCount = 0
                startT3(now: now)
                enter(.connected, reason, &out)
                pump(now: now, &out)
            case .dm where packet.isResponse:
                discardQueues()
                goDisconnected(layer3Initiated ? .connectRefused : .disconnectedModeReceived, &out)
            default:
                break
            }

        case .awaitingRelease:
            switch control {
            case .sabm, .sabme:
                if packet.isCommand { transmit(.dm, command: false, pollFinal: pf, &out) }
            case .disc where packet.isCommand:
                transmit(.ua, command: false, pollFinal: pf, &out)
            case .ua where packet.isResponse, .dm where packet.isResponse:
                goDisconnected(.disconnected, &out)
            case .i, .rr, .rnr, .rej:
                if poll { transmit(.dm, command: false, pollFinal: true, &out) }
            default:
                break
            }

        case .connected:
            receiveConnected(packet, poll: poll, now: now, &out)
        }
    }

    private mutating func receiveConnected(_ packet: AX25Packet, poll: Bool, now: Date, _ out: inout [Effect]) {
        let pf = packet.pollFinal
        switch packet.control {
        case .sabm where packet.isCommand:
            transmit(.ua, command: false, pollFinal: pf, &out)
            if vr == 0, va == 0 {
                // V(R) and V(A) already have their reset values, and resending the
                // outstanding frames is all a reset would do. Renumbering them instead
                // would desynchronise the link if this SABM is a repeat (our UA was slow
                // or lost) and the peer has already accepted some of them.
                isPeerBusy = false
                rejectException = false
                if iFramesAcceptedSinceEstablished == 0, recentlyAcknowledged.isEmpty {
                    // No I frame exchanged yet: almost always one of several SABMs the
                    // peer sent before our first UA reached it (e.g. queued while we
                    // were suspended). The frames we sent are on their way behind that
                    // UA; sending them again for every repeat would only duplicate
                    // them. If the peer did miss them, T1 recovers them.
                    if window.isEmpty {
                        t1Deadline = nil
                        startT3(now: now)
                    } else if t1Deadline == nil {
                        startT1(now: now)
                    }
                } else {
                    isInTimerRecovery = false
                    windowSent = 0
                    t1Deadline = nil
                    startT3(now: now)
                }
                iFramesAcceptedSinceEstablished = 0
            } else {
                requeueUnacknowledged()
                resetLinkVariables()
                t1Deadline = nil
                startT3(now: now)
            }
            retryCount = 0
            statistics.linkResets += 1
            enter(.connected, .resetByPeer, &out, force: true)
            pump(now: now, &out)
        case .sabme where packet.isCommand:
            transmit(.dm, command: false, pollFinal: pf, &out)
            discardQueues()
            goDisconnected(.disconnectedByPeer, &out)
        case .disc where packet.isCommand:
            transmit(.ua, command: false, pollFinal: pf, &out)
            discardQueues()
            goDisconnected(.disconnectedByPeer, &out)
        case .dm where packet.isResponse:
            discardQueues()
            goDisconnected(.disconnectedModeReceived, &out)
        case .frmr where packet.isResponse:
            establishDataLink(now: now, cause: .frameRejectReceived, &out)
        case .ua where packet.isResponse:
            // Before any data was accepted a UA is a duplicate of the one that set
            // up the link; afterwards the peer has lost the link state (v2.2: DL-ERROR C).
            if lateUAsExpected > 0 {
                // Our SABM was repeated: this UA answers one of the repeats.
                lateUAsExpected -= 1
            } else if iFramesAcceptedSinceEstablished > 0 {
                establishDataLink(now: now, cause: .unexpectedUA, &out)
            }
        case .ua, .xid, .srej, .ui, .test:
            // XID and SREJ are not used by v2.0.
            break
        case let .unknownU(raw) where packet.isCommand:
            let info = AX25Packet.FrameRejectInfo(
                rejectedControl: raw | (pf ? AX25Control.pfBit : 0), rejectedWasResponse: false,
                vs: vs, vr: vr, w: true)
            transmit(.frmr, command: false, pollFinal: pf, information: info.encoded, &out)
        case .rr, .rnr, .rej:
            receiveSupervisory(packet, poll: poll, now: now, &out)
        case let .i(ns, nr):
            receiveInformation(packet, ns: ns, nr: nr, now: now, &out)
        default:
            break
        }
    }

    private mutating func receiveSupervisory(_ packet: AX25Packet, poll: Bool, now: Date, _ out: inout [Effect]) {
        guard let nr = packet.control.nr else { return }
        let final = packet.isResponse && packet.pollFinal
        switch classify(nr: nr, now: now) {
        case .valid:
            break
        case .invalid:
            establishDataLink(now: now, cause: .invalidNR, &out)
            return
        case .stale:
            // An old frame overtaken by newer ones: only answer a poll.
            if poll { sendSupervisoryResponse(final: true, &out) }
            return
        }
        let isReject: Bool
        switch packet.control {
        case .rnr:
            isPeerBusy = true
            statistics.rnrReceived += 1
            isReject = false
        case .rej:
            isPeerBusy = false
            statistics.rejReceived += 1
            isReject = true
        default:
            isPeerBusy = false
            isReject = false
        }
        if poll {
            sendSupervisoryResponse(final: true, &out)
        }
        if isInTimerRecovery {
            if final {
                t1Deadline = nil
                acknowledge(nr: nr, now: now)
                isInTimerRecovery = false
                retryCount = 0
                if window.isEmpty {
                    if isPeerBusy && queuedByteCount > 0 { startT1(now: now) } else { startT3(now: now) }
                } else if isPeerBusy {
                    startT1(now: now)
                } else {
                    invokeRetransmission(now: now, &out)
                }
            } else {
                acknowledge(nr: nr, now: now)
                if isReject, !window.isEmpty {
                    invokeRetransmission(now: now, &out)
                }
            }
        } else if isReject {
            acknowledge(nr: nr, now: now)
            t1Deadline = nil
            if window.isEmpty {
                startT3(now: now)
            } else {
                invokeRetransmission(now: now, &out)
                if t1Deadline == nil { startT1(now: now) }
            }
        } else {
            checkIFrameAcknowledged(nr: nr, now: now)
        }
        pump(now: now, &out)
    }

    private mutating func receiveInformation(_ packet: AX25Packet, ns: UInt8, nr: UInt8, now: Date,
                                             _ out: inout [Effect]) {
        guard packet.isCommand else { return }
        switch classify(nr: nr, now: now) {
        case .invalid:
            establishDataLink(now: now, cause: .invalidNR, &out)
            return
        case .stale:
            break
        case .valid:
            if isInTimerRecovery {
                acknowledge(nr: nr, now: now)
            } else {
                checkIFrameAcknowledged(nr: nr, now: now)
            }
        }
        let poll = packet.pollFinal
        if isOwnBusy {
            statistics.iFramesRefusedBusy += 1
            if poll { sendSupervisoryResponse(final: true, &out) }
        } else if ns == vr, droppedStaleCopy != ns, isStaleCopy(packet.information, ns: ns, now: now) {
            // The peer cannot have reused this N(S) yet: it is an old copy of the
            // frame we accepted under it a cycle ago, delayed on the way
            // (reordering, repeated go-back-N on IP links), not the next frame.
            // Dropped once; a retransmission with this N(S) is then accepted.
            droppedStaleCopy = ns
            statistics.iFramesOutOfSequence += 1
            statistics.iFramesStale += 1
            if poll {
                sendSupervisoryResponse(final: true, &out)
            } else if !ackPending {
                ackPending = true
                ackDeadline = now.addingTimeInterval(parameters.responseDelay)
            }
        } else if ns != vr, isStaleCopy(packet.information, ns: ns, now: now) {
            // A late copy of a frame we already have: no REJ, which would only
            // make the peer send its whole window once more (and on an IP link
            // set off more copies and more REJs).
            statistics.iFramesOutOfSequence += 1
            if poll {
                sendSupervisoryResponse(final: true, &out)
            } else if !ackPending {
                ackPending = true
                ackDeadline = now.addingTimeInterval(parameters.responseDelay)
            }
        } else if ns == vr {
            if let acknowledged = recentFrames[ns]?.acknowledgedAt {
                reuseDelays.append(now.timeIntervalSince(acknowledged))
                if reuseDelays.count > 32 { reuseDelays.removeFirst(reuseDelays.count - 32) }
            }
            droppedStaleCopy = nil
            recentFrames[ns] = RecentFrame(data: packet.information)
            vr = (vr + 1) & 7
            rejectException = false
            iFramesAcceptedSinceEstablished += 1
            statistics.iFramesReceived += 1
            statistics.bytesDelivered += packet.information.count
            if !packet.information.isEmpty {
                out.append(.deliver(packet.information))
            }
            if poll {
                sendSupervisoryResponse(final: true, &out)
            } else {
                ackPending = true
                ackDeadline = now.addingTimeInterval(parameters.responseDelay)
            }
        } else {
            statistics.iFramesOutOfSequence += 1
            if rejectException {
                if poll { sendSupervisoryResponse(final: true, &out) }
            } else {
                rejectException = true
                if !poll, let due = spacedAcknowledgementTime() {
                    rejectDeferred = true
                    ackPending = true
                    ackDeadline = due
                } else {
                    sendReject(final: poll, &out)
                }
            }
        }
        pump(now: now, &out)
    }

    /// Whether a frame with N(S) `ns` is a late copy of the frame accepted
    /// under that N(S) before. A peer with a window of at most 7 sends new data
    /// under it only after our N(R) beyond the old frame reached it: so the
    /// frame is stale when we have not sent such an N(R) yet, or when it comes
    /// sooner after it than half the quickest reuse seen so far. To be safe
    /// for files with repeating content, only a copy with the same data counts.
    private func isStaleCopy(_ data: Data, ns: UInt8, now: Date) -> Bool {
        guard let recent = recentFrames[ns], recent.data == data else { return false }
        guard let acknowledged = recent.acknowledgedAt else { return true }
        guard let quickest = reuseDelays.min() else { return false }
        return now.timeIntervalSince(acknowledged) < quickest / 2
    }

    // MARK: Timers

    private mutating func tick(now: Date, _ out: inout [Effect]) {
        if let due = ackDeadline, now >= due {
            ackDeadline = nil
            if ackPending, state == .connected {
                sendPendingAcknowledgement(now: now, &out)
            }
            if ackDeadline == nil { ackPending = false }
        }
        if let due = t1Deadline, now >= due {
            t1Deadline = nil
            t1Expired(now: now, &out)
        }
        if let due = t3Deadline, now >= due {
            t3Deadline = nil
            if state == .connected, !isInTimerRecovery, t1Deadline == nil {
                retryCount = 0
                isInTimerRecovery = true
                transmitEnquiry(now: now, &out)
            }
        }
    }

    private mutating func t1Expired(now: Date, _ out: inout [Effect]) {
        statistics.t1Timeouts += 1
        switch state {
        case .disconnected:
            break
        case .awaitingConnection:
            if retryCount >= parameters.maxRetries {
                discardQueues()
                goDisconnected(.retriesExceeded, &out)
            } else {
                retryCount += 1
                transmitSABM(&out)
                startT1(now: now)
            }
        case .awaitingRelease:
            if retryCount >= parameters.maxRetries {
                goDisconnected(.retriesExceeded, &out)
            } else {
                retryCount += 1
                transmit(.disc, command: true, pollFinal: true, &out)
                startT1(now: now)
            }
        case .connected:
            if !isInTimerRecovery {
                retryCount = 1
                isInTimerRecovery = true
                transmitEnquiry(now: now, &out)
            } else if retryCount >= parameters.maxRetries {
                transmit(.dm, command: false, pollFinal: false, &out)
                discardQueues()
                goDisconnected(.retriesExceeded, &out)
            } else {
                retryCount += 1
                transmitEnquiry(now: now, &out)
            }
        }
    }

    private mutating func startT1(now: Date) {
        t1Deadline = now.addingTimeInterval(currentT1)
        t3Deadline = nil
    }

    private mutating func startT3(now: Date) {
        t3Deadline = now.addingTimeInterval(parameters.idleTimeout)
    }

    // MARK: Sequence handling

    private enum NRCheck {
        case valid
        /// Outside the window, but an N(R) the peer sent shortly before: the
        /// frame was overtaken by a newer one (reordering on IP links).
        case stale
        case invalid
    }

    /// Valid: V(A) ≤ N(R) ≤ highest V(S) sent, modulo 8.
    private mutating func classify(nr: UInt8, now: Date) -> NRCheck {
        let count = Int((nr &- va) & 7)
        if count <= window.count {
            // The peer cannot acknowledge a frame sooner than a round trip after
            // we first sent it. An N(R) that would do so is an old one, delayed
            // past newer ones (reordering on IP links), that only looks like an
            // acknowledgement because sequence numbers wrap: taking it would
            // drop frames the peer never received.
            if count > 0, let quickest = roundTripSamples.min(),
               now.timeIntervalSince(window[count - 1].firstSentAt) < quickest / 2 {
                // Should the round trip really have become much shorter, the
                // samples are forgotten after a few such N(R)s.
                earlyAcknowledgements += 1
                if earlyAcknowledgements >= 3 { roundTripSamples.removeAll() }
                return .stale
            }
            earlyAcknowledgements = 0
            return .valid
        }
        let horizon = now.addingTimeInterval(-2 * currentT1)
        if recentlyAcknowledged.contains(where: { $0.sequence == nr && $0.at >= horizon }) { return .stale }
        return .invalid
    }

    /// Drops acknowledged frames up to `nr` and updates the round-trip estimate.
    private mutating func acknowledge(nr: UInt8, now: Date) {
        let count = Int((nr &- va) & 7)
        guard count > 0, count <= window.count else { return }
        // Frames sent only once give a valid sample even when acknowledged during
        // timer recovery; without it a T1 shorter than the round trip never grows.
        if let sample = window[..<count].last(where: { !$0.retransmitted }) {
            let rtt = now.timeIntervalSince(sample.firstSentAt)
            if rtt >= 0, rtt.isFinite {
                if !isInTimerRecovery {
                    // An answer to our poll comes T1 late; only the peer's own
                    // acknowledgements tell how quick a round trip can be.
                    roundTripSamples.append(rtt)
                    if roundTripSamples.count > 16 { roundTripSamples.removeFirst(roundTripSamples.count - 16) }
                }
                smoothedRoundTripTime = smoothedRoundTripTime * 7 / 8 + rtt / 8
                statistics.smoothedRoundTripTime = smoothedRoundTripTime
            }
        }
        for (offset, frame) in window[..<count].enumerated() {
            statistics.bytesAcknowledged += frame.data.count
            recentlyAcknowledged.append(AcknowledgedSequence(sequence: UInt8((Int(va) + offset) & 7), at: now))
        }
        if recentlyAcknowledged.count > 7 {
            recentlyAcknowledged.removeFirst(recentlyAcknowledged.count - 7)
        }
        window.removeFirst(count)
        windowSent = max(0, windowSent - count)
        va = nr & 7
    }

    /// The v2.2 "check I frame acknowledged" procedure (connected, no timer recovery).
    private mutating func checkIFrameAcknowledged(nr: UInt8, now: Date) {
        if isPeerBusy {
            acknowledge(nr: nr, now: now)
            if window.isEmpty && queuedByteCount == 0 {
                if t1Deadline != nil { t1Deadline = nil; startT3(now: now) }
            } else if t1Deadline == nil {
                startT1(now: now)
            }
        } else if Int((nr &- va) & 7) == window.count {
            acknowledge(nr: nr, now: now)
            t1Deadline = nil
            startT3(now: now)
        } else if nr != va {
            acknowledge(nr: nr, now: now)
            startT1(now: now)
        }
    }

    /// Go back to V(A): resend all outstanding frames.
    private mutating func invokeRetransmission(now: Date, _ out: inout [Effect]) {
        windowSent = 0
        pump(now: now, &out)
    }

    /// Sends outstanding retransmissions and, outside timer recovery, new I frames
    /// while the window and the peer allow.
    private mutating func pump(now: Date, _ out: inout [Effect]) {
        guard state == .connected, !isPeerBusy else { return }
        while windowSent < window.count {
            window[windowSent].retransmitted = true
            statistics.iFramesRetransmitted += 1
            sendIFrame(window[windowSent].data, ns: vs, now: now, &out)
            windowSent += 1
        }
        guard !isInTimerRecovery else { return }
        while window.count < parameters.windowSize, queuedByteCount > 0 {
            let end = min(queue.count, queueHead + parameters.packetLength)
            let data = Data(queue[queueHead ..< end])
            queueHead = end
            if queueHead == queue.count {
                queue.removeAll(keepingCapacity: true)
                queueHead = 0
            } else if queueHead > 8192 {
                queue.removeFirst(queueHead)
                queueHead = 0
            }
            window.append(OutstandingFrame(data: data, firstSentAt: now))
            sendIFrame(data, ns: vs, now: now, &out)
            windowSent += 1
        }
    }

    private mutating func sendIFrame(_ data: Data, ns: UInt8, now: Date, _ out: inout [Effect]) {
        statistics.iFramesSent += 1
        transmit(.i(ns: ns, nr: vr), command: true, pollFinal: false, pid: AX25Packet.noLayer3PID,
                 information: data, &out)
        if !rejectDeferred {
            // The N(R) rides on the I frame; a deferred REJ still has to go out.
            ackPending = false
            ackDeadline = nil
        }
        if t1Deadline == nil { startT1(now: now) }
    }

    /// RR or RNR command with P=1; starts T1.
    private mutating func transmitEnquiry(now: Date, _ out: inout [Effect]) {
        statistics.pollsSent += 1
        let control: AX25Control = isOwnBusy ? .rnr(nr: vr) : .rr(nr: vr)
        transmit(control, command: true, pollFinal: true, &out)
        ackPending = false
        ackDeadline = nil
        startT1(now: now)
    }

    /// RR or RNR response with the given F bit.
    private mutating func sendSupervisoryResponse(final: Bool, _ out: inout [Effect]) {
        let control: AX25Control = isOwnBusy ? .rnr(nr: vr) : .rr(nr: vr)
        transmit(control, command: false, pollFinal: final, &out)
        ackPending = false
        ackDeadline = nil
        rejectDeferred = false
    }

    private mutating func sendReject(final: Bool, _ out: inout [Effect]) {
        statistics.rejSent += 1
        transmit(.rej(nr: vr), command: false, pollFinal: final, &out)
        ackPending = false
        ackDeadline = nil
        rejectDeferred = false
    }

    /// When an acknowledgement with the current N(R) may go out at the
    /// earliest, if that is later than now (see ``Parameters/acknowledgementSpacing``).
    private func spacedAcknowledgementTime() -> Date? {
        guard parameters.acknowledgementSpacing > 0, let last = lastNRSent, last.nr != vr else { return nil }
        let due = last.at.addingTimeInterval(parameters.acknowledgementSpacing)
        return due > transmitTime ? due : nil
    }

    /// The acknowledgement (or deferred REJ) whose time has come, or later
    /// when the last one went out too recently.
    private mutating func sendPendingAcknowledgement(now: Date, _ out: inout [Effect]) {
        if let due = spacedAcknowledgementTime() {
            ackPending = true
            ackDeadline = due
            return
        }
        if rejectDeferred, rejectException, !isOwnBusy {
            sendReject(final: false, &out)
        } else {
            sendSupervisoryResponse(final: false, &out)
        }
    }

    /// Re-establishes the link after a protocol error (v2.2 "establish data link").
    private mutating func establishDataLink(now: Date, cause: LinkResetCause, _ out: inout [Effect]) {
        statistics.linkResets += 1
        requeueUnacknowledged()
        resetLinkVariables()
        layer3Initiated = false
        retryCount = 0
        sabmsSent = 0
        lateUAsExpected = 0
        transmitSABM(&out)
        startT1(now: now)
        enter(.awaitingConnection, .linkReset(cause), &out)
    }

    private mutating func resetLinkVariables() {
        va = 0
        vr = 0
        window.removeAll()
        windowSent = 0
        rejectException = false
        isPeerBusy = false
        ackPending = false
        ackDeadline = nil
        isInTimerRecovery = false
        recentlyAcknowledged.removeAll()
        iFramesAcceptedSinceEstablished = 0
        recentFrames.removeAll()
        reuseDelays.removeAll()
        lastNRSent = nil
        rejectDeferred = false
        droppedStaleCopy = nil
    }

    /// Puts unacknowledged data back in front of the queue (for a link reset).
    private mutating func requeueUnacknowledged() {
        guard !window.isEmpty else { return }
        var bytes: [UInt8] = []
        for frame in window { bytes.append(contentsOf: frame.data) }
        bytes.append(contentsOf: queue[queueHead...])
        queue = bytes
        queueHead = 0
        window.removeAll()
        windowSent = 0
    }

    private mutating func discardQueues() {
        queue.removeAll()
        queueHead = 0
        window.removeAll()
        windowSent = 0
        releasePending = false
    }

    /// Ends the link at once without sending anything (for the link manager:
    /// a replaced link, or a channel that cannot transmit). Queued data is dropped.
    mutating func terminate(_ reason: Reason) -> [Effect] {
        guard state != .disconnected else { return [] }
        var out: [Effect] = []
        discardQueues()
        goDisconnected(reason, &out)
        return out
    }

    // MARK: Helpers

    private mutating func finish(now: Date, _ out: inout [Effect]) {
        if state == .connected, releasePending, !isInTimerRecovery, window.isEmpty, queuedByteCount == 0 {
            startRelease(now: now, &out)
        }
        // A busy peer is polled on T1 while we have something for it.
        if state == .connected, isPeerBusy, t1Deadline == nil, !window.isEmpty || queuedByteCount > 0 {
            startT1(now: now)
        }
        if ackPending, let due = ackDeadline, now >= due, state == .connected {
            sendPendingAcknowledgement(now: now, &out)
        }
        statistics.currentT1 = currentT1
    }

    private mutating func transmitSABM(_ out: inout [Effect]) {
        sabmsSent += 1
        transmit(.sabm, command: true, pollFinal: true, &out)
    }

    private mutating func goDisconnected(_ reason: Reason, _ out: inout [Effect]) {
        sabmsSent = 0
        lateUAsExpected = 0
        t1Deadline = nil
        t3Deadline = nil
        ackDeadline = nil
        ackPending = false
        isInTimerRecovery = false
        releasePending = false
        retryCount = 0
        enter(.disconnected, reason, &out)
        statistics.currentT1 = currentT1
        out.append(.linkStatistics(statistics))
    }

    private mutating func enter(_ newState: State, _ reason: Reason, _ out: inout [Effect], force: Bool = false) {
        guard force || newState != state else { return }
        state = newState
        out.append(.stateChanged(newState, reason: reason))
    }

    private mutating func transmit(_ control: AX25Control, command: Bool, pollFinal: Bool, pid: UInt8? = nil,
                                   information: Data = Data(), _ out: inout [Effect]) {
        guard let packet = try? AX25Packet(destination: remoteAddress, source: localAddress, digipeaters: path,
                                           commandResponse: command ? .command : .response, control: control,
                                           pollFinal: pollFinal, pid: pid, information: information)
        else { return }
        statistics.framesSent += 1
        if let nr = control.nr {
            lastNRSent = (nr, transmitTime)
            for (ns, frame) in recentFrames where frame.acknowledgedAt == nil {
                recentFrames[ns]?.acknowledgedAt = transmitTime
            }
        }
        out.append(.transmit(packet))
    }
}
