import MapKit
import SwiftUI

/// Tap a street to see its limit, and to correct it. Uses the same map data and road search as driving.
struct StreetMapView: View {
    @State private var found: ReportedRoad?
    @State private var reporting: ReportedRoad?

    var body: some View {
        TapMap { found = $0 }
            .ignoresSafeArea(edges: .bottom)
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

    func updateUIView(_ map: MKMapView, context: Context) { context.coordinator.onFound = onFound }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var onFound: ((ReportedRoad?) -> Void)?
        private var pin: MKPointAnnotation?
        private var line: MKPolyline?
        private var retry: Task<Void, Never>?

        func stop() { retry?.cancel() }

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
