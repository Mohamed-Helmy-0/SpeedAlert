import Foundation

/// A speed limit that the driver says is different from the map.
struct LimitReport: Codable, Equatable, Identifiable {
    var id = UUID()
    let roadID: Int64
    /// Nil for a road without a name. Then only this piece of the map is changed.
    let roadName: String?
    let lat: Double
    let lon: Double
    /// What the map said, or 0 if it had no limit.
    let mapLimit: Int
    let limit: Int
    /// Metres from the place of the report.
    let radius: Double
    let date: Date
    /// For later, when there is a server to send reports to.
    var isSent = false

    init(road: Road, lat: Double, lon: Double, limit: Int, radius: Double, date: Date) {
        roadID = road.id
        roadName = Place(lat: lat, lon: lon, road: road).roadName
        self.lat = lat
        self.lon = lon
        mapLimit = road.limit
        self.limit = limit
        self.radius = radius
        self.date = date
    }

    /// The map cuts a road into pieces. Pieces with another limit on the map are left alone.
    func covers(_ road: Road, lat: Double, lon: Double) -> Bool {
        if road.id == roadID { return true }
        guard let roadName, road.name == roadName, road.limit == mapLimit else { return false }
        return Place(lat: self.lat, lon: self.lon, roadName: nil, roadID: nil).distance(lat: lat, lon: lon) <= radius
    }

    /// The newest report wins.
    static func find(_ reports: [LimitReport], road: Road, lat: Double, lon: Double) -> LimitReport? {
        reports.filter { $0.covers(road, lat: lat, lon: lon) }.max { $0.date < $1.date }
    }
}
