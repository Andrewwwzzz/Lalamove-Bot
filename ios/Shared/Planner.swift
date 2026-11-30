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
    let assumedCollected: String?  // set only when guessing (no GPS): the job we assume you're carrying
}

/// Best order to do your on-board jobs, finishing at your goal if set.
enum Planner {
    private struct Stop { let loc: LatLng; let label: String; let job: Int; let pickup: Bool }

    /// Exact search from `start`; jobs in `carried` need only their drop.
    private static func solve(start: LatLng, orders: [PlanOrder], carried: Set<Int>,
                              goal: (name: String, loc: LatLng)?) -> (km: Double, steps: [String], stops: Int)? {
        var stops: [Stop] = []
        for (i, o) in orders.enumerated() {
            if !carried.contains(i) { stops.append(Stop(loc: o.p, label: "Pick up \(o.pickup)", job: i, pickup: true)) }
            stops.append(Stop(loc: o.d, label: "Drop \(o.drop)", job: i, pickup: false))
        }
        if stops.count > 10 { return nil }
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
                if !st.pickup && !carried.contains(st.job) {
                    guard let pi = stops.firstIndex(where: { $0.job == st.job && $0.pickup }), used[pi] else { continue }
                }
                used[i] = true; path.append(i)
                go(st.loc, km + Geo.km(cur, st.loc))
                path.removeLast(); used[i] = false
            }
        }
        go(start, 0)
        var steps = bestPath.map { stops[$0].label }
        if let g = goal { steps.append("🎯 \(g.name)") }
        return (bestKm, steps, stops.count)
    }

    /// With live GPS: plan from where you are, knowing which parcels you've collected.
    static func plan(from here: LatLng, orders: [PlanOrder], picked: [Bool],
                     goal: (name: String, loc: LatLng)?) -> RoutePlan? {
        guard !orders.isEmpty, orders.count <= 5 else { return nil }
        let carried = Set(picked.indices.filter { picked[$0] })
        guard let r = solve(start: here, orders: orders, carried: carried, goal: goal) else { return nil }
        return RoutePlan(steps: r.steps, km: r.km, stops: r.stops, assumedCollected: nil)
    }

    /// Without GPS: assume you're at (or have collected) whichever job's pickup gives the shortest route.
    static func best(_ orders: [PlanOrder], goal: (name: String, loc: LatLng)?) -> RoutePlan? {
        guard !orders.isEmpty, orders.count <= 5 else { return nil }
        var bestPlan: RoutePlan? = nil
        for s in orders.indices {
            guard let r = solve(start: orders[s].p, orders: orders, carried: [s], goal: goal) else { continue }
            if r.km < (bestPlan?.km ?? .greatestFiniteMagnitude) {
                bestPlan = RoutePlan(steps: r.steps, km: r.km, stops: r.stops, assumedCollected: orders[s].pickup)
            }
        }
        return bestPlan
    }
}
