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

    /// Applies all the changes made on the map at once.
    func change(adding new: [AlertRule], removing ids: Set<UUID>) {
        rules = rules.filter { !ids.contains($0.id) } + new
    }

    func removeExpired() {
        let now = Date()
        if rules.contains(where: { !$0.isActive(now) }) { rules.removeAll { !$0.isActive(now) } }
    }
}

struct PlacesView: View {
    @EnvironmentObject private var engine: SpeedEngine
    @ObservedObject private var store = RuleStore.shared
    @State private var editing: AlertRule?
    @State private var picking = false

    var body: some View {
        List {
            Section {
                Button { picking = true } label: { Label("Choose on the map", systemImage: "map") }
            } footer: {
                Text("Tap roads, areas or cities to select or deselect them.")
            }
            if !mapped.isEmpty {
                Section {
                    RulesMap(rules: mapped).frame(height: 280).listRowInsets(EdgeInsets())
                    NavigationLink("Open the big map") {
                        RulesMap(rules: mapped)
                            .ignoresSafeArea(edges: .bottom)
                            .navigationTitle("Saved places")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                } footer: {
                    Text("Orange allows extra speed. Grey ignores alerts. Pins show where the limit changes. Borders © OpenStreetMap contributors.")
                }
            }
            let missing = Emirate.all.filter { emirate in !store.rules.contains { $0.emirate == emirate.id } }
            if !missing.isEmpty {
                Section {
                    ForEach(missing, id: \.id) { emirate in
                        Button(addTitle(emirate)) { store.save(emirate.rule) }
                    }
                } footer: {
                    Text("Uses the real border. Extra speed is for roads with a limit up to 120. Abu Dhabi has no speed buffer, and Dubai ends its buffer on 1 March 2027. Rules can change, so check them yourself.")
                }
            }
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
        .fullScreenCover(isPresented: $picking) {
            NavigationStack { MapPicker(start: startPoint()) }
        }
        .onAppear { store.removeExpired() }
    }

    /// The simulated car's place is out at sea, so it is left out.
    private var mapped: [AlertRule] { store.rules.filter { $0.roadName != Place.simulated.roadName } }

    private func addTitle(_ emirate: Emirate) -> String {
        let extra = emirate.rule.allowedExtra(Date())
        return "Add \(emirate.name), " + (extra > 0 ? "\(extra) km/h over" : "no extra speed")
    }

    private func summary(_ rule: AlertRule) -> String {
        let extra = rule.allowedExtra(Date())
        var text = rule.ignore ? "Alerts ignored" : extra > 0 ? "\(extra) km/h over allowed" : "No extra speed"
        if !rule.ignore, extra > 0, let end = rule.emirate.flatMap(Emirate.find)?.extraEnds {
            text += " until \(end.formatted(date: .abbreviated, time: .omitted))"
        }
        if rule.emirate != nil {
            text += ", inside the border"
        } else {
            text += rule.isRoad ? ", this road" : ", every road"
            text += " within \(distanceText(rule.radius))"
        }
        if !rule.ignore, let limit = rule.maxLimit { text += ", limits up to \(limit)" }
        if let until = rule.until { text += ", until \(until.formatted(date: .omitted, time: .shortened))" }
        return text
    }

    private func startPoint() -> Point {
        var lat = 25.2048, lon = 55.2708
        if let place = engine.place, place != .simulated {
            lat = place.lat
            lon = place.lon
        } else if let here = CLLocationManager().location?.coordinate {
            lat = here.latitude
            lon = here.longitude
        }
        return Point(lat: lat, lon: lon)
    }

    private func newArea() -> AlertRule {
        let start = startPoint()
        return AlertRule(name: "New area", lat: start.lat, lon: start.lon, radius: 5_000, ignore: false)
    }
}

func distanceText(_ meters: Double) -> String {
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

    private var hasMaxLimit: Binding<Bool> {
        Binding(get: { rule.maxLimit != nil }, set: { rule.maxLimit = $0 ? 120 : nil })
    }

    private var maxLimit: Binding<Int> {
        Binding(get: { rule.maxLimit ?? 120 }, set: { rule.maxLimit = $0 })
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
                    Toggle("Not on faster roads", isOn: hasMaxLimit)
                    if let end = rule.emirate.flatMap(Emirate.find)?.extraEnds {
                        Text("\(rule.name) ends its speed buffer on \(end.formatted(date: .abbreviated, time: .omitted)). From then no extra speed is used here.")
                            .font(.subheadline).foregroundColor(.orange)
                    }
                    if rule.maxLimit != nil {
                        Stepper("Only where the limit is \(maxLimit.wrappedValue) or less", value: maxLimit, in: 40...160, step: 10)
                    }
                }
                if let until = rule.until {
                    Text("Ends at \(until.formatted(date: .omitted, time: .shortened))")
                    Button("Keep always") { rule.until = nil }
                }
            }
            if rule.emirate != nil {
                Section {
                    RulesMap(rules: [rule]).frame(height: 360).listRowInsets(EdgeInsets())
                } header: {
                    Text("Inside the border")
                } footer: {
                    Text("Pins show where the limit changes. Border © OpenStreetMap contributors.")
                }
            } else if !isSimulated {
                Section {
                    Text("Within \(distanceText(rule.radius))")
                    Slider(value: size, in: 2...5) { Text("Size") }
                    RulesMap(rules: [rule]) { at, _ in
                        rule.lat = at.latitude
                        rule.lon = at.longitude
                    }
                    .frame(height: 320).listRowInsets(EdgeInsets())
                } header: {
                    Text(rule.isRoad ? "Only on \(rule.roadName ?? "this unnamed road")" : "Every road in the circle")
                } footer: {
                    Text("Tap the map to move the circle.")
                }
            }
        }
        .navigationTitle(rule.emirate != nil ? "Emirate" : rule.isRoad ? "Road" : "Area")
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

/// Draws saved places: orange allows extra speed, grey ignores alerts. Pins mark where the limit changes.
struct RulesMap: UIViewRepresentable {
    let rules: [AlertRule]
    /// Opens here and stays where the user moves it. Without it the map fits the saved places.
    var start: Point?
    /// Gets the point, and how many degrees of latitude the map shows.
    var onTap: ((CLLocationCoordinate2D, Double) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        if onTap != nil {
            let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
            // Double tap zooms the map, so it must not select anything.
            let double = UITapGestureRecognizer(target: nil, action: nil)
            double.numberOfTapsRequired = 2
            double.delegate = context.coordinator
            tap.require(toFail: double)
            map.addGestureRecognizer(double)
            map.addGestureRecognizer(tap)
        }
        if let start {
            let center = CLLocationCoordinate2D(latitude: start.lat, longitude: start.lon)
            map.setRegion(MKCoordinateRegion(center: center, latitudinalMeters: 1_500, longitudinalMeters: 1_500), animated: false)
        }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.draw(rules, on: map, fit: start == nil)
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var onTap: ((CLLocationCoordinate2D, Double) -> Void)?
        private var drawn: [AlertRule] = []
        private var pins: [MKPointAnnotation] = []
        private static let ignored = "ignored", road = "road"

        func draw(_ rules: [AlertRule], on map: MKMapView, fit: Bool) {
            guard rules != drawn else { return }
            // Moving a circle must not move the map under the finger.
            let refit = fit && (rules.map(\.id) != drawn.map(\.id) || rules.map(\.radius) != drawn.map(\.radius))
            drawn = rules
            map.removeOverlays(map.overlays)
            map.removeAnnotations(pins)
            pins = []
            var area = MKMapRect.null
            for rule in rules {
                for shape in shapes(rule) {
                    if rule.ignore { (shape as MKShape).title = Self.ignored }
                    map.addOverlay(shape)
                    area = area.union(shape.boundingMapRect)
                }
                if !rule.ignore, let emirate = rule.emirate.flatMap(Emirate.find) {
                    for gate in emirate.gates {
                        let pin = MKPointAnnotation()
                        pin.coordinate = CLLocationCoordinate2D(latitude: gate.point.lat, longitude: gate.point.lon)
                        pin.title = gate.title
                        pin.subtitle = gate.detail
                        pins.append(pin)
                    }
                }
            }
            map.addAnnotations(pins)
            if refit && !area.isNull {
                map.setRegion(MKCoordinateRegion(area.insetBy(dx: -area.width * 0.1, dy: -area.height * 0.1)), animated: false)
            }
        }

        private func shapes(_ rule: AlertRule) -> [MKShape & MKOverlay] {
            if let emirate = rule.emirate.flatMap(Emirate.find) {
                return emirate.outlines.map { outline in
                    let path = outline.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                    return MKPolygon(coordinates: path, count: path.count)
                }
            }
            let circle = MKCircle(center: CLLocationCoordinate2D(latitude: rule.lat, longitude: rule.lon), radius: rule.radius)
            if rule.isRoad { circle.subtitle = Self.road }
            var result: [MKShape & MKOverlay] = [circle]
            for line in rule.lines ?? [] {
                let path = line.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                result.append(MKPolyline(coordinates: path, count: path.count))
            }
            return result
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let map = gesture.view as? MKMapView else { return }
            onTap?(map.convert(gesture.location(in: map), toCoordinateFrom: map), map.region.span.latitudeDelta)
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            let color: UIColor = (overlay as? MKShape)?.title == Self.ignored ? .systemGray : .systemOrange
            if overlay is MKPolyline {
                let line = MKPolylineRenderer(overlay: overlay)
                line.strokeColor = color
                line.lineWidth = 7
                return line
            }
            let r: MKOverlayPathRenderer = overlay is MKPolygon ? MKPolygonRenderer(overlay: overlay) : MKCircleRenderer(overlay: overlay)
            r.strokeColor = color
            if (overlay as? MKShape)?.subtitle == Self.road {
                // A road rule only covers its road, so its circle is just a dashed edge.
                r.lineWidth = 1.5
                r.lineDashPattern = [6, 6]
            } else {
                r.fillColor = color.withAlphaComponent(0.2)
                r.lineWidth = 3
            }
            return r
        }
    }
}
