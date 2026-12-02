import Foundation

/// A finished job as shown on Lalamove's Record → Completed tab (amount = your actual earnings).
struct CompletedJob: Codable, Equatable {
    let id: String
    let route: String
    let amount: Double
    let when: String
    let today: Bool
}

enum DayParsers {
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static let whenRx = rx(#"^(today|yesterday|\d{1,2}\s[a-z]{3})\s*,\s*\d{1,2}:\d{2}"#)
    private static let idRx = rx(#"#\s?(\d{8,})"#)
    private static let amountRx = rx(#"S\s?\$\s?(\d{1,3}[.,]\d{2})"#)
    private static let timeRx = rx(#"(today|tomorrow)?[^\d]*(\d{1,2}):(\d{2})\s*(am|pm)?"#)
    private static let bookedRx = rx(#"BOOKED[:;]?\s*(.*)$"#)
    private static let rangeRx = rx(#"(\d{2})(\d{2})\s?-\s?(\d{2})(\d{2})"#)

    private static func groups(_ r: NSRegularExpression, _ s: String) -> [String]? {
        let ns = NSRange(s.startIndex..., in: s)
        guard let m = r.firstMatch(in: s, range: ns) else { return nil }
        return (1..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }

    /// Completed tab: tab labels at the top plus "Completed" card headers.
    static func isCompletedTab(_ lines: [OcrLine]) -> Bool {
        OfferParser.isRecordScreen(lines) && !OfferParser.hasInProgress(lines) &&
            lines.filter { $0.text.trimmingCharacters(in: .whitespaces).lowercased() == "completed" }.count >= 2
    }

    static func completed(_ lines: [OcrLine]) -> [CompletedJob] {
        let sorted = lines.sorted { ($0.top / 12, $0.left) < ($1.top / 12, $1.left) }
        var out: [CompletedJob] = []
        var when: String? = nil, id: String? = nil, places: [String] = []
        for line in sorted {
            let t = OfferParser.cleanPlace(line.text.trimmingCharacters(in: .whitespaces))
            if groups(whenRx, t) != nil { when = t; id = nil; places = []; continue }
            if let g = groups(idRx, t) { id = g[0]; continue }
            if let a = groups(amountRx, t), let w = when, let i = id,
               let v = Double(a[0].replacingOccurrences(of: ",", with: ".")) {
                let route = places.count >= 2 ? "\(places[0]) → \(places[1])" : places.joined(separator: " → ")
                out.append(CompletedJob(id: i, route: route, amount: v, when: w, today: w.lowercased().hasPrefix("today")))
                when = nil; id = nil; places = []
                continue
            }
            if when != nil, OfferParser.isPlace(t) { places.append(t) }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.id).inserted }
    }

    /// "Today, 9:30 AM" / "Tomorrow, 7:15 AM" → a date.
    static func scheduledDate(_ label: String, now: Date = Date()) -> Date? {
        guard let g = groups(timeRx, label), var h = Int(g[1]), let m = Int(g[2]) else { return nil }
        let ampm = g[3].lowercased()
        if ampm == "pm" && h < 12 { h += 12 }
        if ampm == "am" && h == 12 { h = 0 }
        let cal = Calendar.current
        var day = cal.startOfDay(for: now)
        if g[0].lowercased() == "tomorrow" { day = cal.date(byAdding: .day, value: 1, to: day)! }
        return cal.date(bySettingHour: h, minute: m, second: 0, of: day)
    }

    /// "BOOKED: 0930-1139 1400-1530" (times today) → minutes-of-day ranges.
    static func booked(_ lines: [OcrLine]) -> [(Int, Int)]? {
        for l in lines {
            guard let g = groups(bookedRx, l.text) else { continue }
            let rest = g[0]
            if rest.uppercased().contains("NONE") { return [] }
            var out: [(Int, Int)] = []
            for m in rangeRx.matches(in: rest, range: NSRange(rest.startIndex..., in: rest)) {
                let v = (1...4).compactMap { Range(m.range(at: $0), in: rest).flatMap { Int(rest[$0]) } }
                if v.count == 4 { out.append((v[0] * 60 + v[1], v[2] * 60 + v[3])) }
            }
            return out
        }
        return nil
    }
}
