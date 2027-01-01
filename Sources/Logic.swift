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
    /// Below minSpeed it never alerts, whatever the limit.
    /// trusted means the reading cannot be a GPS jump, so one is enough to alert.
    mutating func update(speed: Int, limit: Int, margin: Int, minSpeed: Int = 0, trusted: Bool = false,
                         now: Double) -> Event {
        if speed < 0 || limit <= 0 {
            let was = isOver
            isOver = false
            count = 0
            return was ? .cleared : .none
        }
        let fast = speed > limit + margin && speed >= minSpeed
        if fast != isOver {
            count += 1
            if count < (fast && trusted ? 1 : Self.needed) { return .none }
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

/// GPS speed is smoothed, so it trails behind while the speed changes.
/// This adds the change expected since the reading, and tells steady readings from GPS jumps.
struct SpeedLead {
    /// Seconds the smoothing is assumed to trail behind.
    static let smoothing = 1.0
    static let maxLead = 2.5
    /// m/s per second. More than a car can do, so it must be a GPS jump.
    static let jump = 6.0

    private(set) var isSteady = false
    private var history: [(time: Double, speed: Double)] = []

    /// speed and accuracy are in m/s, below 0 if unknown. time is when the reading was made. All times in seconds.
    mutating func update(speed: Double, accuracy: Double, time: Double, now: Double) -> Double {
        guard speed >= 0 else {
            self = SpeedLead()
            return -1
        }
        if let last = history.last {
            if time > last.time {
                let gap = time - last.time
                let smooth = gap < 3 && abs(speed - last.speed) / gap <= Self.jump
                if !smooth { history = [] }
                isSteady = smooth && accuracy >= 0 && accuracy <= 1.5
                history.append((time: time, speed: speed))
            }
        } else {
            history.append((time: time, speed: speed))
        }
        history.removeAll { $0.time < time - 2.5 }
        guard isSteady, let first = history.first, let last = history.last, last.time - first.time >= 0.9 else { return speed }
        let change = (last.speed - first.speed) / (last.time - first.time)
        // Small changes are noise.
        if abs(change) < 0.5 { return speed }
        let lead = min(max(now - time, 0) + Self.smoothing, Self.maxLead)
        return max(0, speed + min(max(change, -4), 4) * lead)
    }
}

/// Simulated car: a 40 second cycle from 20 under the limit to 20 over it and back.
func autoSpeed(limit: Int, elapsed: Double) -> Int {
    let t = elapsed.truncatingRemainder(dividingBy: 40) / 20
    return limit - 20 + Int((40 * (t < 1 ? t : 2 - t)).rounded())
}

struct Point: Codable, Equatable {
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
    /// A ramp or curve that joins two roads.
    let isLink: Bool
    let points: [Point]
    let south, north, west, east: Double

    init(id: Int64, name: String, limit: Int, oneway: Int, isLink: Bool = false, points: [Point]) {
        self.id = id
        self.name = name
        self.limit = limit
        self.oneway = oneway
        self.isLink = isLink
        self.points = points
        south = points.map(\.lat).min() ?? 90
        north = points.map(\.lat).max() ?? -90
        west = points.map(\.lon).min() ?? 180
        east = points.map(\.lon).max() ?? -180
    }

    /// True when a point is at most this many metres from the road.
    func isWithin(_ meters: Double, lat: Double, lon: Double) -> Bool {
        let ky = 111_320.0, kx = ky * cos(lat * .pi / 180)
        if lat < south - meters / ky || lat > north + meters / ky || lon < west - meters / kx || lon > east + meters / kx { return false }
        return zip(points, points.dropFirst()).contains { a, b in
            let ax = (a.lon - lon) * kx, ay = (a.lat - lat) * ky
            let dx = (b.lon - a.lon) * kx, dy = (b.lat - a.lat) * ky
            let len2 = dx * dx + dy * dy
            let t = len2 == 0 ? 0 : max(0, min(1, -(ax * dx + ay * dy) / len2))
            let px = ax + t * dx, py = ay + t * dy
            return px * px + py * py <= meters * meters
        }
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
            return Road(id: way.id, name: name, limit: limit, oneway: oneway, isLink: type.hasSuffix("_link"), points: points)
        }
    }
}

/// Where the car is, and on which road.
struct Place: Codable, Equatable {
    var lat: Double
    var lon: Double
    var roadName: String?
    /// Only for roads without a name.
    var roadID: Int64?

    /// Far out at sea, so trying things with the simulated car never affects real driving.
    static let simulated = Place(lat: 0, lon: 0, roadName: "Simulated car", roadID: nil)

    init(lat: Double, lon: Double, roadName: String?, roadID: Int64?) {
        self.lat = lat
        self.lon = lon
        self.roadName = roadName
        self.roadID = roadID
    }

    init(lat: Double, lon: Double, road: Road?) {
        let named = road.map { !$0.name.hasPrefix("Unnamed ") } ?? false
        self.init(lat: lat, lon: lon, roadName: named ? road?.name : nil, roadID: named ? nil : road?.id)
    }

    /// Metres. Accurate enough for the sizes used here.
    func distance(lat: Double, lon: Double) -> Double {
        let dy = (lat - self.lat) * 111_320
        let dx = (lon - self.lon) * 111_320 * cos(self.lat * .pi / 180)
        return (dx * dx + dy * dy).squareRoot()
    }
}

/// The choices on an alert.
enum QuickChoice: String, CaseIterable, Identifiable {
    case ignoreNow, ignoreRoad, ignoreArea, allowArea

    static let extra = 20

    var id: String { rawValue }
    var title: String {
        switch self {
        case .ignoreNow: return "Ignore here for 1 hour"
        case .ignoreRoad: return "Always ignore this road"
        case .ignoreArea: return "Always ignore this area"
        case .allowArea: return "Allow \(Self.extra) km/h over in this area"
        }
    }
}

/// A saved road or area where alerts are ignored, or where some extra speed is allowed.
struct AlertRule: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var lat: Double
    var lon: Double
    /// Metres. A road rule has one too, because street names repeat across a city.
    var radius: Double
    /// Set for a rule about one road. Both nil means every road in the circle.
    var roadName: String?
    var roadID: Int64?
    var ignore: Bool
    /// km/h over the limit before alerting. Replaces the general margin. Not used when ignoring.
    var extra = QuickChoice.extra
    /// When it ends, or nil for always.
    var until: Date?
    /// Set for a whole emirate. Its border is used and the circle is not.
    var emirate: String?
    /// Extra speed only where the limit is this or less, or nil for every limit.
    var maxLimit: Int?
    /// The parts of the road known when it was picked on the map. Only for drawing.
    var lines: [[Point]]?
    /// Set for a city picked on the map. Used like an emirate's border.
    var border: [[Point]]?

    var hasBorder: Bool { emirate != nil || border != nil }
    var outlines: [[Point]] { emirate.flatMap(Emirate.find)?.outlines ?? border ?? [] }

    /// The extra speed on a date. It is 0 once the emirate has ended its speed buffer.
    func allowedExtra(_ now: Date) -> Int {
        if let end = emirate.flatMap(Emirate.find)?.extraEnds, now >= end { return 0 }
        return extra
    }

    var isRoad: Bool { roadName != nil || roadID != nil }

    func isActive(_ now: Date) -> Bool { until.map { now < $0 } ?? true }

    func covers(_ place: Place, now: Date) -> Bool {
        guard isActive(now) else { return false }
        if hasBorder { return Border.contains(outlines, lat: place.lat, lon: place.lon) }
        guard place.distance(lat: lat, lon: lon) <= radius else { return false }
        if let roadName { return roadName == place.roadName }
        if let roadID { return roadID == place.roadID }
        return true
    }

    static func quick(_ choice: QuickChoice, at place: Place, now: Date) -> AlertRule {
        let wantsRoad = choice == .ignoreNow || choice == .ignoreRoad
        let isRoad = wantsRoad && (place.roadName != nil || place.roadID != nil)
        let label = place.roadName ?? "Unnamed road"
        return AlertRule(
            name: isRoad ? label : "Area near \(label)",
            lat: place.lat, lon: place.lon,
            radius: isRoad || choice == .allowArea ? 5_000 : 1_000,
            roadName: isRoad ? place.roadName : nil,
            roadID: isRoad ? place.roadID : nil,
            ignore: choice != .allowArea,
            until: choice == .ignoreNow ? now.addingTimeInterval(3_600) : nil)
    }

    struct Ruling: Equatable {
        var ignored = false
        var margin: Int
        var hasAllowance = false
    }

    /// Ignoring wins. Otherwise a road beats an area, and a small circle beats a big one.
    static func ruling(_ rules: [AlertRule], at place: Place?, limit: Int, margin: Int, now: Date) -> Ruling {
        var result = Ruling(margin: margin)
        guard let place else { return result }
        let here = rules.filter { $0.covers(place, now: now) }
        result.ignored = here.contains { $0.ignore }
        let best = here.filter { !$0.ignore && limit <= ($0.maxLimit ?? Int.max) }.min {
            ($0.isRoad ? 0 : 1, $0.radius) < ($1.isRoad ? 0 : 1, $1.radius)
        }
        if let best {
            result.margin = best.allowedExtra(now)
            result.hasAllowance = result.margin > 0
        }
        return result
    }
}

/// The alert sounds to choose from.
enum Tone: String, CaseIterable, Identifiable {
    case buzzer, beeps, siren, horn, chime

    var id: String { rawValue }
    var title: String {
        switch self {
        case .buzzer: return "Buzzer"
        case .beeps: return "Fast beeps"
        case .siren: return "Siren"
        case .horn: return "Horn"
        case .chime: return "Soft chime"
        }
    }

    var seconds: Double {
        switch self {
        case .buzzer: return 0.35 * 3
        case .beeps: return 1.0
        case .siren: return 1.6
        case .horn: return 0.9
        case .chime: return 1.2
        }
    }

    /// Square waves sound harsh, sine waves sound soft.
    var isHarsh: Bool { self == .buzzer || self == .horn || self == .beeps }

    /// Two frequencies in Hz and the volume from 0 to 1, at a time in seconds.
    func wave(at t: Double) -> (hz: [Double], volume: Double) {
        switch self {
        case .buzzer:
            // Slightly out of tune gives the rough buzzer sound.
            return ([620, 655], t.truncatingRemainder(dividingBy: 0.35) < 0.25 ? 1 : 0)
        case .beeps:
            return ([1_400, 1_400], t.truncatingRemainder(dividingBy: 0.2) < 0.1 ? 1 : 0)
        case .siren:
            let part = t.truncatingRemainder(dividingBy: 0.8) / 0.4
            let hz = 700 + 700 * (part < 1 ? part : 2 - part)
            return ([hz, hz], 1)
        case .horn:
            return ([349, 440], 1)
        case .chime:
            let second = t >= 0.4
            let hz: Double = second ? 659 : 880
            return ([hz, hz], exp(-4 * (second ? t - 0.4 : t)))
        }
    }
}

/// An alert sound as a WAV file.
func toneSound(_ tone: Tone) -> Data {
    let rate = 22_050
    var samples = Data()
    var phase = [0.0, 0.0]
    for i in 0..<Int(Double(rate) * tone.seconds) {
        let (hz, volume) = tone.wave(at: Double(i) / Double(rate))
        var v = 0.0
        for n in 0..<2 {
            let s = sin(2 * .pi * phase[n])
            if tone.isHarsh { v += s >= 0 ? 0.45 : -0.45 } else { v += 0.45 * s }
            phase[n] += hz[n] / Double(rate)
        }
        withUnsafeBytes(of: Int16(v * volume * 32_767).littleEndian) { samples.append(contentsOf: $0) }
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
