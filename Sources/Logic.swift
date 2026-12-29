import Foundation

/// Decides when to alert. Call once a second. Same rules as the Android app.
struct OverSpeedLogic {
    enum Event { case none, alert, cleared }

    /// Readings in a row needed before changing state. Stops one GPS jump from alerting.
    static let needed = 2
    static let repeatSeconds = 10.0

    private(set) var isOver = false
    private var count = 0
    private var lastAlert = 0.0

    /// speed is km/h, or below 0 if unknown. limit is 0 if unknown. now is in seconds.
    mutating func update(speed: Int, limit: Int, margin: Int, now: Double) -> Event {
        if speed < 0 || limit <= 0 {
            let was = isOver
            isOver = false
            count = 0
            return was ? .cleared : .none
        }
        let fast = speed > limit + margin
        if fast != isOver {
            count += 1
            if count < Self.needed { return .none }
            count = 0
            isOver = fast
            if fast { lastAlert = now }
            return fast ? .alert : .cleared
        }
        count = 0
        if isOver && now - lastAlert >= Self.repeatSeconds {
            lastAlert = now
            return .alert
        }
        return .none
    }
}

/// Simulated car: a 40 second cycle from 20 under the limit to 20 over it and back.
func autoSpeed(limit: Int, elapsed: Double) -> Int {
    let t = elapsed.truncatingRemainder(dividingBy: 40) / 20
    return limit - 20 + Int((40 * (t < 1 ? t : 2 - t)).rounded())
}

struct Point: Decodable, Equatable {
    let lat: Double
    let lon: Double
}

/// One road from OpenStreetMap.
struct Road {
    let id: Int64
    let name: String
    /// km/h, or 0 if the map has no limit for this road.
    let limit: Int
    /// 1 = one way in drawing order, -1 = one way against it, 0 = two way.
    let oneway: Int
    let points: [Point]
    let south, north, west, east: Double

    init(id: Int64, name: String, limit: Int, oneway: Int, points: [Point]) {
        self.id = id
        self.name = name
        self.limit = limit
        self.oneway = oneway
        self.points = points
        south = points.map(\.lat).min() ?? 90
        north = points.map(\.lat).max() ?? -90
        west = points.map(\.lon).min() ?? 180
        east = points.map(\.lon).max() ?? -180
    }

    /// "80" gives 80, "50 mph" gives 80. Text such as "AE:urban" gives 0.
    static func parseLimit(_ tag: String?) -> Int {
        guard var t = tag?.trimmingCharacters(in: .whitespaces).lowercased() else { return 0 }
        let mph = t.hasSuffix("mph")
        if mph { t = String(t.dropLast(3)) } else if t.hasSuffix("km/h") { t = String(t.dropLast(4)) }
        guard let v = Double(t.trimmingCharacters(in: .whitespaces)), v > 0, v <= 200 else { return 0 }
        return Int((mph ? v * 1.609344 : v).rounded())
    }
}

/// Picks the road you are on, and ignores brief jumps to a neighbouring road.
struct RoadMatcher {
    private static let metersPerDegree = 111_320.0
    /// The same new answer is needed this many times in a row before switching road.
    static let needed = 3

    private(set) var current: Road?
    private var candidate: Int64?
    private var count = 0

    /// heading is in degrees, or nil when too slow for it to be reliable.
    mutating func update(_ roads: [Road], lat: Double, lon: Double, heading: Double?, accuracy: Double) -> Road? {
        let best = nearest(roads, lat: lat, lon: lon, heading: heading, accuracy: accuracy)
        if best?.id == current?.id {
            current = best
            count = 0
            return current
        }
        if count > 0 && best?.id == candidate { count += 1 } else { candidate = best?.id; count = 1 }
        if count >= Self.needed || (current == nil && best != nil) {
            current = best
            count = 0
        }
        return current
    }

    func nearest(_ roads: [Road], lat: Double, lon: Double, heading: Double?, accuracy: Double) -> Road? {
        let reach = 20 + min(max(accuracy, 0), 20)
        let ky = Self.metersPerDegree, kx = ky * cos(lat * .pi / 180)
        let padLat = reach / ky, padLon = reach / kx
        var best: Road?
        var bestScore = Double.infinity
        for r in roads {
            if lat < r.south - padLat || lat > r.north + padLat || lon < r.west - padLon || lon > r.east + padLon { continue }
            for (a, b) in zip(r.points, r.points.dropFirst()) {
                let ax = (a.lon - lon) * kx, ay = (a.lat - lat) * ky
                let dx = (b.lon - a.lon) * kx, dy = (b.lat - a.lat) * ky
                let len2 = dx * dx + dy * dy
                if len2 == 0 { continue }
                let t = max(0, min(1, -(ax * dx + ay * dy) / len2))
                let px = ax + t * dx, py = ay + t * dy
                let dist = (px * px + py * py).squareRoot()
                if dist > reach { continue }
                var score = dist
                if let heading {
                    let along = atan2(dx, dy) * 180 / .pi
                    var off = Self.angle(heading, r.oneway < 0 ? along + 180 : along)
                    if r.oneway == 0 { off = min(off, 180 - off) }
                    if off > 45 { continue }
                    score += off * 0.3
                }
                if r.id == current?.id { score -= 5 }
                if score < bestScore { bestScore = score; best = r }
            }
        }
        return best
    }

    /// Smallest angle between two directions, 0 to 180.
    static func angle(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? 360 - d : d
    }
}

/// The map is split into squares of about 3 km, each downloaded once.
enum MapSquare {
    static let size = 0.03

    struct Key: Hashable {
        let y: Int
        let x: Int
        var fileName: String { "\(y)_\(x).json" }

        var query: String {
            let size = MapSquare.size
            let s = Double(y) * size, w = Double(x) * size
            let box = [s, w, s + size, w + size].map { String(format: "%.5f", $0) }.joined(separator: ",")
            return "[out:json][timeout:25];way"
                + "[\"highway\"~\"^(motorway|trunk|primary|secondary|tertiary|unclassified|residential|living_street|service)(_link)?$\"]"
                + "[\"service\"!~\"^(parking_aisle|driveway)$\"](\(box));out tags geom;"
        }
    }

    static func key(lat: Double, lon: Double) -> Key {
        Key(y: Int((lat / size).rounded(.down)), x: Int((lon / size).rounded(.down)))
    }

    private struct Answer: Decodable {
        struct Way: Decodable {
            let id: Int64
            let tags: [String: String]?
            let geometry: [Point]?
        }
        let elements: [Way]
        let remark: String?
    }

    struct ServerBusy: LocalizedError { var errorDescription: String? { "server busy" } }

    static func parse(_ data: Data) throws -> [Road] {
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        // Overpass reports a timeout as a normal answer with a remark and only part of the data.
        if answer.remark != nil { throw ServerBusy() }
        return answer.elements.compactMap { way in
            guard let tags = way.tags, let points = way.geometry, points.count > 1 else { return nil }
            let type = tags["highway"] ?? ""
            let name = tags["name:en"] ?? tags["name"] ?? tags["ref"]
                ?? "Unnamed \(type.replacingOccurrences(of: "_", with: " ")) road"
            var limit = Road.parseLimit(tags["maxspeed"])
            if limit == 0 { limit = Road.parseLimit(tags["maxspeed:forward"]) }
            let oneway: Int
            switch tags["oneway"] {
            case "-1": oneway = -1
            case "yes": oneway = 1
            case nil: oneway = type == "motorway" || tags["junction"] == "roundabout" ? 1 : 0
            default: oneway = 0
            }
            return Road(id: way.id, name: name, limit: limit, oneway: oneway, points: points)
        }
    }
}

/// The alert sound as a WAV file: three harsh buzzes, about one second in all.
func buzzerSound() -> Data {
    let rate = 22_050, pulse = 0.35, buzz = 0.25
    var samples = Data()
    for i in 0..<Int(Double(rate) * pulse * 3) {
        let t = Double(i) / Double(rate)
        var v = 0.0
        if t.truncatingRemainder(dividingBy: pulse) < buzz {
            // Two square waves slightly out of tune give the rough buzzer sound.
            for hz in [620.0, 655.0] { v += sin(2 * .pi * hz * t) >= 0 ? 0.45 : -0.45 }
        }
        withUnsafeBytes(of: Int16(v * 32_767).littleEndian) { samples.append(contentsOf: $0) }
    }
    var wav = Data()
    func text(_ s: String) { wav.append(contentsOf: s.utf8) }
    func u32(_ n: Int) { withUnsafeBytes(of: UInt32(n).littleEndian) { wav.append(contentsOf: $0) } }
    func u16(_ n: Int) { withUnsafeBytes(of: UInt16(n).littleEndian) { wav.append(contentsOf: $0) } }
    text("RIFF"); u32(36 + samples.count); text("WAVE")
    text("fmt "); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
    text("data"); u32(samples.count)
    wav.append(samples)
    return wav
}

/// Saves battery. Full GPS while driving, and a short look once a minute while parked or at home.
struct CheckRate {
    static let drivingSpeed = 20
    /// Slow for this long before resting, so traffic lights do not count.
    static let restAfter = 180.0
    static let every = 60.0
    static let look = 15.0

    private(set) var isResting = false
    private var lastDriving: Double?
    private var restStart = 0.0

    /// Call once a second. speed is km/h, or below 0 if unknown. Returns true when full GPS is needed.
    mutating func update(speed: Int, moved: Bool, now: Double) -> Bool {
        if speed > Self.drivingSpeed || lastDriving == nil {
            lastDriving = now
            isResting = false
        }
        if !isResting {
            if now - (lastDriving ?? now) < Self.restAfter { return true }
            isResting = true
            restStart = now
            return false
        }
        if moved && now - restStart < Self.every { restStart = now - Self.every }
        if now - restStart >= Self.every + Self.look { restStart = now }
        return now - restStart >= Self.every
    }
}
