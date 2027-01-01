import Foundation

/// Radar positions, kept for 7 days. Use from the main thread only.
final class RadarStore {
    static let shared = RadarStore()

    enum Answer { case loading, failed, ready([Radar]) }

    private static let keepSeconds = 7.0 * 24 * 3600
    private static let retrySeconds = 60.0

    private var loaded: [RadarSquare.Key: [Radar]] = [:]
    private var pending: Set<RadarSquare.Key> = []
    private var failedAt: [RadarSquare.Key: Date] = [:]
    private let folder: URL

    private init() {
        folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("radars")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// The radars around a point. Returns at once and downloads them if they are missing.
    func around(lat: Double, lon: Double) -> Answer {
        let key = RadarSquare.key(lat: lat, lon: lon)
        if let radars = loaded[key] { return .ready(radars) }
        if pending.contains(key) { return .loading }
        if let failed = failedAt[key], Date().timeIntervalSince(failed) < Self.retrySeconds { return .failed }
        pending.insert(key)
        let file = folder.appendingPathComponent(key.fileName), roads = RoadStore.shared
        Task { @MainActor in
            let radars = await Self.load(key, file: file, from: roads)
            pending.remove(key)
            failedAt[key] = radars == nil ? Date() : nil
            if let radars {
                if loaded.count > 8 { loaded.removeAll() }
                loaded[key] = radars
            }
        }
        return .loading
    }

    /// Reading this much map data takes a moment, so it is kept off the main thread.
    private static func load(_ key: RadarSquare.Key, file: URL, from roads: RoadStore) async -> [Radar]? {
        let old = (try? Data(contentsOf: file)).flatMap { try? RadarSquare.parse($0) }
        let date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        if let old, let date, Date().timeIntervalSince(date) < keepSeconds { return old }
        guard let data = try? await roads.ask(key.query), let new = try? RadarSquare.parse(data) else {
            // An old copy is better than none.
            return old
        }
        try? data.write(to: file, options: .atomic)
        return new
    }
}
