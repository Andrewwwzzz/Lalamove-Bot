import ReplayKit
import ImageIO
import Vision
import UserNotifications
import CoreLocation

/**
 Screen-broadcast extension. While the broadcast runs it reads the screen about once a second,
 finds Lalamove offers, scores them, and posts a notification for anything at or above the target.
 Read-only: it never taps anything. Everything it needs is stored in its own UserDefaults.
 */
class SampleHandler: RPBroadcastSampleHandler {

    private let target = 14.0                     // S$/hr net
    private let maxPickupKm = 3.0                 // ignore offers whose pickup is further than this
    private var lastRead = Date.distantPast
    private var notified = Set<String>()
    private let defaults = UserDefaults.standard
    private let lock = NSLock()
    private var geoCache: [String: LatLng] = [:]
    private var geoFailed = Set<String>()
    private var geoPending = Set<String>()
    private let geocoder = CLGeocoder()
    private var lastStatus = ""
    private var lastStatusAt = Date.distantPast
    private var lastPlan = ""

    private struct SavedOrder: Codable {
        let pickup: String; let drop: String; let fare: Double; let priority: Double; let saved: Date
        var picked: Bool? = nil            // set by GPS when you reach the pickup, or by your tick in the app
        var id: String? = nil              // letter shown in the app (A, B, C…), stable while the job is on board
    }
    private var lastTicks = ""
    private var nearDrop = Set<String>()
    private var lastProgress = Date.distantPast

    // MARK: - Where you are

    /// Live GPS from the app (shared storage), else the "AT:" line it shows on screen (valid 10 min).
    private func here() -> (loc: LatLng, live: Bool)? {
        if let p = SharedStore.location() { return (p, true) }
        let at = defaults.double(forKey: "atAt")
        guard at > 0, Date().timeIntervalSince1970 - at < 600 else { return nil }
        return (LatLng(lat: defaults.double(forKey: "atLat"), lng: defaults.double(forKey: "atLng")), false)
    }

    private func readLocation(_ lines: [OcrLine]) {
        guard let p = OfferParser.location(lines) else { return }
        defaults.set(p.lat, forKey: "atLat"); defaults.set(p.lng, forKey: "atLng")
        defaults.set(Date().timeIntervalSince1970, forKey: "atAt")
    }

    /// Apply ticks from the Offer Reader app: P = picked up, D = delivered, - = not picked up yet.
    private func readTicks(_ lines: [OcrLine]) {
        guard let tk = OfferParser.ticks(lines) else { return }
        let sig = tk.sorted { $0.key < $1.key }.map { "\($0.key)\($0.value)" }.joined()
        guard sig != lastTicks else { return }
        lastTicks = sig
        var list = onBoard()
        var changed: [String] = []
        list = list.compactMap { o in
            guard let id = o.id, let st = tk[id] else { return o }
            var n = o
            switch st {
            case "D": changed.append("\(id) delivered"); return nil
            case "P": if o.picked != true { n.picked = true; changed.append("\(id) picked up") }
            default: if o.picked == true { n.picked = false; changed.append("\(id) not picked up") }
            }
            return n
        }
        guard !changed.isEmpty else { return }
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: "orders") }
        lastPlan = ""
        if list.isEmpty {
            post(id: "plan", title: "✅ All delivered", body: "No jobs on board.", sound: false)
        } else {
            postPlan(list)
        }
        post(id: "ticks", title: "☑️ Updated: " + changed.joined(separator: ", "), body: "Plan recalculated from your ticks.")
    }

    /// Tick off pickups and drops from GPS (place points are area-level, so thresholds are generous).
    private func progress() {
        guard Date().timeIntervalSince(lastProgress) >= 5, let h = here() else { return }
        lastProgress = Date()
        var list = onBoard()
        guard !list.isEmpty else { return }
        var changed = false
        var keep: [SavedOrder] = []
        for var o in list {
            let key = "\(o.pickup)|\(o.drop)"
            if o.picked != true, let p = resolve(o.pickup), Geo.km(h.loc, p) / Geo.road < 0.7 {
                o.picked = true; changed = true
                post(id: "pick-" + key, title: "📦 Picked up at \(o.pickup)?", body: "Marked as collected. Next stops updated.")
            }
            if o.picked == true, let d = resolve(o.drop) {
                let dd = Geo.km(h.loc, d) / Geo.road
                if dd < 0.7 { nearDrop.insert(key) }
                else if nearDrop.contains(key) && dd > 2.0 { nearDrop.remove(key); changed = true; continue }   // delivered
            }
            keep.append(o)
        }
        list = keep
        if changed {
            if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: "orders") }
            lastPlan = ""
            postPlan(list)
        }
    }

    // MARK: - Broadcast lifecycle

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        if let data = defaults.data(forKey: "geo"), let g = try? JSONDecoder().decode([String: LatLng].self, from: data) { geoCache = g }
        post(id: "status", title: "Offer Reader is on", body: "Open Lalamove → Pickup. Offers at S$\(Int(target))/hr+ will pop up here.")
    }

    override func broadcastFinished() {
        post(id: "status", title: "Offer Reader stopped", body: "Tap Start in the app to read offers again.")
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with type: RPSampleBufferType) {
        guard type == .video else { return }
        let now = Date()
        guard now.timeIntervalSince(lastRead) >= 1.0, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastRead = now

        var orientation = CGImagePropertyOrientation.up
        if let o = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber,
           let ori = CGImagePropertyOrientation(rawValue: o.uint32Value) { orientation = ori }

        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast            // light on memory (extensions are capped at ~50 MB)
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cvPixelBuffer: pb, orientation: orientation, options: [:])
        do { try handler.perform([request]) } catch { return }
        let obs = request.results ?? []

        let lines: [OcrLine] = obs.compactMap { o in
            guard let text = o.topCandidates(1).first?.string else { return nil }
            let b = o.boundingBox   // normalised, origin bottom-left
            return OcrLine(text: text,
                           left: Int(b.minX * CGFloat(w)), top: Int((1 - b.maxY) * CGFloat(h)),
                           right: Int(b.maxX * CGFloat(w)), bottom: Int((1 - b.minY) * CGFloat(h)))
        }
        handle(lines)
    }

    // MARK: - Reading

    // MARK: - Goal (read off the Offer Reader screen)

    private func readGoal(_ lines: [OcrLine]) {
        guard let g = OfferParser.goal(lines) else { return }
        if g.place.isEmpty {
            if defaults.string(forKey: "goalName") != nil {
                defaults.removeObject(forKey: "goalName")
                post(id: "goal", title: "🎯 Goal cleared", body: "Offers are scored on S$/hr only.")
            }
            return
        }
        var c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        c.hour = g.hour; c.minute = g.minute
        guard var by = Calendar.current.date(from: c) else { return }
        if by < Date().addingTimeInterval(-30 * 60) { by = by.addingTimeInterval(24 * 3600) }
        if defaults.string(forKey: "goalName") == g.place && abs(defaults.double(forKey: "goalBy") - by.timeIntervalSince1970) < 60 { return }
        defaults.set(g.place, forKey: "goalName")
        defaults.set(by.timeIntervalSince1970, forKey: "goalBy")
        _ = resolve(g.place)
        post(id: "goal", title: "🎯 Goal set: \(g.place) by \(clock(by))", body: "Offers on the way score higher; ones that would make you late are skipped.")
    }

    /// Current goal if set and not more than 30 min past.
    private func goal() -> (name: String, loc: LatLng?, minutesLeft: Double)? {
        guard let name = defaults.string(forKey: "goalName") else { return nil }
        let by = Date(timeIntervalSince1970: defaults.double(forKey: "goalBy"))
        let left = by.timeIntervalSinceNow / 60
        if left < -30 { defaults.removeObject(forKey: "goalName"); return nil }
        return (name, resolve(name), left)
    }

    private func clock(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "h:mm a"; return f.string(from: d)
    }

    private func handle(_ lines: [OcrLine]) {
        readGoal(lines)
        readLocation(lines)
        readTicks(lines)
        readBooked(lines)
        progress()
        if DetailParser.isDetailScreen(lines) {
            if let d = DetailParser.parse(lines) { handleDetail(d) }
            return
        }
        let parsed = OfferParser.parse(lines)
        if OfferParser.isRecordScreen(lines) {
            // Record screen: Ongoing cards are YOUR jobs. Never score them as offers.
            if OfferParser.hasInProgress(lines) { sync(parsed) }
            else if DayParsers.isCompletedTab(lines) { logCompleted(DayParsers.completed(lines)) }
            let board = onBoard()
            let planInfo = buildPlan(board)
            status("👀 \(board.count) order\(board.count == 1 ? "" : "s") on board" + (planInfo.title.isEmpty ? "" : " · 🧭 plan"),
                   planInfo.body)
            return
        }

        let drops = onBoard().compactMap { resolve($0.drop) }
        let gl = goal()
        var summary: [String] = []
        if let gl = gl { summary.append("🎯 \(gl.name) in \(Int(gl.minutesLeft)) min" + (gl.loc == nil ? " (locating…)" : "")) }
        for o in parsed.prefix(5) {
            guard let p = resolve(o.pickup), let d = resolve(o.drop) else {   // looked up in background; next frame
                summary.append("📍 locating \(o.pickup) → \(o.drop)"); continue
            }
            let s = Scorer.score(pickup: p, drop: d, pickupKm: o.pickupKm ?? (here().map { Geo.km($0.loc, p) } ?? 3.0),
                                 fare: o.fare, priority: o.priority, onBoardDrops: drops, target: target,
                                 goal: gl?.loc, minutesLeft: gl?.loc == nil ? nil : gl?.minutesLeft, from: here()?.loc,
                                 extraStops: o.extraStops)
            // Your rule: pickup within 3 km. Multi-stop is fine if it pays (extra stops are timed in).
            let tooFar = (o.pickupKm ?? 99) > maxPickupKm
            let icon = tooFar ? "🚫 \(one(o.pickupKm ?? 0)) km away" :
                       (s.verdict == .take ? "✅" : (s.verdict == .ok ? "🟡" : (s.verdict == .late ? "⏰ late" : "⛔")))
            summary.append("\(icon) \(Int(s.perHour))/hr \(o.pickup) → \(o.drop) (\(money(o.fare)))")
            if notified.contains(o.key) { continue }
            notified.insert(o.key)
            guard s.verdict == .take || s.verdict == .ok, !tooFar else { continue }
            let label = s.verdict == .take ? "✅ TAKE" : "🟡 OK"
            // When this order would be delivered: pickup, then the best order through your on-board drops.
            let deliverMin = drops.isEmpty
                ? Scorer.minutes((o.pickupKm ?? 3.0) + Geo.km(p, d), stops: 2)
                : Scorer.minutes((o.pickupKm ?? 3.0) + Scorer.routeKm(from: p, through: drops + [d]), stops: 2 + drops.count)
            let doneAt = clock(Date().addingTimeInterval(deliverMin * 60))
            let title = "\(label) · +\(money(s.netGain)) net · done ~\(doneAt)"
            let pool = ((o.type != nil && o.type!.lowercased() != "regular") ? " · \(o.type!)" : "") +
                (o.extraStops > 0 ? " · \(o.extraStops + 2) stops (tap in for exact)" : "")
            let fareText = "Fare \(money(o.fare))" + (o.priority > 0 ? " + \(money(o.priority)) priority" : "")
            let body = "\(o.pickup) → \(o.drop)\(pool)\n\(fareText) · pickup \(one(s.pickupKm)) km · ~\(Int(deliverMin)) min · \(Int(s.perHour))/hr" +
                (drops.isEmpty ? "" : " · stacks with \(drops.count) on board") +
                (s.spareMin.map { " · \(Int($0)) min spare for \(gl?.name ?? "goal")" } ?? "")
            post(id: o.key, title: title, body: body, sound: true)
        }
        let gps = here().map { $0.live ? "📍 live GPS" : "📍 GPS from app screen" } ?? "📍 no GPS"
        status("👀 Read \(lines.count) lines · \(parsed.count) offer\(parsed.count == 1 ? "" : "s") · \(gps)",
               summary.isEmpty ? "No offers recognised on this screen." : summary.joined(separator: "\n"))
    }

    // MARK: - Today's earnings, bookings, scheduled offers

    private struct LoggedJob: Codable { let job: CompletedJob; let day: String }
    private struct Viewed: Codable { let key: String; let label: String; let start: Double; let minutes: Double
                                     let route: String; let first: String; let fare: Double; let net: Double; let stops: Int }

    private func dayKey(_ d: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }

    private func earnLog() -> [LoggedJob] {
        guard let data = defaults.data(forKey: "earnLog"), let l = try? JSONDecoder().decode([LoggedJob].self, from: data) else { return [] }
        return l.filter { $0.day == dayKey() }      // today only; older days drop off
    }

    /// Record → Completed: remember today's jobs and their exact earnings.
    private func logCompleted(_ jobs: [CompletedJob]) {
        var log = earnLog()
        var added = 0
        for j in jobs where j.today && !log.contains(where: { $0.job.id == j.id }) {
            log.append(LoggedJob(job: j, day: dayKey())); added += 1
        }
        guard added > 0 else { return }
        if let data = try? JSONEncoder().encode(log) { defaults.set(data, forKey: "earnLog") }
        let total = log.reduce(0) { $0 + $1.job.amount }
        post(id: "earnings", title: "💰 Today: \(money(total)) from \(log.count) job\(log.count == 1 ? "" : "s")",
             body: "Open Offer Reader for net after petrol and S$/hr.")
    }

    /// "BOOKED: 0930-1139 …" from the app → your accepted scheduled jobs today (minutes of day).
    private func readBooked(_ lines: [OcrLine]) {
        guard let b = DayParsers.booked(lines) else { return }
        defaults.set(b.map { [$0.0, $0.1] }, forKey: "booked")
        defaults.set(dayKey(), forKey: "bookedDay")
    }
    private func booked() -> [(Int, Int)] {
        guard defaults.string(forKey: "bookedDay") == dayKey(), let a = defaults.array(forKey: "booked") as? [[Int]] else { return [] }
        return a.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
    }

    private func viewed() -> [Viewed] {
        guard let data = defaults.data(forKey: "viewed"), let v = try? JSONDecoder().decode([Viewed].self, from: data) else { return [] }
        return v.filter { $0.start > Date().timeIntervalSince1970 - 3600 }   // drop ones that already started
    }
    private func remember(_ v: Viewed) {
        var list = viewed().filter { $0.key != v.key }
        list.insert(v, at: 0)
        if let data = try? JSONEncoder().encode(Array(list.prefix(6))) { defaults.set(data, forKey: "viewed") }
    }

    // MARK: - Order-details screen (you tapped into an offer)

    private func handleDetail(_ d: OrderDetail) {
        let kinds = d.stops.map { StopClassifier.classify(name: $0.name, address: $0.address) }
        // Your distance to the first stop: GPS if known, else assume nearby.
        var dead = 3.0
        if let h = here(), let p = resolve(d.stops[0].name) { dead = Geo.km(h.loc, p) }
        // Lalamove's own trip km; fall back to area-to-area estimate.
        var trip = d.tripKm ?? 0
        if d.tripKm == nil {
            let pts = d.stops.compactMap { resolve($0.name) }
            trip = zip(pts, pts.dropFirst()).reduce(0) { $0 + Geo.km($1.0, $1.1) }
        }
        let parking = kinds.reduce(0) { $0 + $1.parking }
        let s = Scorer.scoreDetail(fare: d.fare, priority: d.priority, tripKm: trip, deadKm: dead,
                                   stopMinutes: kinds.map { $0.minutes }, parking: parking, target: target)
        let tooFar = dead > maxPickupKm && here() != nil

        let icon = s.verdict == .take ? "✅ TAKE" : (s.verdict == .ok ? "🟡 OK" : "⛔ SKIP")
        let dur = s.minutes >= 60 ? "\(Int(s.minutes) / 60)h\(String(format: "%02d", Int(s.minutes) % 60))" : "\(Int(s.minutes)) min"
        let title = "\(icon) · +\(money(s.net)) net · ~\(dur) · \(Int(s.perHour))/hr"
        let route = zip(d.stops, kinds).map { "\($1.icon) \($0.name) (\($1.label), \(Int($1.minutes))m)" }.joined(separator: " → ")
        var body = "\(d.stops.count) stops · \(one(s.km)) km · Fare \(money(d.fare))" + (d.priority > 0 ? " + \(money(d.priority))" : "") +
            (d.cash ? " (cash)" : "") + "\n" + route
        if parking > 0 { body += "\nParking ~\(money(parking))" }
        if let w = d.scheduled, let start = DayParsers.scheduledDate(w) {
            let end = start.addingTimeInterval(s.minutes * 60)
            let f = DateFormatter(); f.dateFormat = "h:mm a"
            var line = "\n📅 \(f.string(from: start))–\(f.string(from: end))"
            if Calendar.current.isDateInToday(start) {
                let cal = Calendar.current
                let a = cal.component(.hour, from: start) * 60 + cal.component(.minute, from: start)
                let b = a + Int(s.minutes)
                if let c = booked().first(where: { a < $0.1 && b > $0.0 }) {
                    line += String(format: " · ⚠️ clashes with your %02d:%02d–%02d:%02d booking", c.0 / 60, c.0 % 60, c.1 / 60, c.1 % 60)
                } else {
                    line += " · ✓ fits your bookings"
                }
            }
            body += line + " (tap \"I took this\" in the app if you accept)"
            remember(Viewed(key: d.key, label: w, start: start.timeIntervalSince1970, minutes: s.minutes,
                            route: "\(d.stops.first!.name) → \(d.stops.last!.name)", first: d.stops.first!.name,
                            fare: d.fare + d.priority, net: s.net, stops: d.stops.count))
        } else if let w = d.scheduled { body += "\n📅 \(w)" }
        if d.noStacking { body += "\n⚠️ Notes say no other tasks in between" }
        if tooFar { body += "\n🚫 first stop \(one(dead)) km away" }

        status("🔎 Order details · \(Int(s.perHour))/hr", title + "\n" + body)
        guard !notified.contains(d.key) else { return }
        notified.insert(d.key)
        // Always answer when you tap in, even for a skip, so you know it was read.
        post(id: d.key, title: title, body: body, sound: s.verdict != .skip && !tooFar)
    }

    /// Silent entry in Notification Centre (no banner) showing what the reader sees. Updated at most every 10 s.
    private func status(_ title: String, _ body: String) {
        let key = title + body
        guard key != lastStatus, Date().timeIntervalSince(lastStatusAt) >= 10 else { return }
        lastStatus = key; lastStatusAt = Date()
        post(id: "status", title: title, body: body)
    }

    /// Make "on board" match the Ongoing tab.
    private func sync(_ parsed: [ParsedOffer]) {
        let prev = onBoard()
        var orders = parsed.map { o -> SavedOrder in
            var so = SavedOrder(pickup: o.pickup, drop: o.drop, fare: o.fare, priority: o.priority, saved: Date())
            let old = prev.first { $0.pickup == o.pickup && $0.drop == o.drop }
            so.picked = old?.picked
            so.id = old?.id
            return so
        }
        // Give new jobs the next free letter.
        var used = Set(orders.compactMap { $0.id })
        let letters = ["A", "B", "C", "D", "E", "F", "G", "H"]
        orders = orders.map { o -> SavedOrder in
            guard o.id == nil, let l = letters.first(where: { !used.contains($0) }) else { return o }
            var n = o; n.id = l; used.insert(l); return n
        }
        let old = prev.map { "\($0.pickup)|\($0.drop)" }.sorted()
        let new = orders.map { "\($0.pickup)|\($0.drop)" }.sorted()
        if let data = try? JSONEncoder().encode(orders) { defaults.set(data, forKey: "orders") }
        if old != new {
            post(id: "status", title: "📋 Synced \(orders.count) ongoing order\(orders.count == 1 ? "" : "s")",
                 body: "New offers are now scored as stacks on top of these.")
        }
        orders.forEach { _ = resolve($0.pickup); _ = resolve($0.drop) }
        postPlan(orders)
    }

    /// "🧭 Best order" banner for the jobs on board (and your goal), shown when it changes.
    private func postPlan(_ orders: [SavedOrder]) {
        let info = buildPlan(orders)
        guard !info.title.isEmpty, info.key != lastPlan else { return }
        lastPlan = info.key
        post(id: "plan", title: info.title, body: info.body, sound: true)
    }

    /// The plan as text. When there's nothing to plan, title is empty and body says why.
    private func buildPlan(_ orders: [SavedOrder]) -> (title: String, body: String, key: String) {
        guard !orders.isEmpty else { return ("", "No jobs on board. Open Record → Ongoing after accepting.", "") }
        var located: [PlanOrder] = []
        for o in orders {
            guard let p = resolve(o.pickup) else { return ("", "📍 Locating \(o.pickup)… (needs mobile data)", "") }
            guard let d = resolve(o.drop) else { return ("", "📍 Locating \(o.drop)… (needs mobile data)", "") }
            located.append(PlanOrder(pickup: o.pickup, drop: o.drop, p: p, d: d))
        }
        let gl = goal()
        let goalPair: (name: String, loc: LatLng)? = (gl?.loc).map { (name: gl!.name, loc: $0) }
        if orders.count < 2 && goalPair == nil {
            let o = orders[0]
            return ("", "1 job: \(o.picked == true ? "" : "pick up \(o.pickup) → ")drop \(o.drop).", "")
        }
        let h = here()
        let planned: RoutePlan?
        if let h = h {
            planned = Planner.plan(from: h.loc, orders: located, picked: orders.map { $0.picked == true }, goal: goalPair)
        } else {
            planned = Planner.best(located, goal: goalPair)
        }
        guard let plan = planned else { return ("", "Couldn't plan \(orders.count) jobs.", "") }
        let key = plan.steps.joined(separator: "|")

        let mins = Scorer.minutes(plan.km, stops: plan.stops)
        let doneAt = clock(Date().addingTimeInterval(mins * 60))
        let take = orders.reduce(0) { $0 + $1.fare * Scorer.keep + $1.priority * Scorer.keepPriority }
        let numbered = plan.steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        var body = numbered + "\n~\(Int(plan.km)) km · ~\(Int(mins)) min · done ~\(doneAt) · \(money(take)) take-home"
        if let a = plan.assumedCollected, orders.count > 1 { body += "\n(No GPS: assumes you're at or have collected \(a))" }
        else if h != nil { body += "\n📍 from your current location" }
        if let g = gl {
            let spare = g.minutesLeft - mins
            body += spare >= 0 ? " · \(Int(spare)) min spare" : " · ⚠️ \(Int(-spare)) min late"
        }
        return ("🧭 Best order for your \(orders.count) job\(orders.count == 1 ? "" : "s")", body, key)
    }

    /// Jobs on board, forgotten after 3 hours in case the Ongoing tab isn't revisited.
    private func onBoard() -> [SavedOrder] {
        guard let data = defaults.data(forKey: "orders"),
              let list = try? JSONDecoder().decode([SavedOrder].self, from: data) else { return [] }
        return list.filter { Date().timeIntervalSince($0.saved) < 3 * 3600 }
    }

    // MARK: - Places

    /// Built-in area first, then cached Apple geocoding; unknown names are looked up in the background.
    private func resolve(_ name: String) -> LatLng? {
        if let a = Geo.matchArea(name) { return Geo.areas[a] }
        let key = name.lowercased()
        lock.lock(); defer { lock.unlock() }
        if let c = geoCache[key] { return c }
        if geoFailed.contains(key) || geoPending.contains(key) { return nil }
        geoPending.insert(key)
        DispatchQueue.main.async { [weak self] in
            self?.geocoder.geocodeAddressString("\(name), Singapore") { marks, _ in
                guard let self = self else { return }
                self.lock.lock()
                self.geoPending.remove(key)
                if let loc = marks?.first?.location {
                    let p = LatLng(lat: loc.coordinate.latitude, lng: loc.coordinate.longitude)
                    if Geo.inSingapore(p) { self.geoCache[key] = p } else { self.geoFailed.insert(key) }
                } else { self.geoFailed.insert(key) }
                let snapshot = self.geoCache
                self.lock.unlock()
                if let data = try? JSONEncoder().encode(snapshot) { self.defaults.set(data, forKey: "geo") }
            }
        }
        return nil
    }

    // MARK: - Output

    /// Jobs on board + current plan, attached to every notification so the app can list them (no shared storage needed).
    private func boardInfo() -> [String: Any] {
        let list = onBoard()
        let jobs: [[String: Any]] = list.map { ["id": $0.id ?? "?", "pickup": $0.pickup, "drop": $0.drop,
                                                 "fare": $0.fare, "picked": $0.picked == true] }
        let plan = buildPlan(list)
        guard let data = try? JSONSerialization.data(withJSONObject: jobs),
              let json = String(data: data, encoding: .utf8) else { return [:] }
        let log = earnLog()
        let todayJobs = log.map { ["route": $0.job.route, "amount": $0.job.amount, "when": $0.job.when] as [String: Any] }
        let viewedJobs = viewed().map { ["key": $0.key, "label": $0.label, "start": $0.start, "minutes": $0.minutes, "route": $0.route,
                                         "first": $0.first, "fare": $0.fare, "net": $0.net, "stops": $0.stops] as [String: Any] }
        func js(_ o: Any) -> String { (try? JSONSerialization.data(withJSONObject: o)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]" }
        return ["board": json, "planTitle": plan.title, "plan": plan.body, "at": Date().timeIntervalSince1970,
                "today": js(todayJobs), "todayDay": dayKey(), "viewed": js(viewedJobs)]
    }

    private func post(id: String, title: String, body: String, sound: Bool = false) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.userInfo = boardInfo()
        if sound { c.sound = .default }
        c.threadIdentifier = "offers"
        if #available(iOS 15.0, *) { c.interruptionLevel = sound ? .active : .passive }
        let req = UNNotificationRequest(identifier: id, content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    private func money(_ v: Double) -> String { String(format: "$%.2f", v) }
    private func one(_ v: Double) -> String { String(format: "%.1f", v) }
}
