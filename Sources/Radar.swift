import Foundation

/// A fixed speed camera from OpenStreetMap, and the roads right next to it.
struct Radar {
    let lat: Double
    let lon: Double
    let names: Set<String>
    let ids: Set<Int64>

    /// Metres. How far along a road one radar counts, in both directions.
    static let reach = 5_000.0

    /// True when this radar is on the same road, not far away. The map cuts roads into pieces, so names count too.
    func watches(_ road: Road, lat: Double, lon: Double) -> Bool {
        let here = Place(lat: lat, lon: lon, road: road)
        let sameName = here.roadName.map { names.contains($0) } ?? false
        guard sameName || ids.contains(road.id) else { return false }
        return here.distance(lat: self.lat, lon: self.lon) <= Self.reach
    }
}

/// Radars are downloaded in squares of about 50 km.
enum RadarSquare {
    static let size = 0.5
    /// Metres between a radar and the middle of the road it stands at.
    private static let beside = 30.0

    struct Key: Hashable {
        let y: Int
        let x: Int
        var fileName: String { "\(y)_\(x).json" }

        /// A little bigger than the square, so radars just outside it count as well.
        var query: String {
            let size = RadarSquare.size
            let s = Double(y) * size, w = Double(x) * size
            let padLat = 0.06, padLon = padLat / max(cos((s + size / 2) * .pi / 180), 0.1)
            let box = [s - padLat, w - padLon, s + size + padLat, w + size + padLon]
                .map { String(format: "%.5f", $0) }.joined(separator: ",")
            return "[out:json][timeout:25];(node[\"highway\"=\"speed_camera\"](\(box));"
                + "relation[\"type\"=\"enforcement\"][\"enforcement\"=\"maxspeed\"](\(box))->.r;node(r.r:\"device\");)->.c;.c out;"
                + "way(around.c:30)[\"highway\"~\"^(motorway|trunk|primary|secondary|tertiary|unclassified|residential|living_street)(_link)?$\"];out tags geom;"
        }
    }

    static func key(lat: Double, lon: Double) -> Key {
        Key(y: Int((lat / size).rounded(.down)), x: Int((lon / size).rounded(.down)))
    }

    private struct Answer: Decodable {
        struct Item: Decodable {
            let type: String
            let lat: Double?
            let lon: Double?
        }
        let elements: [Item]
    }

    static func parse(_ data: Data) throws -> [Radar] {
        let roads = try MapSquare.parse(data)
        return try JSONDecoder().decode(Answer.self, from: data).elements.compactMap { item in
            guard item.type == "node", let lat = item.lat, let lon = item.lon else { return nil }
            let near = roads.filter { $0.isWithin(beside, lat: lat, lon: lon) }
            return Radar(lat: lat, lon: lon,
                         names: Set(near.compactMap { Place(lat: lat, lon: lon, road: $0).roadName }),
                         ids: Set(near.map(\.id)))
        }
    }
}

/// Why there are no alerts on a road, apart from the saved places.
enum Quiet {
    case link, noRadar

    /// radars is nil when they are not known. Then, or when the map has none in the whole area,
    /// a road without a radar proves nothing, so alerts stay on.
    static func find(_ road: Road?, lat: Double, lon: Double, skipLinks: Bool, onlyRadars: Bool, radars: [Radar]?) -> Quiet? {
        guard let road else { return nil }
        if skipLinks && road.isLink { return .link }
        guard onlyRadars, let radars, !radars.isEmpty else { return nil }
        return radars.contains { $0.watches(road, lat: lat, lon: lon) } ? nil : .noRadar
    }
}
