// Copyright 2026 the ios-aprs authors
// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

/// Errors thrown while building, decoding or converting AX.25 frames.
public enum AX25Error: Error, Hashable, Sendable {
    // MARK: Building addresses and frames

    /// The callsign is not 1–6 characters `A`–`Z`/`0`–`9`, or the SSID is not a number 0–15.
    case invalidCallsign(String)
    /// More than ``AX25Packet/maxDigipeaters`` digipeater addresses.
    case tooManyDigipeaters(Int)

    // MARK: Decoding frames

    /// The input ended inside the address field or before the control/PID bytes.
    case truncatedFrame
    /// The address at `index` (0 = destination, 1 = source, 2… = digipeaters)
    /// contains a byte that is not a shifted `A`–`Z`/`0`–`9`/space, or bad padding.
    case invalidAddress(index: Int)
    /// The address field ended (extension bit set) before the source address.
    case missingSourceAddress

    // MARK: AXUDP

    /// A datagram too short to hold even the frame check sequence.
    case datagramTooShort(length: Int)
    /// The frame check sequence does not match the frame contents.
    case fcsMismatch(computed: UInt16, received: UInt16)
}
