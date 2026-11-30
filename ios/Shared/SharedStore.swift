import Foundation

/**
 Storage shared between the app (which has GPS) and the screen reader (which doesn't).

 Uses an App Group. Sideloading tools often rename the group (e.g. add a team ID), so the actual
 group ID is read from the signed provisioning profile at runtime. If no group works, `defaults`
 is nil and the app falls back to showing coordinates on screen for the reader to pick up.
 */
enum SharedStore {
    static let baseGroup = "group.com.zx.offerreader"

    static let defaults: UserDefaults? = {
        for id in candidateGroups() {
            if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) != nil,
               let d = UserDefaults(suiteName: id) { return d }
        }
        return nil
    }()

    static var available: Bool { defaults != nil }

    /// Group IDs from this bundle's embedded.mobileprovision, then the original ID.
    private static func candidateGroups() -> [String] {
        var ids: [String] = []
        if let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
           let data = try? Data(contentsOf: url) {
            let text = String(decoding: data, as: UTF8.self)
            if let start = text.range(of: "<?xml"), let end = text.range(of: "</plist>"), start.lowerBound < end.upperBound,
               let plistData = String(text[start.lowerBound..<end.upperBound]).data(using: .utf8),
               let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
               let ent = plist["Entitlements"] as? [String: Any],
               let groups = ent["com.apple.security.application-groups"] as? [String] {
                ids += groups
            }
        }
        ids.append(baseGroup)
        return ids
    }

    // MARK: - Live location written by the app, read by the reader

    static func saveLocation(_ p: LatLng) {
        guard let d = defaults else { return }
        d.set(p.lat, forKey: "gpsLat"); d.set(p.lng, forKey: "gpsLng")
        d.set(Date().timeIntervalSince1970, forKey: "gpsAt")
    }

    /// Last GPS fix if it's fresher than `maxAge` seconds.
    static func location(maxAge: TimeInterval = 180) -> LatLng? {
        guard let d = defaults else { return nil }
        let at = d.double(forKey: "gpsAt")
        guard at > 0, Date().timeIntervalSince1970 - at < maxAge else { return nil }
        return LatLng(lat: d.double(forKey: "gpsLat"), lng: d.double(forKey: "gpsLng"))
    }
}
