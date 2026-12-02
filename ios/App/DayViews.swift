import SwiftUI

/// A scheduled job you've accepted.
struct Booking: Codable, Identifiable, Equatable {
    let id: String
    let start: Double        // epoch seconds
    let minutes: Double      // estimated duration from the reader
    let route: String
    let first: String        // first stop area (used to steer you there in time)
    let fare: Double
    let net: Double
    var startDate: Date { Date(timeIntervalSince1970: start) }
    var endDate: Date { startDate.addingTimeInterval(minutes * 60) }
}

/// A scheduled offer you tapped into, reported by the reader.
struct ViewedOffer: Identifiable {
    let id: String, label: String, start: Double, minutes: Double, route: String, first: String, fare: Double, net: Double, stops: Int
}

/// Shift settings, bookings and today's GPS distance. Kept on this phone.
final class DayStore: ObservableObject {
    private let d = UserDefaults.standard
    @Published var shiftStart: Date { didSet { d.set(shiftStart.timeIntervalSince1970, forKey: "shiftStart") } }
    @Published var shiftEnd: Date { didSet { d.set(shiftEnd.timeIntervalSince1970, forKey: "shiftEnd") } }
    @Published var home: String { didSet { d.set(home, forKey: "home") } }
    @Published var otherCost: Double { didSet { d.set(otherCost, forKey: "otherCost") } }
    @Published var bookings: [Booking] = [] { didSet { save() } }

    init() {
        let now = Date()
        let s = d.double(forKey: "shiftStart"), e = d.double(forKey: "shiftEnd")
        // A new day starts with a fresh shift (now → +4 h).
        let sameDay = s > 0 && Calendar.current.isDateInToday(Date(timeIntervalSince1970: s))
        shiftStart = sameDay ? Date(timeIntervalSince1970: s) : now
        shiftEnd = sameDay && e > 0 ? Date(timeIntervalSince1970: e) : now.addingTimeInterval(4 * 3600)
        home = d.string(forKey: "home") ?? ""
        otherCost = d.object(forKey: "otherCost") as? Double ?? 3.80
        if let data = d.data(forKey: "bookings"), let b = try? JSONDecoder().decode([Booking].self, from: data) {
            bookings = b.filter { $0.endDate > now.addingTimeInterval(-3600) }.sorted { $0.start < $1.start }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(bookings) { d.set(data, forKey: "bookings") }
    }

    func add(_ v: ViewedOffer) {
        guard !bookings.contains(where: { $0.id == v.id }) else { return }
        bookings.append(Booking(id: v.id, start: v.start, minutes: v.minutes, route: v.route, first: v.first, fare: v.fare, net: v.net))
        bookings.sort { $0.start < $1.start }
    }

    /// Bookings later today, as the reader's BOOKED line.
    var bookedLine: String {
        let f = DateFormatter(); f.dateFormat = "HHmm"
        let today = bookings.filter { Calendar.current.isDateInToday($0.startDate) && $0.endDate > Date() }
        return today.isEmpty ? "BOOKED: NONE" : "BOOKED: " + today.map { "\(f.string(from: $0.startDate))-\(f.string(from: $0.endDate))" }.joined(separator: " ")
    }

    /// Where the reader should steer you next: the next booking's pickup (5 min early), else home by shift end.
    var autoGoal: (name: String, by: Date)? {
        let now = Date()
        if let b = bookings.first(where: { $0.startDate > now && $0.startDate < shiftEnd.addingTimeInterval(3 * 3600) }) {
            return (b.first, b.startDate.addingTimeInterval(-5 * 60))
        }
        if !home.trimmingCharacters(in: .whitespaces).isEmpty, shiftEnd > now { return (home, shiftEnd) }
        return nil
    }

    func clashes(_ b: Booking) -> Booking? {
        bookings.first { $0.id != b.id && $0.start < b.endDate.timeIntervalSince1970 && b.start < $0.endDate.timeIntervalSince1970 }
    }
}

private func clock(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "h:mm a"; return f.string(from: d) }
private func money(_ v: Double) -> String { String(format: "S$%.2f", v) }

/// Shift times + today's earnings, petrol, net and S$/hr.
struct TodayView: View {
    @ObservedObject var day: DayStore
    @ObservedObject var board: Board
    @ObservedObject var gps: LiveGPS

    var body: some View {
        let earned = board.todayJobs.reduce(0) { $0 + $1.amount }
        let petrol = gps.kmToday / 8 * 2
        let net = earned - petrol - day.otherCost
        let worked = max(min(Date(), day.shiftEnd).timeIntervalSince(day.shiftStart) / 3600, 0)
        let perHour = worked > 0.1 ? net / worked : 0
        let total = max(day.shiftEnd.timeIntervalSince(day.shiftStart) / 3600, 0)

        VStack(alignment: .leading, spacing: 8) {
            Text("Today").font(.headline)
            DatePicker("Start", selection: $day.shiftStart, displayedComponents: .hourAndMinute)
            DatePicker("End", selection: $day.shiftEnd, displayedComponents: .hourAndMinute)
            HStack {
                Text("Finish at")
                TextField("e.g. Hougang", text: $day.home).textFieldStyle(.roundedBorder).disableAutocorrection(true)
            }
            HStack {
                Text("Other costs today")
                TextField("3.80", value: $day.otherCost, format: .number).keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                row("Earnings (\(board.todayJobs.count) jobs)", money(earned), bold: true)
                row(String(format: "Petrol (%.1f km driven)", gps.kmToday), "−" + money(petrol))
                row("Other costs", "−" + money(day.otherCost))
                row("Net", money(net), bold: true)
                row(String(format: "Per hour (%.1f h so far)", worked), String(format: "S$%.2f/hr", perHour), bold: true)
            }.font(.subheadline)
            if worked > 0.5 && Date() < day.shiftEnd {
                Text(String(format: "At this rate: about %@ net by %@ (%.1f h shift).", money(perHour * total), clock(day.shiftEnd), total))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !board.todayJobs.isEmpty {
                ForEach(Array(board.todayJobs.enumerated()), id: \.offset) { _, j in
                    Text("• \(j.when.replacingOccurrences(of: "Today, ", with: "")) · \(j.route) · \(money(j.amount))").font(.caption)
                }
            }
            Text("Earnings come from Lalamove → Record → Completed: open it for a few seconds with the broadcast on to update. Distance counts while Live GPS is on.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private func row(_ label: String, _ value: String, bold: Bool = false) -> some View {
    HStack { Text(label); Spacer(); Text(value).fontWeight(bold ? .bold : .regular) }
}

/// Accepted scheduled jobs on a timeline, plus scheduled offers you've looked at.
struct UpcomingView: View {
    @ObservedObject var day: DayStore
    @ObservedObject var board: Board

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Upcoming").font(.headline)
            if day.bookings.isEmpty {
                Text("No bookings. Tap into a scheduled order in Lalamove: the banner says if it fits your day, and it shows up below to add.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(day.bookings) { b in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(clock(b.startDate))–\(clock(b.endDate))").font(.subheadline.bold())
                        Text("\(b.route) · fare \(money(b.fare)) · ~\(money(b.net)) net").font(.caption)
                        if let c = day.clashes(b) { Text("⚠️ Clashes with \(clock(c.startDate)) booking").font(.caption).foregroundStyle(.red) }
                        if b.endDate > day.shiftEnd { Text("⚠️ Ends after your shift").font(.caption).foregroundStyle(.orange) }
                    }
                    Spacer()
                    Button(role: .destructive) { day.bookings.removeAll { $0.id == b.id } } label: { Image(systemName: "trash") }
                }
            }
            let fresh = board.viewed.filter { v in !day.bookings.contains { $0.id == v.id } }
            if !fresh.isEmpty {
                Text("Scheduled orders you looked at").font(.subheadline.bold()).padding(.top, 4)
                ForEach(fresh) { v in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(v.label) · \(v.stops) stops").font(.caption.bold())
                            Text("\(v.route) · \(money(v.fare)) · ~\(money(v.net)) net · ~\(Int(v.minutes)) min").font(.caption)
                        }
                        Spacer()
                        Button("I took this") { day.add(v) }.buttonStyle(.bordered).font(.caption)
                    }
                }
            }
            // The reader picks this up to check new scheduled offers against your bookings.
            Text(day.bookedLine)
                .font(.system(size: 18, weight: .bold, design: .monospaced))
                .foregroundStyle(Color.black)
                .lineLimit(1).minimumScaleFactor(0.5)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.purple, lineWidth: 2))
        }
    }
}
