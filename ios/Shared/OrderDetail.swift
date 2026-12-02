import Foundation

/// One stop on Lalamove's order-details screen: area name + full address.
struct DetailStop: Equatable {
    let name: String
    var address: String
}

/// What the order-details screen ("Slide to Take Order") shows.
struct OrderDetail {
    let stops: [DetailStop]      // in order: pickup, middle stops, final drop
    let tripKm: Double?          // Lalamove's own route distance, e.g. 37.9
    let fare: Double
    let priority: Double
    let cash: Bool
    let scheduled: String?       // "Today, 9:30 AM"
    let type: String?            // Regular / Priority / Pooling
    let noStacking: Bool         // notes say no other tasks in between
    var key: String { "detail|\(stops.first?.address ?? "")|\(stops.last?.address ?? "")|\(fare)" }
}

/// Kind of place, from the address. Decides how long a stop takes and what parking costs.
enum StopKind: String {
    case hdb, landed, building, industrial, mall, office

    var minutes: Double {
        switch self {
        case .hdb, .landed: return 5
        case .building, .industrial: return 8
        case .mall, .office: return 12
        }
    }
    var parking: Double {
        switch self {
        case .hdb, .landed, .industrial: return 0
        case .building: return 0.5
        case .mall: return 1.5
        case .office: return 2.0
        }
    }
    var icon: String {
        switch self {
        case .hdb, .landed: return "🏠"
        case .building, .industrial: return "🏭"
        case .mall: return "🏬"
        case .office: return "🏢"
        }
    }
    var label: String {
        switch self {
        case .hdb: return "HDB"
        case .landed: return "landed/street"
        case .building: return "building/condo"
        case .industrial: return "industrial"
        case .mall: return "mall"
        case .office: return "office"
        }
    }
}

enum StopClassifier {
    private static let office = ["tower", "building", "bldg", "business park", "one-north", "one north", "fusionopolis", "galaxis",
                                 "biopolis", "mapletree", "marina bay", "marina one", "marina boulevard", "straits view", "raffles",
                                 "shenton", "robinson", "cecil st", "anson", "suntec tower", "corporate", "office", "show gallery",
                                 "changi business", "science park", "the metropolis", "capitaspring"]
    private static let industrial = ["industrial", " ind ", "ind.", "complex", "techpoint", "tech point", "tech park", "techplace",
                                     "techlink", "warehouse", "logistics", "factory", "kallang way", "kallang pudding", "genting",
                                     "sin ming", "ubi ", "ubi,", "kaki bukit", "loyang", "tuas", "pioneer", "defu", "woodlands loop",
                                     "aerospace", "ang mo kio st 6", "ang mo kio ind", "toa payoh lor 8", "bendemeer rd", "jalan besar plaza",
                                     "mandai estate", "sungei kadut", "joo koon", "benoi", "gul ", "playfair", "lorong 3 geylang"]
    private static let mall = [" mall", "plaza", "shopping", "junction", "city square", "centrepoint", "centre", "center",
                               "waterway point", "compass one", " nex ", "jewel", "vivocity", "suntec city", "ion orchard",
                               "paragon", "tampines one", "jurong point", "causeway point", "northpoint", "hougang mall",
                               "heartland mall", "#b1", "#b2", "#b3", "#b4", "food court", "hawker"]

    private static let postalRx = try! NSRegularExpression(pattern: #"\b(\d{6})\b"#)
    private static let houseRx = try! NSRegularExpression(pattern: #"(?:^|,\s*)(\d{1,4})[A-Za-z]?\s+[A-Za-z]"#)

    private static func first(_ r: NSRegularExpression, _ s: String) -> String? {
        let ns = NSRange(s.startIndex..., in: s)
        guard let m = r.firstMatch(in: s, range: ns), let rg = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[rg])
    }

    /// HDB blocks have the block number as the postal code's last 3 digits: "63 Kallang Bahru, 330063".
    static func isHDBNumber(_ address: String) -> Bool {
        guard let postal = first(postalRx, address), let house = first(houseRx, address), let n = Int(house), n > 0 else { return false }
        return postal.hasSuffix(String(format: "%03d", n % 1000))
    }

    static func classify(name: String, address: String) -> StopKind {
        let t = " " + (name + " " + address).lowercased() + " "
        if office.contains(where: { t.contains($0) }) { return .office }
        if industrial.contains(where: { t.contains($0) }) { return .industrial }
        if mall.contains(where: { t.contains($0) }) { return .mall }
        if t.contains("blk ") || t.contains(" block") || isHDBNumber(address) { return .hdb }
        if !address.contains("#") { return .landed }          // street address with no unit: house / shophouse
        return .building                                      // unit number, not HDB: condo or building
    }
}

enum DetailParser {
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static let kmRx = rx(#"^(\d{1,3}(?:[.,]\d{1,2})?)\s?km$"#)
    private static let fareRx = rx(#"S\s?\$\s?(\d{1,3}(?:[.,]\d{1,2})?)(?:\s*\+\s*\$?\s*(\d{1,3}[.,]\d{1,2}))?"#)
    private static let whenRx = rx(#"^(today|tomorrow|now|\d{1,2}\s\w{3})\b.*\d{1,2}:\d{2}"#)
    private static let vehicles: Set<String> = ["car", "van", "courier", "motorcycle", "bike", "lorry", "mpv", "1.7m van", "2.4m van",
                                                "10ft lorry", "14ft lorry", "24ft lorry", "truck"]
    private static let types: Set<String> = ["regular", "priority", "pooling", "scheduled", "express"]

    private static func groups(_ r: NSRegularExpression, _ s: String) -> [String]? {
        let ns = NSRange(s.startIndex..., in: s)
        guard let m = r.firstMatch(in: s, range: ns) else { return nil }
        return (1..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }
    private static func num(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: ".")) }

    static func isDetailScreen(_ lines: [OcrLine]) -> Bool {
        lines.contains { let t = $0.text.lowercased(); return t.contains("slide to take") || t.contains("take order") }
    }

    private static func isAddress(_ t: String) -> Bool {
        t.contains(",") || t.lowercased().contains("singapore") || t.contains(where: { $0.isNumber })
    }

    static func parse(_ lines: [OcrLine]) -> OrderDetail? {
        let sorted = lines.sorted { ($0.top / 12, $0.left) < ($1.top / 12, $1.left) }
        var stops: [DetailStop] = []
        var tripKm: Double? = nil, fare: Double? = nil, priority = 0.0
        var cash = false, noStack = false, scheduled: String? = nil, type: String? = nil
        var phase = 0   // 0 header, 1 stops, 2 vehicle/notes/fare

        for line in sorted {
            let t = OfferParser.cleanPlace(line.text.trimmingCharacters(in: .whitespaces))
            if t.isEmpty { continue }
            let low = t.lowercased()

            if low.contains("no taking task") || low.contains("no other task") || low.contains("do not take other") { noStack = true }
            if low.contains("paid by cash") || low == "cash" { cash = true }
            if let f = groups(fareRx, t), fare == nil, let v = num(f[0]) {
                fare = v; if f.count > 1, let p = num(f[1]) { priority = p }
                continue
            }
            switch phase {
            case 0:
                if let k = groups(kmRx, t) { tripKm = num(k[0]); phase = 1 }
                else if types.contains(low) { type = t }
                else if scheduled == nil, has(whenRx, t) { scheduled = t }
            case 1:
                if vehicles.contains(low) { phase = 2; continue }
                if isAddress(t) {
                    if !stops.isEmpty {
                        let sep = stops[stops.count - 1].address.isEmpty ? "" : " "
                        stops[stops.count - 1].address += sep + t
                    }
                } else if t.split(separator: " ").count <= 5, t.count >= 3, let f = t.first, f.isLetter {
                    stops.append(DetailStop(name: t, address: ""))
                }
            default:
                break
            }
        }
        guard let f = fare, stops.count >= 2 else { return nil }
        return OrderDetail(stops: stops, tripKm: tripKm, fare: f, priority: priority, cash: cash,
                           scheduled: scheduled, type: type, noStacking: noStack)
    }

    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool { groups(r, s) != nil }
}
