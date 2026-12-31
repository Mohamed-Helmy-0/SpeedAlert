import Foundation

/// Speed limits from OpenStreetMap through the free Overpass service, kept for 30 days.
/// Use from the main thread only.
final class RoadStore {
    static let shared = RoadStore()

    private static let server = URL(string: "https://overpass-api.de/api/interpreter")!
    private static let userAgent = "SpeedAlertAE/0.2 (personal iPhone speed limit app)"
    /// Load the next square when this close to it, about 900 m.
    private static let ahead = 0.008
    private static let keepSeconds = 30.0 * 24 * 3600
    private static let retrySeconds = 30.0

    /// Last download problem, or nil.
    private(set) var error: String?

    private var loaded: [MapSquare.Key: [Road]] = [:]
    private var pending: Set<MapSquare.Key> = []
    private var retryAt = Date.distantPast
    private let worker = DispatchQueue(label: "roads")
    private let folder: URL
    private let session: URLSession

    private init() {
        folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("roads")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 1
        config.timeoutIntervalForRequest = 30
        session = URLSession(configuration: config)
    }

    /// Roads around a point. Returns at once and downloads whatever is missing.
    func around(lat: Double, lon: Double) -> [Road] {
        var keys = [MapSquare.key(lat: lat, lon: lon)]
        for i in [-1.0, 1.0] {
            for j in [-1.0, 1.0] {
                let k = MapSquare.key(lat: lat + i * Self.ahead, lon: lon + j * Self.ahead)
                if !keys.contains(k) { keys.append(k) }
            }
        }
        return keys.flatMap { roads($0) ?? [] }
    }

    /// Roads in the one square around a point, or nil while it downloads.
    func square(lat: Double, lon: Double) -> [Road]? {
        roads(MapSquare.key(lat: lat, lon: lon))
    }

    /// The downloaded parts of the same road near a place, for drawing it.
    func pieces(of place: Place, within radius: Double) -> [[Point]] {
        var seen: Set<Int64> = []
        return loaded.values.joined().filter { road in
            let other = Place(lat: 0, lon: 0, road: road)
            return other.roadName == place.roadName && other.roadID == place.roadID
                && road.points.contains { place.distance(lat: $0.lat, lon: $0.lon) <= radius }
                && seen.insert(road.id).inserted
        }.map(\.points)
    }

    func isReady(lat: Double, lon: Double) -> Bool {
        loaded[MapSquare.key(lat: lat, lon: lon)] != nil
    }

    private func roads(_ key: MapSquare.Key) -> [Road]? {
        if let r = loaded[key] { return r }
        guard !pending.contains(key) else { return nil }
        pending.insert(key)
        let mayDownload = Date() >= retryAt
        if mayDownload { error = nil }
        let file = folder.appendingPathComponent(key.fileName)
        worker.async {
            let saved = try? Data(contentsOf: file)
            let old = saved.flatMap { try? MapSquare.parse($0) }
            let date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
            let fresh = date.map { Date().timeIntervalSince($0) < Self.keepSeconds } ?? false
            DispatchQueue.main.async {
                if let old, fresh || !mayDownload {
                    self.finish(key, old)
                } else if mayDownload {
                    self.download(key, file: file, old: old)
                } else {
                    self.pending.remove(key)
                }
            }
        }
        return nil
    }

    private static func request(_ query: String) -> URLRequest {
        var request = URLRequest(url: server)
        request.httpMethod = "POST"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let text = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        request.httpBody = Data("data=\(text)".utf8)
        return request
    }

    /// Asks the map server something else, such as a city border.
    func ask(_ query: String) async throws -> Data {
        let (data, response) = try await session.data(for: Self.request(query))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw MapSquare.ServerBusy() }
        return data
    }

    private func finish(_ key: MapSquare.Key, _ roads: [Road]) {
        if loaded.count > 12 { loaded.removeAll() }
        loaded[key] = roads
        pending.remove(key)
    }

    private func download(_ key: MapSquare.Key, file: URL, old: [Road]?) {
        session.dataTask(with: Self.request(key.query)) { data, response, problem in
            var roads: [Road]?
            var message = problem?.localizedDescription
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if problem == nil && code != 200 {
                message = "server answered \(code)"
            } else if let data, problem == nil {
                do {
                    roads = try MapSquare.parse(data)
                    try? data.write(to: file, options: .atomic)
                } catch {
                    message = error is DecodingError ? "unexpected answer" : error.localizedDescription
                }
            }
            let result = roads, reason = message ?? "unknown problem"
            DispatchQueue.main.async {
                if let result {
                    self.finish(key, result)
                    return
                }
                self.retryAt = Date().addingTimeInterval(Self.retrySeconds)
                // An old copy is better than none.
                if let old {
                    self.finish(key, old)
                } else {
                    self.error = "Map download failed, will retry: \(reason)"
                    self.pending.remove(key)
                }
            }
        }.resume()
    }
}
