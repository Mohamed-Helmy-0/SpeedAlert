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

    /// Earlier lists, for undo.
    @Published private(set) var undoSteps: [[AlertRule]] = []

    private func remember() {
        undoSteps = Array((undoSteps + [rules]).suffix(50))
    }

    func undo() {
        guard let last = undoSteps.popLast() else { return }
        rules = last
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([AlertRule].self, from: data) {
            rules = saved
        }
    }

    func add(_ choice: QuickChoice, at place: Place) {
        remember()
        let now = Date()
        // The new choice replaces a temporary one for the same place.
        let kept = rules.filter { $0.isActive(now) && !($0.until != nil && $0.covers(place, now: now)) }
        rules = kept + [AlertRule.quick(choice, at: place, now: now)]
    }

    func save(_ rule: AlertRule) {
        if rules.contains(rule) { return }
        remember()
        if let i = rules.firstIndex(where: { $0.id == rule.id }) { rules[i] = rule } else { rules.append(rule) }
    }

    func delete(_ ids: Set<UUID>) {
        remember()
        rules.removeAll { ids.contains($0.id) }
    }

    /// Applies all the changes made on the map at once.
    func change(adding new: [AlertRule], removing ids: Set<UUID>) {
        remember()
        rules = rules.filter { !ids.contains($0.id) } + new
    }

    func removeExpired() {
        let now = Date()
        if rules.contains(where: { !$0.isActive(now) }) { rules.removeAll { !$0.isActive(now) } }
    }
}

struct PlacesView: View {
    /// What to add, and where the map for it opens.
    private struct Picking: Identifiable {
        let id = UUID()
        let kind: MapPicker.Kind
        let start: Point
    }

    @ObservedObject private var store = RuleStore.shared
    @State private var editing: AlertRule?
    @State private var picking: Picking?
    /// Where the map opens. Set when the screen appears.
    @State private var start: Point?

    var body: some View {
        GeometryReader { space in
            VStack(spacing: 0) {
                map.frame(height: space.size.height * 0.4)
                list
            }
        }
        .navigationTitle("Places")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { rule in
            NavigationStack { PlaceEditor(rule: rule) }
        }
        .fullScreenCover(item: $picking) { picking in
            NavigationStack { MapPicker(start: picking.start, kind: picking.kind) }
        }
        .toolbar {
            if !store.undoSteps.isEmpty { Button("Undo") { store.undo() } }
        }
        .onAppear {
            store.removeExpired()
            if start == nil { start = startPoint() }
        }
    }

    @ViewBuilder
    private var map: some View {
        if let start {
            RulesMap(rules: mapped, start: mapped.isEmpty ? start : nil) { at, _ in
                picking = Picking(kind: .road, start: Point(lat: at.latitude, lon: at.longitude))
            }
        } else {
            Color(.secondarySystemBackground)
        }
    }

    private var list: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    ForEach(MapPicker.Kind.allCases) { kind in
                        Button { picking = Picking(kind: kind, start: startPoint()) } label: {
                            VStack(spacing: 4) {
                                Image(systemName: kind.icon).font(.title3)
                                Text(kind.rawValue).font(.subheadline.bold())
                            }
                            .frame(maxWidth: .infinity, minHeight: 60)
                            .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
                        }
                        // Without this a tap anywhere in the row would press every button.
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Add \(kind.rawValue.lowercased()) from the map")
                    }
                }
            } header: {
                Text("Add from the map")
            } footer: {
                Text("Or tap the map above to add a road there.")
            }
            Section {
                ForEach(store.rules) { rule in
                    Button { editing = rule } label: { row(rule) }
                }
                .onDelete { rows in store.delete(Set(rows.map { store.rules[$0].id })) }
            } header: {
                Text("Saved")
            } footer: {
                Text(store.rules.isEmpty
                     ? "Nothing saved yet. Choose Road, Area or City above, or hold an alert and pick a choice."
                     : "Tap to change. Swipe left to delete. On the map, orange allows extra speed and grey ignores alerts. Borders © OpenStreetMap contributors.")
            }
            if !missing.isEmpty {
                Section {
                    DisclosureGroup("Add a UAE emirate") {
                        ForEach(missing, id: \.id) { emirate in
                            Button(addTitle(emirate)) { store.save(emirate.rule) }
                        }
                    }
                } footer: {
                    Text("Extra speed is for roads with a limit up to 120. Abu Dhabi has no speed buffer, and Dubai ends its buffer on 1 March 2027. Rules can change, so check them yourself.")
                }
            }
        }
    }

    private func row(_ rule: AlertRule) -> some View {
        let kind: MapPicker.Kind = rule.hasBorder ? .city : rule.isRoad ? .road : .area
        return HStack(spacing: 12) {
            Image(systemName: kind.icon)
                .foregroundColor(.white)
                .frame(width: 36, height: 36)
                .background(rule.ignore ? Color(red: 0.36, green: 0.38, blue: 0.41) : Color(red: 0.72, green: 0.32, blue: 0),
                            in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(rule.name).font(.headline).foregroundColor(.primary)
                Text(summary(rule)).font(.subheadline).foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var missing: [Emirate] {
        Emirate.all.filter { emirate in !store.rules.contains { $0.emirate == emirate.id } }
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
        if rule.hasBorder {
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
        guard let here = CLLocationManager().location?.coordinate else { return Point(lat: 25.2048, lon: 55.2708) }
        return Point(lat: here.latitude, lon: here.longitude)
    }
}

/// Undo and redo, for the corner of a map.
struct UndoButtons: View {
    let canUndo: Bool
    let canRedo: Bool
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            button("Undo", "arrow.uturn.backward", enabled: canUndo, action: undo)
            button("Redo", "arrow.uturn.forward", enabled: canRedo, action: redo)
        }
        .padding(12)
        .padding(.bottom, 16)
    }

    private func button(_ title: String, _ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3.bold())
                .foregroundColor(enabled ? .primary : .secondary)
                .frame(width: 48, height: 48)
                .background(.regularMaterial, in: Circle())
        }
        .disabled(!enabled)
        .accessibilityLabel(title)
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
                    Toggle("No extra speed on fast roads", isOn: hasMaxLimit)
                    if let end = rule.emirate.flatMap(Emirate.find)?.extraEnds {
                        Text("\(rule.name) ends its speed buffer on \(end.formatted(date: .abbreviated, time: .omitted)). From then no extra speed is used here.")
                            .font(.subheadline).foregroundColor(.orange)
                    }
                    if rule.maxLimit != nil {
                        Stepper("Extra speed only on roads up to \(maxLimit.wrappedValue) km/h", value: maxLimit, in: 40...160, step: 10)
                    }
                }
                if let until = rule.until {
                    Text("Ends at \(until.formatted(date: .omitted, time: .shortened))")
                    Button("Keep always") { rule.until = nil }
                }
            }
            if rule.hasBorder {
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
            if RuleStore.shared.rules.contains(where: { $0.id == rule.id }) {
                Section {
                    Button("Delete", role: .destructive) {
                        RuleStore.shared.delete([rule.id])
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle(rule.hasBorder ? "City" : rule.isRoad ? "Road" : "Area")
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
    var startMeters = 1_500.0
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
            map.setRegion(MKCoordinateRegion(center: center, latitudinalMeters: startMeters, longitudinalMeters: startMeters), animated: false)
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
            if rule.hasBorder {
                return rule.outlines.map { outline in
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
