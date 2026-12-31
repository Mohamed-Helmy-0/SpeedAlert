import MapKit
import SwiftUI

/// The trip history. Kept on this phone. Use from the main thread only.
final class TripStore: ObservableObject {
    static let shared = TripStore()

    /// The newest first.
    @Published private(set) var trips: [Trip] = []
    /// A trip deleted while still driving must not come back.
    private var deleted: Set<UUID> = []
    private let folder: URL

    private init() {
        folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("trips")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: list), let saved = try? JSONDecoder().decode([Trip].self, from: data) {
            trips = saved
        }
    }

    private var list: URL { folder.appendingPathComponent("trips.json") }
    private func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    func save(_ trip: Trip, points: [TripPoint]) {
        guard !deleted.contains(trip.id) else { return }
        write(points, to: file(trip.id))
        if let i = trips.firstIndex(where: { $0.id == trip.id }) { trips[i] = trip } else { trips.insert(trip, at: 0) }
        write(trips, to: list)
    }

    func points(_ id: UUID) -> [TripPoint] {
        (try? Data(contentsOf: file(id))).flatMap { try? JSONDecoder().decode([TripPoint].self, from: $0) } ?? []
    }

    func delete(_ ids: Set<UUID>) {
        deleted.formUnion(ids)
        for id in ids { try? FileManager.default.removeItem(at: file(id)) }
        trips.removeAll { ids.contains($0.id) }
        write(trips, to: list)
    }

    /// Must work while the phone is locked.
    private func write<T: Encodable>(_ value: T, to url: URL) {
        try? JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

private func lengthText(_ seconds: Double) -> String {
    let s = Int(seconds)
    if s < 60 { return "\(s) s" }
    return s < 3_600 ? "\(s / 60) min" : "\(s / 3_600) h \(s % 3_600 / 60) min"
}

private func title(_ trip: Trip) -> String {
    guard let from = trip.from, let to = trip.to else { return "Trip" }
    return from == to ? from : "\(from) to \(to)"
}

private func facts(_ trip: Trip) -> String {
    "\(distanceText(trip.meters)), \(lengthText(trip.seconds)), top speed \(trip.topSpeed) km/h"
}

private func countText(_ trip: Trip) -> String {
    switch trip.crossings.count {
    case 0: return "Never above the limit"
    case 1: return "Above the limit once"
    default: return "Above the limit \(trip.crossings.count) times"
    }
}

struct TripsView: View {
    @ObservedObject private var store = TripStore.shared
    @AppStorage(Keys.recordTrips) private var recordTrips = true
    @State private var deletingAll = false

    var body: some View {
        List {
            Section {
                ForEach(store.trips) { trip in
                    NavigationLink { TripDetail(trip: trip) } label: { row(trip) }
                }
                .onDelete { rows in store.delete(Set(rows.map { store.trips[$0].id })) }
            } footer: {
                Text(store.trips.isEmpty
                     ? "No trips yet. Tap Start in Drive, and each drive is saved here by itself."
                     : "Trips are kept on this phone. Swipe left to delete.")
            }
            Section {
                Toggle("Record trips", isOn: $recordTrips)
                if !store.trips.isEmpty {
                    Button("Delete all trips", role: .destructive) { deletingAll = true }
                }
            }
        }
        .navigationTitle("Trips")
        .confirmationDialog("Delete all trips?", isPresented: $deletingAll, titleVisibility: .visible) {
            Button("Delete all trips", role: .destructive) { store.delete(Set(store.trips.map(\.id))) }
        } message: {
            Text("You can't undo this.")
        }
    }

    private func row(_ trip: Trip) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(trip.start.formatted(date: .abbreviated, time: .shortened)).font(.subheadline).foregroundColor(.secondary)
            Text(title(trip)).font(.headline)
            Text(facts(trip)).font(.subheadline)
            Label(countText(trip), systemImage: trip.crossings.isEmpty ? "checkmark.circle" : "exclamationmark.triangle.fill")
                .font(.subheadline.bold())
        }
        .padding(.vertical, 4)
    }
}

private struct TripDetail: View {
    let trip: Trip
    @State private var points: [TripPoint] = []
    @State private var focus: Crossing?

    var body: some View {
        GeometryReader { space in
            VStack(spacing: 0) {
                TripMap(trip: trip, points: points, focus: focus).frame(height: space.size.height * 0.5)
                List {
                    Section {
                        Text(title(trip)).font(.headline)
                        Text(facts(trip))
                    } footer: {
                        Text("Blue is within the limit. Orange is above it but within your extra speed. Red is above that too.")
                    }
                    Section(countText(trip)) {
                        ForEach(trip.crossings) { crossing in
                            Button { focus = crossing } label: { row(crossing) }
                        }
                    }
                }
            }
        }
        .navigationTitle(trip.start.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { points = TripStore.shared.points(trip.id) }
    }

    private func row(_ crossing: Crossing) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(crossing.alerted ? .red : .orange)
                .accessibilityLabel(crossing.alerted ? "Above your extra speed" : "Within your extra speed")
            VStack(alignment: .leading, spacing: 4) {
                Text("\(crossing.top) km/h in a \(crossing.limit) zone").font(.headline).foregroundColor(.primary)
                Text("\(crossing.road ?? "Unnamed road"), \(crossing.start.formatted(date: .omitted, time: .shortened)), for \(lengthText(crossing.seconds))")
                    .font(.subheadline).foregroundColor(.secondary)
            }
        }
    }
}

/// The trip as a line, with a marker at every place where the car went above the limit.
private struct TripMap: UIViewRepresentable {
    let trip: Trip
    let points: [TripPoint]
    let focus: Crossing?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.draw(trip, points, on: map)
        context.coordinator.show(focus, on: map)
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        private var drawn = 0
        private var shown: UUID?
        private var markers: [UUID: MKPointAnnotation] = [:]
        private static let start = "Start", end = "End"

        func draw(_ trip: Trip, _ points: [TripPoint], on map: MKMapView) {
            guard points.count > 1, points.count != drawn else { return }
            drawn = points.count
            map.removeOverlays(map.overlays)
            map.removeAnnotations(map.annotations)
            let path = points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            var from = 0
            for i in 1..<points.count where i == points.count - 1 || points[i].level != points[from].level {
                let part = Array(path[from...i])
                let line = MKPolyline(coordinates: part, count: part.count)
                line.title = "\(points[from].level)"
                map.addOverlay(line)
                from = i
            }
            mark(Self.start, nil, path[0], on: map)
            mark(Self.end, nil, path[path.count - 1], on: map)
            for crossing in trip.crossings {
                markers[crossing.id] = mark("\(crossing.top) in a \(crossing.limit) zone", crossing.alerted ? "2" : "1",
                                            CLLocationCoordinate2D(latitude: crossing.lat, longitude: crossing.lon), on: map)
            }
            let area = map.overlays.reduce(MKMapRect.null) { $0.union($1.boundingMapRect) }
            map.setVisibleMapRect(area, edgePadding: UIEdgeInsets(top: 50, left: 40, bottom: 40, right: 40), animated: false)
        }

        @discardableResult
        private func mark(_ title: String, _ level: String?, _ at: CLLocationCoordinate2D, on map: MKMapView) -> MKPointAnnotation {
            let marker = MKPointAnnotation()
            marker.coordinate = at
            marker.title = title
            marker.subtitle = level
            map.addAnnotation(marker)
            return marker
        }

        func show(_ focus: Crossing?, on map: MKMapView) {
            guard let focus, focus.id != shown, let marker = markers[focus.id] else { return }
            shown = focus.id
            map.setRegion(MKCoordinateRegion(center: marker.coordinate, latitudinalMeters: 1_000, longitudinalMeters: 1_000), animated: true)
            map.selectAnnotation(marker, animated: true)
        }

        private func color(_ level: String?) -> UIColor {
            level == "2" ? .systemRed : level == "1" ? .systemOrange : .systemBlue
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let marker = annotation as? MKPointAnnotation else { return nil }
            let view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: nil)
            view.markerTintColor = color(marker.subtitle)
            let isEnd = marker.title == Self.start || marker.title == Self.end
            view.glyphImage = UIImage(systemName: isEnd ? (marker.title == Self.start ? "car.fill" : "flag.fill") : "exclamationmark")
            // The level is not for reading.
            view.subtitleVisibility = .hidden
            return view
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            let r = MKPolylineRenderer(overlay: overlay)
            r.strokeColor = color((overlay as? MKPolyline)?.title)
            r.lineWidth = 6
            return r
        }
    }
}
