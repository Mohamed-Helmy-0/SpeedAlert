import Foundation

/// City and region borders anywhere in the world, from OpenStreetMap. Each border is a list of closed outlines.
enum Border {
    /// A city, district or region that can be picked.
    struct Choice: Identifiable, Equatable {
        let id: Int64
        let name: String
        let kilometers: Int
        var title: String { "\(name), \(kilometers) km across" }
    }

    struct Broken: LocalizedError { var errorDescription: String? { "This border is not complete on the map. Use Area instead" } }

    /// Bigger areas are left out: their borders are too large to download.
    static let maxKilometers = 500
    static let maxPoints = 2_000

    static func choicesQuery(lat: Double, lon: Double) -> String {
        "[out:json][timeout:25];is_in(\(String(format: "%.5f,%.5f", lat, lon)))->.a;"
            + "rel(pivot.a)[\"boundary\"=\"administrative\"][\"admin_level\"~\"^([4-9]|10)$\"];out tags bb;"
    }

    static func outlinesQuery(_ id: Int64) -> String { "[out:json][timeout:25];rel(\(id));out geom;" }

    private struct Answer: Decodable {
        struct Bounds: Decodable { let minlat, minlon, maxlat, maxlon: Double }
        struct Member: Decodable {
            let type: String
            let role: String
            let geometry: [Point]?
        }
        struct Relation: Decodable {
            let id: Int64
            let tags: [String: String]?
            let bounds: Bounds?
            let members: [Member]?
        }
        let elements: [Relation]
        let remark: String?
    }

    private static func decode(_ data: Data) throws -> [Answer.Relation] {
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        if answer.remark != nil { throw MapSquare.ServerBusy() }
        return answer.elements
    }

    /// The smallest first.
    static func parseChoices(_ data: Data) throws -> [Choice] {
        try decode(data).compactMap { relation -> Choice? in
            guard let b = relation.bounds, let name = relation.tags?["name:en"] ?? relation.tags?["name"] else { return nil }
            let corner = Place(lat: b.minlat, lon: b.minlon, roadName: nil, roadID: nil)
            let size = max(corner.distance(lat: b.maxlat, lon: b.minlon), corner.distance(lat: b.minlat, lon: b.maxlon))
            return Choice(id: relation.id, name: name, kilometers: max(1, Int((size / 1_000).rounded())))
        }
        .filter { $0.kilometers <= maxKilometers }
        .sorted { $0.kilometers < $1.kilometers }
    }

    static func parseOutlines(_ data: Data) throws -> [[Point]] {
        let members = try decode(data).first?.members ?? []
        let ways = members.filter { $0.type == "way" && ($0.role == "outer" || $0.role == "inner" || $0.role.isEmpty) }
        let full = try join(ways.compactMap(\.geometry).filter { $0.count > 1 })
        var tolerance = 30.0
        while true {
            // A small island can shrink to nothing.
            let result = full.map { simplify($0, tolerance: tolerance) }.filter { $0.count > 3 }
            if result.isEmpty { throw Broken() }
            if result.reduce(0, { $0 + $1.count }) <= maxPoints { return result }
            tolerance *= 1.5
        }
    }

    /// The map stores a border in pieces, in any order and direction. A gap is refused, because
    /// a wrong border would change alerts in the wrong place.
    static func join(_ pieces: [[Point]]) throws -> [[Point]] {
        var left = pieces
        var outlines: [[Point]] = []
        while var outline = left.popLast() {
            while outline.first != outline.last {
                if let i = left.firstIndex(where: { $0.first == outline.last }) {
                    outline += left.remove(at: i).dropFirst()
                } else if let i = left.firstIndex(where: { $0.last == outline.last }) {
                    outline += left.remove(at: i).reversed().dropFirst()
                } else {
                    throw Broken()
                }
            }
            outlines.append(outline)
        }
        return outlines
    }

    /// Drops points that lie within the tolerance, in metres, of the line that is left.
    static func simplify(_ points: [Point], tolerance: Double) -> [Point] {
        guard points.count > 3 else { return points }
        let ky = 111_320.0, kx = ky * cos(points[0].lat * .pi / 180)
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var parts = [(0, points.count - 1)]
        while let (from, to) = parts.popLast() {
            if to - from < 2 { continue }
            let a = points[from]
            let dx = (points[to].lon - a.lon) * kx, dy = (points[to].lat - a.lat) * ky
            let length2 = dx * dx + dy * dy
            var worst = from, far = tolerance
            for i in (from + 1)..<to {
                let px = (points[i].lon - a.lon) * kx, py = (points[i].lat - a.lat) * ky
                let t = length2 == 0 ? 0 : max(0, min(1, (px * dx + py * dy) / length2))
                let ex = px - t * dx, ey = py - t * dy
                let distance = (ex * ex + ey * ey).squareRoot()
                if distance > far { far = distance; worst = i }
            }
            if worst != from {
                keep[worst] = true
                parts.append((from, worst))
                parts.append((worst, to))
            }
        }
        return zip(points, keep).filter { $0.1 }.map { $0.0 }
    }

    /// Counts border crossings to the east. An odd number means inside, so holes work too.
    static func contains(_ outlines: [[Point]], lat: Double, lon: Double) -> Bool {
        var inside = false
        for outline in outlines {
            for (a, b) in zip(outline, outline.dropFirst()) where (a.lat > lat) != (b.lat > lat) {
                let crossing = a.lon + (b.lon - a.lon) * (lat - a.lat) / (b.lat - a.lat)
                if lon < crossing { inside.toggle() }
            }
        }
        return inside
    }
}
