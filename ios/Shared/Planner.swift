import Foundation

/// One job on board, with its places already located.
struct PlanOrder {
    let pickup: String
    let drop: String
    let p: LatLng
    let d: LatLng
}

struct RoutePlan {
    let steps: [String]      // e.g. ["Pick up Marsiling Estate", "Drop Ang Mo Kio", "Drop Sultan Gate", "🎯 399849"]
    let km: Double
    let stops: Int           // pickups + drops still to do (not the goal)
    let assumedCollected: String  // the job we assume you're already carrying / standing at
}

/**
 Best order to do your on-board jobs (and finish at your goal, if set).

 The iPhone reader has no GPS and can't see which parcels you've collected, so it assumes you are
 at (or have collected) one job's pickup — whichever makes the shortest total route — and plans
 the rest from there: every other pickup before its drop, then the goal last.
 */
enum Planner {
    private struct Stop { let loc: LatLng; let label: String; let job: Int; let pickup: Bool }

    static func best(_ orders: [PlanOrder], goal: (name: String, loc: LatLng)?) -> RoutePlan? {
        guard !orders.isEmpty, orders.count <= 5 else { return nil }
        var bestPlan: RoutePlan? = nil

        for s in orders.indices {
            var stops: [Stop] = []
            for (i, o) in orders.enumerated() {
                if i != s { stops.append(Stop(loc: o.p, label: "Pick up \(o.pickup)", job: i, pickup: true)) }
                stops.append(Stop(loc: o.d, label: "Drop \(o.drop)", job: i, pickup: false))
            }
            var used = [Bool](repeating: false, count: stops.count)
            var path: [Int] = []
            var bestKm = Double.greatestFiniteMagnitude
            var bestPath: [Int] = []

            func go(_ cur: LatLng, _ km: Double) {
                if km >= bestKm { return }
                if path.count == stops.count {
                    let total = km + (goal.map { Geo.km(cur, $0.loc) } ?? 0)
                    if total < bestKm { bestKm = total; bestPath = path }
                    return
                }
                for i in stops.indices where !used[i] {
                    let st = stops[i]
                    if !st.pickup && st.job != s {
                        // its pickup must come first
                        guard let pi = stops.firstIndex(where: { $0.job == st.job && $0.pickup }), used[pi] else { continue }
                    }
                    used[i] = true; path.append(i)
                    go(st.loc, km + Geo.km(cur, st.loc))
                    path.removeLast(); used[i] = false
                }
            }
            go(orders[s].p, 0)

            if bestKm < (bestPlan?.km ?? .greatestFiniteMagnitude) {
                var steps = bestPath.map { stops[$0].label }
                if let g = goal { steps.append("🎯 \(g.name)") }
                bestPlan = RoutePlan(steps: steps, km: bestKm, stops: stops.count, assumedCollected: orders[s].pickup)
            }
        }
        return bestPlan
    }
}
