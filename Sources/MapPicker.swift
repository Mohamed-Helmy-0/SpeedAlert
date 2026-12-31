import MapKit
import SwiftUI

/// Tap roads, areas or whole emirates on the map to select them, and tap again to deselect.
/// Nothing changes until Save.
struct MapPicker: View {
    enum Kind: String, CaseIterable, Identifiable {
        case road = "Road", area = "Area", city = "City"
        var id: String { rawValue }
    }

    let start: Point

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = RuleStore.shared
    @State private var kind = Kind.road
    @State private var ignore = true
    @State private var extra = QuickChoice.extra
    @State private var roadRadius = 5_000.0
    @State private var areaRadius = 1_000.0
    @State private var added: [AlertRule] = []
    @State private var removed: Set<UUID> = []
    @State private var message = ""
    @State private var lookup: Task<Void, Never>?

    /// The saved places with the changes made here. The simulated car's place is left out.
    private var shown: [AlertRule] {
        let now = Date()
        return store.rules.filter {
            !removed.contains($0.id) && $0.isActive(now) && $0.roadName != Place.simulated.roadName
        } + added
    }

    private var radius: Double { kind == .road ? roadRadius : areaRadius }

    /// The slider moves in powers of ten, so both a street and a city are easy to set.
    private var size: Binding<Double> {
        Binding(get: { log10(radius) }, set: { value in
            let meters = max(100, (pow(10, value) / 100).rounded() * 100)
            if kind == .road { roadRadius = meters } else { areaRadius = meters }
        })
    }

    private var hint: String {
        switch kind {
        case .road: return "Zoom in and tap a road to select it. Tap it again to deselect."
        case .area: return "Tap to add a circle. Tap inside a circle to remove it."
        case .city: return "Tap an emirate to select all of it. Tap it again to deselect."
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Picker("Select", selection: $kind) {
                    ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Alerts there", selection: $ignore) {
                    Text("Ignore alerts").tag(true)
                    Text("Allow extra speed").tag(false)
                }
                .pickerStyle(.segmented)
                if kind == .city {
                    if !ignore {
                        Text("Uses the emirate's own speed buffer.").font(.subheadline).foregroundColor(.secondary)
                    }
                } else {
                    if !ignore {
                        Stepper("Up to \(extra) km/h over the limit", value: $extra, in: 5...60, step: 5)
                    }
                    HStack {
                        Text("Within \(distanceText(radius))").font(.subheadline).monospacedDigit()
                        Slider(value: size, in: 2...5) { Text("Size") }
                    }
                }
            }
            .padding()
            RulesMap(rules: shown, start: start) { at, span in tapped(at, span: span) }
            Text(message.isEmpty ? hint : message)
                .font(.subheadline).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal)
        }
        .navigationTitle("Choose on the map")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    store.change(adding: added, removing: removed)
                    dismiss()
                }
                .disabled(added.isEmpty && removed.isEmpty)
            }
        }
        .onChange(of: kind) { _ in
            lookup?.cancel()
            message = ""
        }
        .onDisappear { lookup?.cancel() }
    }

    private func tapped(_ at: CLLocationCoordinate2D, span: Double) {
        lookup?.cancel()
        switch kind {
        case .road:
            if span > 0.03 { message = "Zoom in closer, then tap the road" } else { findRoad(at) }
        case .area:
            let here = Place(lat: at.latitude, lon: at.longitude, roadName: nil, roadID: nil)
            let now = Date()
            let circles = shown.filter { !$0.isRoad && $0.emirate == nil }
            if let old = circles.filter({ $0.covers(here, now: now) }).min(by: { $0.radius < $1.radius }) {
                deselect(old)
            } else {
                select(AlertRule(name: "Map area \(circles.count + 1)", lat: here.lat, lon: here.lon,
                                 radius: areaRadius, ignore: ignore, extra: extra))
            }
        case .city:
            guard let emirate = Emirate.all.first(where: { $0.contains(lat: at.latitude, lon: at.longitude) }) else {
                message = "Tap inside one of the emirates"
                return
            }
            if let old = shown.first(where: { $0.emirate == emirate.id }) {
                deselect(old)
            } else {
                var rule = emirate.rule
                rule.ignore = ignore
                select(rule)
            }
        }
    }

    private func findRoad(_ at: CLLocationCoordinate2D) {
        message = "Loading map data"
        let until = Date().addingTimeInterval(45)
        lookup = Task { @MainActor in
            while !Task.isCancelled {
                if let roads = RoadStore.shared.square(lat: at.latitude, lon: at.longitude) {
                    toggleRoad(roads, at)
                    return
                }
                if let error = RoadStore.shared.error {
                    message = error
                    return
                }
                if Date() > until {
                    message = "The map server did not answer. Try again"
                    return
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
    }

    private func toggleRoad(_ roads: [Road], _ at: CLLocationCoordinate2D) {
        guard let road = RoadMatcher().nearest(roads, lat: at.latitude, lon: at.longitude, heading: nil, accuracy: 20) else {
            message = "No road here. Tap closer to a road"
            return
        }
        let place = Place(lat: at.latitude, lon: at.longitude, road: road)
        let now = Date()
        if let old = shown.first(where: { $0.isRoad && $0.covers(place, now: now) }) {
            deselect(old)
            return
        }
        var rule = AlertRule.quick(.ignoreRoad, at: place, now: now)
        rule.ignore = ignore
        rule.extra = extra
        rule.radius = roadRadius
        rule.lines = RoadStore.shared.pieces(of: place, within: roadRadius)
        select(rule)
    }

    private func select(_ rule: AlertRule) {
        added.append(rule)
        let allowed = rule.allowedExtra(Date())
        message = "\(rule.name): " + (rule.ignore ? "alerts ignored" : allowed > 0 ? "\(allowed) km/h over allowed" : "no extra speed")
    }

    private func deselect(_ rule: AlertRule) {
        if added.contains(where: { $0.id == rule.id }) {
            added.removeAll { $0.id == rule.id }
        } else {
            removed.insert(rule.id)
        }
        message = "\(rule.name): deselected"
    }
}
