import MapKit
import SwiftUI

/// Tap a street to see its limit, and to correct it. Uses the same map data and road search as driving.
struct StreetMapView: View {
    @State private var found: ReportedRoad?
    @State private var reporting: ReportedRoad?
    @State private var radarNote = "Loading radars"

    var body: some View {
        TapMap(onFound: { found = $0 }, onRadars: { radarNote = $0 })
            .ignoresSafeArea(edges: .bottom)
            .safeAreaInset(edge: .top, spacing: 0) {
                Text(radarNote)
                    .font(.subheadline)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(Color(.systemBackground))
            }
            .safeAreaInset(edge: .bottom) {
                if let found {
                    Button("Report a different limit") { reporting = found }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .padding()
                }
            }
            .sheet(item: $reporting) { place in
                NavigationStack { LimitReportView(place: place) }
            }
            .navigationTitle("Tap a street")
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TapMap: UIViewRepresentable {
    /// Gets the road that was tapped, or nil when the search starts again.
    let onFound: (ReportedRoad?) -> Void
    /// Gets a line about the radars on the map.
    let onRadars: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        let here = CLLocationManager().location?.coordinate ?? CLLocationCoordinate2D(latitude: 25.2048, longitude: 55.2708)
        map.setRegion(MKCoordinateRegion(center: here, latitudinalMeters: 1200, longitudinalMeters: 1200), animated: false)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        map.addGestureRecognizer(tap)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.onFound = onFound
        context.coordinator.onRadars = onRadars
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var onFound: ((ReportedRoad?) -> Void)?
        var onRadars: ((String) -> Void)?
        private var pin: MKPointAnnotation?
        private var radarPins: [RadarPin] = []
        private var radarKey: RadarSquare.Key?
        private var radarWait: Task<Void, Never>?
        private var line: MKPolyline?
        private var retry: Task<Void, Never>?

        func stop() {
            retry?.cancel()
            radarWait?.cancel()
        }

        func mapView(_ map: MKMapView, regionDidChangeAnimated animated: Bool) { showRadars(on: map) }

        /// Shows the radars in the 50 km square around the middle of the map.
        private func showRadars(on map: MKMapView) {
            let middle = map.centerCoordinate
            let key = RadarSquare.key(lat: middle.latitude, lon: middle.longitude)
            radarWait?.cancel()
            guard key != radarKey else { return }
            radarWait = Task { @MainActor [weak self, weak map] in
                // The map reports its first move while the screen is still being drawn. This also skips squares passed on the way.
                try? await Task.sleep(nanoseconds: 300_000_000)
                while !Task.isCancelled {
                    guard let self, let map else { return }
                    switch RadarStore.shared.around(lat: middle.latitude, lon: middle.longitude) {
                    case .ready(let radars):
                        self.radarKey = key
                        map.removeAnnotations(self.radarPins)
                        self.radarPins = radars.map { RadarPin($0) }
                        map.addAnnotations(self.radarPins)
                        self.onRadars?(radars.isEmpty ? "The map has no radars in this area" : "\(radars.count) known radars in this area")
                        return
                    case .failed: self.onRadars?("Radars could not be loaded. Trying again")
                    case .loading: self.onRadars?("Loading radars")
                    }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let map = gesture.view as? MKMapView else { return }
            let at = map.convert(gesture.location(in: map), toCoordinateFrom: map)
            retry?.cancel()
            onFound?(nil)
            if let line { map.removeOverlay(line) }
            line = nil
            if map.region.span.latitudeDelta > 0.08 {
                show("Zoom in", "Get closer, then tap the street", at, on: map)
                return
            }
            show("Checking", "Loading map data", at, on: map)
            look(at, on: map, until: Date().addingTimeInterval(45))
        }

        private func look(_ at: CLLocationCoordinate2D, on map: MKMapView, until: Date) {
            let store = RoadStore.shared
            guard let roads = store.square(lat: at.latitude, lon: at.longitude) else {
                if let error = store.error {
                    show("No map data", error, at, on: map)
                } else if Date() > until {
                    show("No map data", "The map server did not answer. Try again", at, on: map)
                } else {
                    retry = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        if !Task.isCancelled { self?.look(at, on: map, until: until) }
                    }
                }
                return
            }
            guard let road = RoadMatcher().nearest(roads, lat: at.latitude, lon: at.longitude, heading: nil, accuracy: 20) else {
                show("No road here", "Tap closer to a street", at, on: map)
                return
            }
            let path = road.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            let newLine = MKPolyline(coordinates: path, count: path.count)
            map.addOverlay(newLine)
            line = newLine
            let own = LimitStore.shared.find(road, lat: at.latitude, lon: at.longitude)
            let limit = own?.limit ?? road.limit
            show(limit > 0 ? "\(limit) km/h" : "Limit unknown", own == nil ? road.name : "\(road.name) (your limit)", at, on: map)
            onFound?(ReportedRoad(road: road, lat: at.latitude, lon: at.longitude))
        }

        private func show(_ title: String, _ text: String, _ at: CLLocationCoordinate2D, on map: MKMapView) {
            if let pin { map.removeAnnotation(pin) }
            let new = MKPointAnnotation()
            new.coordinate = at
            new.title = title
            new.subtitle = text
            pin = new
            map.addAnnotation(new)
            map.selectAnnotation(new, animated: false)
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is RadarPin || annotation is MKClusterAnnotation {
                let view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: nil)
                view.markerTintColor = .systemPurple
                if annotation is RadarPin {
                    view.glyphImage = UIImage(systemName: "camera.fill")
                    view.clusteringIdentifier = "radar"
                }
                view.titleVisibility = .hidden
                view.subtitleVisibility = .hidden
                // A tap looks up the street under it instead.
                view.isEnabled = false
                return view
            }
            guard annotation is MKPointAnnotation else { return nil }
            let view = MKPinAnnotationView(annotation: annotation, reuseIdentifier: nil)
            view.canShowCallout = true
            let text = UILabel()
            text.numberOfLines = 0
            text.font = .preferredFont(forTextStyle: .subheadline)
            text.text = annotation.subtitle ?? nil
            view.detailCalloutAccessoryView = text
            return view
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            let r = MKPolylineRenderer(overlay: overlay)
            r.strokeColor = .systemRed
            r.lineWidth = 6
            return r
        }
    }
}

private final class RadarPin: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String? = "Radar"

    init(_ radar: Radar) { coordinate = CLLocationCoordinate2D(latitude: radar.lat, longitude: radar.lon) }
}
