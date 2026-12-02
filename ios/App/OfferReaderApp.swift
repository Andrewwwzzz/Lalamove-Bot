import SwiftUI
import ReplayKit
import UserNotifications
import CoreLocation

/// Live GPS for the screen reader. Runs in the background while switched on (blue pill at the top).
final class LiveGPS: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    @Published var last: LatLng? = nil
    @Published var status: CLAuthorizationStatus = .notDetermined
    @Published var on = UserDefaults.standard.bool(forKey: "gpsOn")
    @Published var kmToday: Double = 0
    private var lastFix: CLLocation?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 50
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .automotiveNavigation
        status = manager.authorizationStatus
        kmToday = Self.todayKm()
        if on { start() }
    }

    func toggle() { on ? stop() : start() }

    func start() {
        on = true; UserDefaults.standard.set(true, forKey: "gpsOn")
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        else if manager.authorizationStatus == .authorizedWhenInUse { manager.requestAlwaysAuthorization() }
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
    }

    func stop() {
        on = false; UserDefaults.standard.set(false, forKey: "gpsOn")
        manager.stopUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        status = m.authorizationStatus
        if on && status == .authorizedWhenInUse { m.requestAlwaysAuthorization() }
        if on && (status == .authorizedWhenInUse || status == .authorizedAlways) { m.startUpdatingLocation() }
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let l = locs.last else { return }
        let p = LatLng(lat: l.coordinate.latitude, lng: l.coordinate.longitude)
        last = p
        SharedStore.saveLocation(p)
        // Distance driven today (ignore poor fixes and GPS jumps).
        if l.horizontalAccuracy > 0 && l.horizontalAccuracy <= 100 {
            if let prev = lastFix {
                let m = l.distance(from: prev)
                if m >= 20 && m <= 5000 { Self.addKm(m / 1000) }
            }
            lastFix = l
        }
        kmToday = Self.todayKm()
    }

    private static func dayKey() -> String { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date()) }
    static func todayKm() -> Double {
        let d = UserDefaults.standard
        return d.string(forKey: "kmDay") == dayKey() ? d.double(forKey: "km") : 0
    }
    private static func addKm(_ k: Double) {
        let d = UserDefaults.standard
        let base = todayKm()
        d.set(dayKey(), forKey: "kmDay"); d.set(base + k, forKey: "km")
    }
}

@main
struct OfferReaderApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

/// Apple's own Start/Stop broadcast button, pointed at our screen-reading extension.
struct BroadcastButton: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let v = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 72, height: 72))
        v.preferredExtension = (Bundle.main.bundleIdentifier ?? "com.zx.offerreader") + ".broadcast"
        v.showsMicrophoneButton = false
        return v
    }
    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}

/// Jobs on board, read back from the reader's own notifications (it attaches the list to each one).
struct BoardJob: Identifiable { let id: String; let pickup: String; let drop: String; let fare: Double; let picked: Bool }

final class Board: ObservableObject {
    @Published var jobs: [BoardJob] = []
    @Published var planTitle = ""
    @Published var plan = ""
    @Published var updatedAt: Date? = nil
    @Published var todayJobs: [(route: String, amount: Double, when: String)] = []
    @Published var viewed: [ViewedOffer] = []
    private var timer: Timer?

    func start() {
        load()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.load() }
    }
    func stop() { timer?.invalidate(); timer = nil }

    func load() {
        UNUserNotificationCenter.current().getDeliveredNotifications { notes in
            let latest = notes
                .filter { $0.request.content.userInfo["board"] != nil }
                .max { ($0.request.content.userInfo["at"] as? Double ?? 0) < ($1.request.content.userInfo["at"] as? Double ?? 0) }
            guard let info = latest?.request.content.userInfo,
                  let json = info["board"] as? String, let data = json.data(using: .utf8),
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
            let jobs = arr.map { BoardJob(id: $0["id"] as? String ?? "?", pickup: $0["pickup"] as? String ?? "",
                                          drop: $0["drop"] as? String ?? "", fare: $0["fare"] as? Double ?? 0,
                                          picked: $0["picked"] as? Bool ?? false) }
            func list(_ k: String) -> [[String: Any]] {
                guard let s = info[k] as? String, let d = s.data(using: .utf8),
                      let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return [] }
                return a
            }
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
            let today = (info["todayDay"] as? String) == f.string(from: Date())
                ? list("today").map { (route: $0["route"] as? String ?? "", amount: $0["amount"] as? Double ?? 0, when: $0["when"] as? String ?? "") }
                : []
            let viewed = list("viewed").map {
                ViewedOffer(id: $0["key"] as? String ?? UUID().uuidString, label: $0["label"] as? String ?? "",
                            start: $0["start"] as? Double ?? 0, minutes: $0["minutes"] as? Double ?? 0, route: $0["route"] as? String ?? "",
                            first: $0["first"] as? String ?? "", fare: $0["fare"] as? Double ?? 0, net: $0["net"] as? Double ?? 0,
                            stops: $0["stops"] as? Int ?? 2)
            }
            DispatchQueue.main.async {
                self.todayJobs = today
                self.viewed = viewed
                self.jobs = jobs
                self.planTitle = info["planTitle"] as? String ?? ""
                self.plan = info["plan"] as? String ?? ""
                self.updatedAt = (info["at"] as? Double).map { Date(timeIntervalSince1970: $0) }
            }
        }
    }
}

struct ContentView: View {
    @StateObject private var board = Board()
    @StateObject private var day = DayStore()
    @State private var ticks: [String: Character] = [:]     // your changes: "P" picked, "D" delivered, "-" not picked

    /// The line the reader picks up off the screen.
    private var ticksLine: String {
        let parts = board.jobs.map { job -> String in
            let st = ticks[job.id] ?? (job.picked ? "P" : "-")
            return "\(job.id):\(st)"
        }
        return parts.isEmpty ? "TICKS: NONE" : "TICKS: " + parts.joined(separator: " ")
    }
    @StateObject private var gps = LiveGPS()
    @State private var notificationsOK = true
    @AppStorage("goalName") private var goalName = ""
    @AppStorage("goalBy") private var goalBy: Double = 0
    @State private var placeInput = ""
    @State private var timeInput = Date().addingTimeInterval(3600)

    private var goalActive: Bool { !goalName.isEmpty && goalBy > Date().timeIntervalSince1970 - 1800 }
    /// Your manual goal wins; otherwise the next booking's pickup, then home by shift end.
    private var goalLine: String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        if goalActive { return "GOAL: \(goalName) BY \(f.string(from: Date(timeIntervalSince1970: goalBy)))" }
        if let g = day.autoGoal { return "GOAL: \(g.name) BY \(f.string(from: g.by))" }
        return "GOAL: NONE"
    }

    var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Offer Reader").font(.largeTitle.bold())
                Text("Reads Lalamove offers on your screen and notifies you about jobs within 3 km that pay at least S$14/hr net (multi-stop too). Tap into an offer for an exact check: every stop is timed as HDB, mall, office or industrial. It never taps anything. You still accept in Lalamove.")
                    .foregroundStyle(.secondary)

                // The reader picks this line up off the screen, so keep it plain and big.
                Text(goalLine)
                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.5)   // one line, so the reader sees it whole
                    .foregroundStyle(Color.black)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange, lineWidth: 2))

                if !goalActive, day.autoGoal != nil {
                    Text("Auto goal from your shift and bookings. Set a goal below to override.").font(.caption).foregroundStyle(.secondary)
                }

                TodayView(day: day, board: board, gps: gps)
                UpcomingView(day: day, board: board)

                // Jobs on board: tick what you've done
                VStack(alignment: .leading, spacing: 10) {
                    Text("Jobs on board").font(.headline)
                    if board.jobs.isEmpty {
                        Text("None yet. With the broadcast running, open Lalamove → Record → Ongoing for a few seconds and your jobs appear here.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(board.jobs) { job in
                            let st = ticks[job.id] ?? (job.picked ? "P" : "-")
                            VStack(alignment: .leading, spacing: 6) {
                                Text("\(job.id) · \(job.pickup) → \(job.drop)").font(.subheadline.bold())
                                Picker("", selection: Binding(get: { String(st) }, set: { ticks[job.id] = $0.first })) {
                                    Text("To pick up").tag("-")
                                    Text("Picked up").tag("P")
                                    Text("Delivered").tag("D")
                                }.pickerStyle(.segmented)
                            }
                        }
                        // The reader reads this line; keep this screen open 2–3 s after changing a tick.
                        Text(ticksLine)
                            .font(.system(size: 20, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.black)
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.green, lineWidth: 2))
                        Text("Tick what you've done, keep this screen open 2–3 s, and the reader replans from where you are (☑️ notification confirms).")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if !board.planTitle.isEmpty {
                        Text(board.planTitle).font(.subheadline.bold()).padding(.top, 4)
                        Text(board.plan).font(.footnote)
                    } else if !board.plan.isEmpty {
                        Text(board.plan).font(.footnote).foregroundStyle(.secondary)
                    }
                }

                // Live GPS
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: Binding(get: { gps.on }, set: { _ in gps.toggle() })) {
                        Text("Live GPS").font(.headline)
                    }.tint(.orange)
                    if gps.on {
                        if gps.status == .denied || gps.status == .restricted {
                            Text("⚠️ Location is off for Offer Reader. Settings → Offer Reader → Location → Always.").foregroundStyle(.red).font(.footnote)
                        } else if gps.status != .authorizedAlways {
                            Text("Allow **Always** so it keeps working while you're in Lalamove: Settings → Offer Reader → Location → Always.").font(.footnote)
                        }
                        if SharedStore.available {
                            Text("✅ Sharing your position with the reader live.").font(.footnote).foregroundStyle(.secondary)
                        } else if let p = gps.last {
                            // Fallback: the reader picks this line up off the screen whenever you open this app.
                            Text(String(format: "AT: %.5f, %.5f", p.lat, p.lng))
                                .font(.system(size: 20, weight: .bold, design: .monospaced))
                                .foregroundStyle(Color.black)
                                .lineLimit(1).minimumScaleFactor(0.5)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.blue, lineWidth: 2))
                            Text("Live sharing isn't available with this install, so open this screen for 2–3 seconds now and then (e.g. after each pickup) to update your position.")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Text("Waiting for GPS…").font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Turn on for route plans from where you are, automatic pickup/drop tracking, and more accurate scoring.").font(.footnote).foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Be somewhere by a time (optional, overrides the auto goal)").font(.headline)
                    TextField("Where, e.g. Paya Lebar", text: $placeInput)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                    DatePicker("By", selection: $timeInput, displayedComponents: .hourAndMinute)
                    HStack {
                        Button("Set goal") {
                            let p = placeInput.trimmingCharacters(in: .whitespaces)
                            guard !p.isEmpty else { return }
                            var by = timeInput
                            if by < Date() { by = by.addingTimeInterval(24 * 3600) }
                            goalName = p; goalBy = by.timeIntervalSince1970; placeInput = ""
                        }
                        .buttonStyle(.borderedProminent).tint(.orange)
                        Button("Clear") { goalName = ""; goalBy = 0 }
                            .buttonStyle(.bordered)
                    }
                    Text("While the broadcast is running, come back to this screen for 2–3 seconds after changing the goal. The reader picks it up from the line above and confirms with a 🎯 notification.")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                VStack(spacing: 8) {
                    BroadcastButton()
                        .frame(width: 72, height: 72)
                        .background(Circle().fill(Color.orange.opacity(0.18)))
                    Text("Tap the circle → Start Broadcast").font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)

                if !notificationsOK {
                    Text("⚠️ Notifications are off. Turn them on in Settings → Notifications → Offer Reader, or you won't see any offers.")
                        .foregroundStyle(.red)
                }

                Group {
                    Text("How to use").font(.title3.bold())
                    Text("1. Tap the circle above, make sure Offer Reader is selected, then Start Broadcast. A red indicator shows at the top while it runs.")
                    Text("2. Open Lalamove → Pickup. Good offers pop up as banners: ✅ TAKE (S$17.50/hr+) or 🟡 OK (S$14–17.50/hr), with net earnings, pickup km vs max, and min fare.")
                    Text("3. After accepting a job, open Record → Ongoing for a second. Your jobs sync, and new offers are scored as stacks on top of them.")
                    Text("With a goal set, offers heading towards it score higher (the km you'd drive anyway are free), banners show minutes to spare, and anything that would make you late is skipped.")
                    Text("4. To stop, tap the red indicator, or come back here and tap the circle.")
                    Text("Take-home = 78.5% of fare + 94% of priority fee. Petrol S$0.25/km, other costs S$1/hr, 25 km/h + 5 min per stop. Distances are estimates; uses Lalamove's own pickup distance.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("Version \(version)").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
        .onDisappear { board.stop() }
        .onAppear {
            board.start()
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
                DispatchQueue.main.async { notificationsOK = ok }
            }
        }
    }
}
