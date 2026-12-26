// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI

/// Round badge with the letters of a callsign's suffix (`DL1XYZ` → `XY`),
/// coloured by the callsign so the same station always looks the same.
struct CallsignAvatar: View {
    let callsign: String
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            Circle().fill(
                LinearGradient(colors: [color.opacity(0.85), color],
                               startPoint: .topLeading, endPoint: .bottomTrailing))
            Text(letters)
                .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.5)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var letters: String {
        let call = callsign.split(separator: "-").first.map(String.init) ?? callsign
        if let digit = call.lastIndex(where: \.isNumber) {
            let suffix = call[call.index(after: digit)...]
            if !suffix.isEmpty { return String(suffix.prefix(2)) }
        }
        return String(call.prefix(2))
    }

    private var color: Color {
        let palette: [Color] = [.blue, .indigo, .purple, .pink, .orange, .teal, .green, .cyan, .mint, .brown]
        var hash: UInt32 = 5381
        for byte in callsign.uppercased().utf8 { hash = (hash &* 33) &+ UInt32(byte) }
        return palette[Int(hash % UInt32(palette.count))]
    }
}

/// Small rounded label with a board name.
struct BoardTag: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
            .foregroundStyle(Color.accentColor)
    }
}

/// "Heute 21:18", "Gestern", "Fr., 5. Dez." – short dates for lists.
enum ShortDate {
    static func text(_ date: Date?, time: String? = nil) -> String {
        guard let date else { return time ?? "" }
        // Dates from the mailbox are days in UTC.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let day = utc.dateComponents([.year, .month, .day], from: date)
        let today = utc.dateComponents([.year, .month, .day], from: Date())
        let yesterday = utc.dateComponents([.year, .month, .day], from: Date().addingTimeInterval(-86_400))
        if day == today { return time ?? "Heute" }
        if day == yesterday { return "Gestern" }
        let style = Date.FormatStyle(timeZone: TimeZone(identifier: "UTC")!).day().month(.abbreviated)
        return date.formatted(day.year == today.year ? style : style.year(.twoDigits))
    }

    /// When the mailbox stored the message, in local time:
    /// "26. Dezember 2026, 14:00 Uhr".
    static func stored(_ message: Message) -> String {
        let utc = TimeZone(identifier: "UTC")!
        if let moment = message.storedAt {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let c = calendar.dateComponents([.hour, .minute], from: moment)
            let day = moment.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .current))
            return day + String(format: ", %02d:%02d Uhr", c.hour ?? 0, c.minute ?? 0)
        }
        guard let date = message.date else { return message.time ?? "" }
        let day = date.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: utc))
        guard let time = message.time else { return day }
        return "\(day), \(time.filter { $0.isNumber || $0 == ":" }) Uhr"
    }
}

/// "Stand: vor 5 Minuten" under lists that come from the cache.
struct UpdatedFooter: View {
    let date: Date?

    var body: some View {
        if let date {
            Text("Stand: \(date.formatted(.relative(presentation: .named)))")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        }
    }
}
