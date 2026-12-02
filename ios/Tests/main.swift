import Foundation

// Self-test run by CI before building: screen text from real Lalamove screenshots.
var failures = 0
func check(_ cond: Bool, _ msg: String) { if !cond { print("FAIL: \(msg)"); failures += 1 } else { print("ok: \(msg)") } }
func l(_ t: String, _ y: Int, _ x: Int = 60) -> OcrLine { OcrLine(text: t, left: x, top: y, right: x + 400, bottom: y + 30) }

// Pickup tab, with OCR slips: "~" read as "-", split header, bonus on fare line, "Courier"
let pickup = [l("18:08", 30), l("On Duty", 90), l("New! Heatmap helps you find areas with more orders", 160),
              l("(-16.9 km) Pick Up Now", 250), l("Regular", 320), l("Bukit Merah", 370), l("Novena", 420), l("Car", 480, 900), l("S$18.80 + 1.70", 540, 800),
              l("(~12.6 km)", 640), l("Pick Up Now", 640, 300), l("Regular", 710), l("Cuppage", 760), l("Little India", 810), l("Courier", 870, 900), l("S$9.20", 950, 900),
              l("(~8.1 km) Pick Up Now", 1080), l("Pooling", 1150), l("Kaki Bukit", 1210), l("2 stops", 1240), l("Telok Blangah Heights", 1270),
              l("Order is confirmed....", 1330), l("S$19.30", 1390, 900),
              l("Pickup", 1500), l("Record", 1500, 300)]
let offers = OfferParser.parse(pickup)
print(offers)
check(offers.count == 3, "3 offers on Pickup tab")
check(offers.first?.pickup == "Bukit Merah" && offers.first?.drop == "Novena", "Bukit Merah → Novena")
check(offers.first?.fare == 18.8 && offers.first?.priority == 1.7, "fare 18.80 + 1.70 priority")
check(offers.first?.pickupKm == 16.9, "pickup distance 16.9")
check(offers.count > 2 && offers[2].drop == "Telok Blangah Heights", "multi-stop drop")
check(offers.count > 2 && offers[2].extraStops == 2, "2 stops detected")
check(offers.first?.extraStops == 0, "single stop detected")

// Pickup icon read as a letter in front of the place
let icons = OfferParser.parse([l("(~2.4 km) Pick Up Now", 100), l("Regular", 150), l("O Kovan", 200), l("P Punggol", 250), l("S$14.20", 320, 900)])
check(icons.first?.pickup == "Kovan" && icons.first?.drop == "Punggol", "strips icon letter: \(icons.first.map { $0.pickup + " → " + $0.drop } ?? "none")")

// "+ x.xx": counts only on the fare's row
let split = OfferParser.parse([l("(~2.0 km) Pick Up Now", 100), l("Regular", 150), l("Kovan", 200), l("Punggol", 250),
                               l("S$18.80", 320, 700), l("+ 1.70", 322, 900)])
check(split.first?.priority == 1.7, "split '+ 1.70' on fare row counts")
let stray = OfferParser.parse([l("(~2.0 km) Pick Up Now", 100), l("Regular", 150), l("Kovan", 200), l("+ 3.00", 225, 600), l("Punggol", 250),
                               l("S$19.10", 320, 700)])
check(stray.first?.priority == 0 && stray.first?.fare == 19.1, "stray '+ 3.00' elsewhere ignored")

// Record → Ongoing
let ongoing = [l("Ongoing", 170), l("Completed", 170, 500), l("Canceled", 170, 900), l("In Progress", 320), l("11.7 km", 440),
               l("# 3632751025968100019", 440, 700), l("Suntec City", 500, 140), l("Bedok", 580, 140), l("S$15.70", 720, 900)]
check(OfferParser.isRecordScreen(ongoing) && OfferParser.hasInProgress(ongoing), "detects Ongoing screen")
check(OfferParser.parse(ongoing).first?.drop == "Bedok", "ongoing order parsed")

// Places and scoring
check(Geo.matchArea("Macpherson Industrial") == "MacPherson", "fuzzy area match")
check(Geo.matchArea("Serangoon North") == "Serangoon North", "longest area name wins")
let s = Scorer.score(pickup: Geo.areas["Science Park"]!, drop: Geo.areas["Springside"]!, pickupKm: 0.5,
                     fare: 22.30, priority: 1.90, onBoardDrops: [], target: 14)
print(s)
check(s.perHour > 14 && s.perHour < 20, "Science Park → Springside ~15/hr")
let (a, b) = Scorer.coefficients(target: 15)
check(abs(a - 1.134) < 0.01 && abs(b - 3.40) < 0.01, "rule 3.40 + 1.13/km at 15/hr")

// Goal line from the app, and destination-aware scoring
let g = OfferParser.goal([l("Offer Reader", 50), l("GOAL: Paya Lebar BY 20:00", 120)])
check(g?.place == "Paya Lebar" && g?.hour == 20 && g?.minute == 0, "reads goal line")
check(OfferParser.goal([l("GOAL: NONE", 120)])?.place == "", "reads empty goal")
let A = Geo.areas
let onWay = Scorer.score(pickup: A["Serangoon"]!, drop: A["Eunos"]!, pickupKm: 1.0, fare: 11, priority: 0,
                         onBoardDrops: [], target: 14, goal: A["Paya Lebar"]!, minutesLeft: 60)
let noGoal = Scorer.score(pickup: A["Serangoon"]!, drop: A["Eunos"]!, pickupKm: 1.0, fare: 11, priority: 0,
                          onBoardDrops: [], target: 14)
print("on the way:", onWay.perHour, onWay.spareMin ?? -1, "no goal:", noGoal.perHour)
check(onWay.perHour > noGoal.perHour, "offer heading to goal scores higher")
let late = Scorer.score(pickup: A["Kovan"]!, drop: A["Bukit Permei"]!, pickupKm: 1.0, fare: 15.9, priority: 0,
                        onBoardDrops: [], target: 14, goal: A["Paya Lebar"]!, minutesLeft: 40)
check(late.verdict == .late, "offer that misses the deadline is LATE")

// Route plan: Woodlands → AMK and Marsiling → Sultan Gate, finishing at Guillemard Road
let marsiling = LatLng(lat: 1.4416, lng: 103.7750), sultan = LatLng(lat: 1.3025, lng: 103.8595), guillemard = LatLng(lat: 1.3098, lng: 103.881)
let plan = Planner.best([PlanOrder(pickup: "Marsiling Estate", drop: "Sultan Gate", p: marsiling, d: sultan),
                         PlanOrder(pickup: "Woodlands", drop: "Ang Mo Kio", p: A["Woodlands"]!, d: A["Ang Mo Kio"]!)],
                        goal: (name: "399849", loc: guillemard))
print("plan:", plan?.steps ?? [], plan.map { String(format: "%.1f km", $0.km) } ?? "")
check(plan?.steps.firstIndex(of: "Drop Ang Mo Kio") ?? 9 < plan?.steps.firstIndex(of: "Drop Sultan Gate") ?? 0, "AMK before Sultan Gate")
check(plan?.steps.last == "🎯 399849", "ends at goal")

// Live GPS: plan from where you are, Woodlands already collected
let here = LatLng(lat: 1.4360, lng: 103.7860)
let live = Planner.plan(from: here, orders: [PlanOrder(pickup: "Marsiling Estate", drop: "Sultan Gate", p: marsiling, d: sultan),
                                             PlanOrder(pickup: "Woodlands", drop: "Ang Mo Kio", p: A["Woodlands"]!, d: A["Ang Mo Kio"]!)],
                        picked: [false, true], goal: (name: "399849", loc: guillemard))
print("live plan:", live?.steps ?? [])
check(live?.steps.first == "Pick up Marsiling Estate", "GPS plan starts with the uncollected pickup")
check(!(live?.steps.contains("Pick up Woodlands") ?? true), "collected parcel isn't picked up again")
check(OfferParser.location([l("AT: 1.43600, 103.78600", 300)]) == here, "reads AT line")

// Order-details screens (from real screenshots)
let d1 = DetailParser.parse([
    l("Today, 9:30 AM", 300), l("Regular", 390), l("37.9 km", 520),
    l("Yio Chu Kang", 580, 146), l("10 Ang Mo Kio St 65, #03-19, 569059", 640, 146), l("Singapore, Singapore", 688, 146),
    l("Kallang", 783, 146), l("63 Kallang Bahru, , 330063 Singapore,", 845, 146),
    l("Katong Estate", 940, 146), l("#14-01, 160 Haig Road , #14-01, , 438795 Singapore,", 1000, 146),
    l("Sixth Avenue", 1097, 146), l("64 Namly Garden, , 267392 Singapore,", 1158, 146),
    l("Bukit Merah", 1253, 146), l("20 Lengkok Bahru Playground Block, ,", 1315, 146), l("159053 Singapore,", 1361, 146),
    l("Car", 1532), l("S$38.00", 1715), l("Received by credit", 1793, 146), l("Does this order look suspicious?", 2000), l("Slide to Take Order", 2360)])
check(d1?.stops.count == 5, "detail: 5 stops (\(d1?.stops.count ?? 0))")
check(d1?.tripKm == 37.9 && d1?.fare == 38, "detail: trip 37.9 km, fare 38")
check(d1?.scheduled == "Today, 9:30 AM", "detail: scheduled time")
let kinds = d1?.stops.map { StopClassifier.classify(name: $0.name, address: $0.address).rawValue } ?? []
print("kinds:", kinds)
check(kinds == ["industrial", "hdb", "building", "landed", "hdb"], "detail: stop kinds")

let d3 = DetailParser.parse([
    l("Today, 7:15 AM", 300), l("Priority", 390), l("10.1 km", 520),
    l("Ayer Rajah", 580, 146), l("1 Fusionopolis Pl, Galaxis, Singapore 138522", 640, 146),
    l("Marina Boulevard", 737, 146), l("9 Straits View, West Tower, Marina One Show", 798, 146), l("Gallery, Singapore", 845, 146),
    l("Car", 1016), l("CATERSPOT Food - Warmer bag needed - Show Order ID to restaurant", 1127, 180), l("NO TAKING TASK IN BETWEEN", 1394, 180),
    l("Slide to Take Order", 2360), l("S$24.90 + 2.00", 2530)])
check(d3?.fare == 24.9 && d3?.priority == 2 && d3?.noStacking == true, "detail: priority + no-stacking note")
check(d3.map { $0.stops.allSatisfy { StopClassifier.classify(name: $0.name, address: $0.address) == .office } } == true, "detail: offices")
let ds = Scorer.scoreDetail(fare: 38, priority: 0, tripKm: 37.9, deadKm: 3, stopMinutes: [8, 5, 8, 5, 5], parking: 0.5, target: 14)
print(String(format: "5-stop S$38: net %.2f, %.0f min, %.1f/hr", ds.net, ds.minutes, ds.perHour))

// Ticks line from the app
let tk = OfferParser.ticks([l("TICKS: A:P B:D C:-", 400)])
check(tk?["A"] == "P" && tk?["B"] == "D" && tk?["C"] == "-", "reads TICKS line")

// Completed tab (from real screenshot) → today's earnings
let comp = [l("Ongoing", 190), l("Completed", 190, 500), l("Canceled", 190, 900),
            l("Completed", 330), l("Today, 5:41 PM", 330, 730), l("4.5 km", 453), l("# 3641557891565196223", 450, 715),
            l("Sengkang", 514, 146), l("Punggol", 596, 146), l("S$7.78", 730, 950),
            l("Completed", 880), l("Today, 5:32 PM", 880, 725), l("2.9 km", 1003), l("# 3641552497413432338", 1000, 710),
            l("Sengkang", 1064, 146), l("Fernvale", 1145, 146), l("Hi, im delivering 2 boxes of ice cream.", 1272, 180), l("S$9.77", 1388, 945),
            l("Completed", 1540), l("Yesterday, 4:22 PM", 1540, 725), l("16.5 km", 1660), l("# 3634995849932804710", 1660, 700),
            l("Woodlands", 1720, 146), l("Ang Mo Kio", 1800, 146), l("S$15.96", 1930, 915)]
check(DayParsers.isCompletedTab(comp), "detects Completed tab")
let cj = DayParsers.completed(comp)
print("completed:", cj.map { "\($0.route) \($0.amount) today=\($0.today)" })
check(cj.count == 3 && cj.filter { $0.today }.reduce(0) { $0 + $1.amount } == 7.78 + 9.77, "today's earnings 17.55")
check(cj.first?.route == "Sengkang → Punggol", "completed route")
// Scheduled time and booked ranges
let ref = Calendar.current.date(bySettingHour: 2, minute: 0, second: 0, of: Date())!
let sd = DayParsers.scheduledDate("Today, 9:30 AM", now: ref)
check(sd.map { Calendar.current.component(.hour, from: $0) == 9 && Calendar.current.component(.minute, from: $0) == 30 } == true, "scheduled 9:30 AM")
check(DayParsers.scheduledDate("Tomorrow, 7:15 PM", now: ref).map { Calendar.current.component(.hour, from: $0) } == 19, "tomorrow 7:15 PM")
let bk = DayParsers.booked([l("BOOKED: 0930-1139 1400-1530", 500)])
check(bk?.count == 2 && bk?[0].0 == 570 && bk?[1].1 == 930, "reads BOOKED line")

if failures > 0 { print("\(failures) check(s) failed"); exit(1) }
print("All checks passed")
