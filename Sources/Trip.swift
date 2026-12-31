import Foundation

/// A stretch of a trip above the speed limit.
struct Crossing: Codable, Equatable, Identifiable {
    var id = UUID()
    let start: Date
    let lat: Double
    let lon: Double
    let road: String?
    let limit: Int
    var top: Int
    var seconds: Double
    /// False when the speed stayed within the extra speed that was allowed there.
    var alerted: Bool
}

/// The facts about a trip. Its line on the map is kept apart, because it is much bigger.
struct Trip: Codable, Equatable, Identifiable {
    var id = UUID()
    let start: Date
    var end: Date
    var meters = 0.0
    var topSpeed = 0
    var from: String?
    var to: String?
    var crossings: [Crossing] = []

    var seconds: Double { end.timeIntervalSince(start) }
}

struct TripPoint: Codable, Equatable {
    /// How the speed was from here on: 0 fine, 1 above the limit but allowed, 2 above what is allowed.
    let level: Int
    let lat: Double
    let lon: Double
}

struct TripReading {
    var time: Date
    var lat: Double
    var lon: Double
    /// Metres.
    var accuracy: Double
    var speed: Int
    var limit: Int
    var alerted: Bool
    var road: String?
}

/// Turns GPS readings into trips. A trip starts by driving and ends after five minutes of standing still.
struct TripRecorder {
    static let parkedAfter = 300.0
    /// km/h. Slower is standing still or walking.
    static let moving = 5

    private(set) var trip: Trip?
    private(set) var points: [TripPoint] = []
    private var last: Place?
    private var lastPoint: Place?
    /// Readings above the limit in a row, before they count as a crossing. Stops one GPS jump from counting.
    private var first: TripReading?
    private var isAbove = false
    private var fineCount = 0

    var isWorthKeeping: Bool { (trip?.meters ?? 0) >= 300 }

    mutating func add(_ r: TripReading) {
        guard r.speed >= 0, r.accuracy >= 0, r.accuracy <= 50 else { return }
        if trip == nil {
            guard r.speed > CheckRate.drivingSpeed else { return }
            self = TripRecorder()
            trip = Trip(start: r.time, end: r.time)
        }
        let level = r.limit > 0 && r.speed > r.limit ? (r.alerted ? 2 : 1) : 0
        trackCrossing(r, isAbove: level > 0)
        guard r.speed > Self.moving else { return }
        trip?.end = r.time
        let top = max(trip?.topSpeed ?? 0, r.speed)
        trip?.topSpeed = top
        if let road = r.road {
            if trip?.from == nil { trip?.from = road }
            trip?.to = road
        }
        let here = Place(lat: r.lat, lon: r.lon, roadName: nil, roadID: nil)
        if let last {
            let step = last.distance(lat: r.lat, lon: r.lon)
            // Small steps are mostly GPS noise, so they wait until they add up.
            if step >= 10 {
                trip?.meters += step
                self.last = here
            }
        } else {
            last = here
        }
        if points.last?.level != level || (lastPoint?.distance(lat: r.lat, lon: r.lon) ?? 100) >= 25 {
            points.append(TripPoint(level: level, lat: r.lat, lon: r.lon))
            lastPoint = here
        }
    }

    private mutating func trackCrossing(_ r: TripReading, isAbove now: Bool) {
        guard let count = trip?.crossings.count else { return }
        if isAbove, trip?.crossings[count - 1].limit != r.limit { isAbove = false }
        if !now {
            first = nil
            fineCount += 1
            if fineCount >= 3 { isAbove = false }
            return
        }
        fineCount = 0
        if isAbove {
            guard var open = trip?.crossings[count - 1] else { return }
            open.top = max(open.top, r.speed)
            open.seconds = r.time.timeIntervalSince(open.start)
            open.alerted = open.alerted || r.alerted
            trip?.crossings[count - 1] = open
        } else if let start = first, start.limit == r.limit {
            trip?.crossings.append(Crossing(start: start.time, lat: start.lat, lon: start.lon, road: start.road ?? r.road,
                                            limit: r.limit, top: max(start.speed, r.speed),
                                            seconds: r.time.timeIntervalSince(start.time),
                                            alerted: start.alerted || r.alerted))
            isAbove = true
            first = nil
        } else {
            first = r
        }
    }

    func isParked(_ now: Date) -> Bool {
        trip.map { now.timeIntervalSince($0.end) >= Self.parkedAfter } ?? false
    }
}
