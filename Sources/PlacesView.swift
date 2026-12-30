import MapKit
import SwiftUI

/// The saved roads and areas. Use from the main thread only.
final class RuleStore: ObservableObject {
    static let shared = RuleStore()
    private static let key = "rules"

    @Published private(set) var rules: [AlertRule] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(rules) { UserDefaults.standard.set(data, forKey: Self.key) }
        }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([AlertRule].self, from: data) {
            rules = saved
        }
    }

    func add(_ choice: QuickChoice, at place: Place) {
        let now = Date()
        // The new choice replaces a temporary one for the same place.
        let kept = rules.filter { $0.isActive(now) && !($0.until != nil && $0.covers(place, now: now)) }
        rules = kept + [AlertRule.quick(choice, at: place, now: now)]
    }

    func save(_ rule: AlertRule) {
        if let i = rules.firstIndex(where: { $0.id == rule.id }) { rules[i] = rule } else { rules.append(rule) }
    }

    func delete(_ ids: Set<UUID>) { rules.removeAll { ids.contains($0.id) } }

    func removeExpired() {
        let now = Date()
        if rules.contains(where: { !$0.isActive(now) }) { rules.removeAll { !$0.isActive(now) } }
    }
}

struct PlacesView: View {
    @EnvironmentObject private var engine: SpeedEngine
    @ObservedObject private var store = RuleStore.shared
    @State private var editing: AlertRule?

    var body: some View {
        List {
            Section {
                ForEach(store.rules) { rule in
                    Button { editing = rule } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(rule.name).foregroundColor(.primary)
                            Text(summary(rule)).font(.subheadline).foregroundColor(.secondary)
                        }
                    }
                }
                .onDelete { rows in store.delete(Set(rows.map { store.rules[$0].id })) }
            } footer: {
                Text(store.rules.isEmpty
                     ? "Nothing saved yet. Tap + to add an area, or hold an alert and pick a choice."
                     : "Tap to change. Swipe left to delete.")
            }
        }
        .navigationTitle("Saved roads and areas")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { editing = newArea() } label: { Label("Add area", systemImage: "plus") }
        }
        .sheet(item: $editing) { rule in
            NavigationStack { PlaceEditor(rule: rule) }
        }
        .onAppear { store.removeExpired() }
    }

    private func summary(_ rule: AlertRule) -> String {
        var text = rule.ignore ? "Alerts ignored" : "\(rule.extra) km/h over allowed"
        text += rule.isRoad ? ", this road" : ", every road"
        text += " within \(distanceText(rule.radius))"
        if let until = rule.until { text += ", until \(until.formatted(date: .omitted, time: .shortened))" }
        return text
    }

    private func newArea() -> AlertRule {
        var lat = 25.2048, lon = 55.2708
        if let place = engine.place, place != .simulated {
            lat = place.lat
            lon = place.lon
        } else if let here = CLLocationManager().location?.coordinate {
            lat = here.latitude
            lon = here.longitude
        }
        return AlertRule(name: "New area", lat: lat, lon: lon, radius: 5_000, ignore: false)
    }
}

private func distanceText(_ meters: Double) -> String {
    meters < 1_000 ? "\(Int(meters)) m" : String(format: "%.1f km", meters / 1_000)
}

private struct PlaceEditor: View {
    @State var rule: AlertRule
    @Environment(\.dismiss) private var dismiss

    /// The slider moves in powers of ten, so both a street and a city are easy to set.
    private var size: Binding<Double> {
        Binding(get: { log10(rule.radius) },
                set: { rule.radius = max(100, (pow(10, $0) / 100).rounded() * 100) })
    }

    private var isSimulated: Bool { rule.roadName == Place.simulated.roadName }

    var body: some View {
        Form {
            Section("Name") { TextField("Name", text: $rule.name) }
            Section("Alerts here") {
                Picker("Alerts here", selection: $rule.ignore) {
                    Text("Ignore").tag(true)
                    Text("Allow extra speed").tag(false)
                }
                .pickerStyle(.segmented)
                if !rule.ignore {
                    Stepper("Up to \(rule.extra) km/h over the limit", value: $rule.extra, in: 0...60, step: 5)
                }
                if let until = rule.until {
                    Text("Ends at \(until.formatted(date: .omitted, time: .shortened))")
                    Button("Keep always") { rule.until = nil }
                }
            }
            if !isSimulated {
                Section {
                    Text("Within \(distanceText(rule.radius))")
                    Slider(value: size, in: 2...5) { Text("Size") }
                    AreaMap(rule: $rule).frame(height: 320).listRowInsets(EdgeInsets())
                } header: {
                    Text(rule.isRoad ? "Only on \(rule.roadName ?? "this unnamed road")" : "Every road in the circle")
                } footer: {
                    Text("Tap the map to move the circle.")
                }
            }
        }
        .navigationTitle(rule.isRoad ? "Road" : "Area")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    RuleStore.shared.save(rule)
                    dismiss()
                }
            }
        }
    }
}

/// Shows the circle of a rule. Tap to move it.
private struct AreaMap: UIViewRepresentable {
    @Binding var rule: AlertRule

    func makeCoordinator() -> Coordinator { Coordinator(rule: $rule) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        map.addGestureRecognizer(tap)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.rule = $rule
        context.coordinator.draw(on: map)
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var rule: Binding<AlertRule>
        private var circle: MKCircle?

        init(rule: Binding<AlertRule>) { self.rule = rule }

        func draw(on map: MKMapView) {
            let now = rule.wrappedValue
            let center = CLLocationCoordinate2D(latitude: now.lat, longitude: now.lon)
            let resized = circle?.radius != now.radius
            if let circle {
                if !resized && circle.coordinate.latitude == now.lat && circle.coordinate.longitude == now.lon { return }
                map.removeOverlay(circle)
            }
            let new = MKCircle(center: center, radius: now.radius)
            circle = new
            map.addOverlay(new)
            if resized {
                map.setRegion(MKCoordinateRegion(center: center, latitudinalMeters: now.radius * 2.5,
                                                 longitudinalMeters: now.radius * 2.5), animated: false)
            }
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let map = gesture.view as? MKMapView else { return }
            let at = map.convert(gesture.location(in: map), toCoordinateFrom: map)
            rule.wrappedValue.lat = at.latitude
            rule.wrappedValue.lon = at.longitude
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            let r = MKCircleRenderer(overlay: overlay)
            r.strokeColor = .systemOrange
            r.fillColor = UIColor.systemOrange.withAlphaComponent(0.2)
            r.lineWidth = 3
            return r
        }
    }
}
