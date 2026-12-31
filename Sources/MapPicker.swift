import MapKit
import SwiftUI

/// Tap roads, areas or cities on the map to select them, and tap again to deselect.
/// Nothing changes until Save.
struct MapPicker: View {
    enum Kind: String, CaseIterable, Identifiable {
        case road = "Road", area = "Area", city = "City"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .road: return "road.lanes"
            case .area: return "circle.dashed"
            case .city: return "building.2"
            }
        }
    }

    /// The changes made here. Whole copies are kept for undo and redo.
    private struct Edits: Equatable {
        var added: [AlertRule] = []
        var removed: Set<UUID> = []
    }

    private let start: Point
    private let startMeters: Double

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = RuleStore.shared
    @State private var kind: Kind
    @State private var ignore = true
    @State private var extra = QuickChoice.extra
    @State private var roadRadius = 5_000.0
    @State private var areaRadius = 1_000.0
    @State private var edits = Edits()
    @State private var undoSteps: [Edits] = []
    @State private var redoSteps: [Edits] = []
    @State private var choices: [Border.Choice] = []
    @State private var choosing = false
    @State private var message = ""
    @State private var lookup: Task<Void, Never>?

    init(start: Point, kind: Kind) {
        self.start = start
        startMeters = kind == .city ? 60_000 : 1_500
        _kind = State(initialValue: kind)
    }

    /// The saved places with the changes made here. The simulated car's place is left out.
    private var shown: [AlertRule] {
        let now = Date()
        return store.rules.filter {
            !edits.removed.contains($0.id) && $0.isActive(now) && $0.roadName != Place.simulated.roadName
        } + edits.added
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
        case .city: return "Tap a city anywhere in the world to select it. Tap it again to deselect."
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
                if !ignore {
                    Stepper("Up to \(extra) km/h over the limit", value: $extra, in: 5...60, step: 5)
                }
                if kind == .city {
                    if !ignore {
                        Text("In the UAE each emirate's own speed buffer is used instead.")
                            .font(.subheadline).foregroundColor(.secondary)
                    }
                } else {
                    HStack {
                        Text("Within \(distanceText(radius))").font(.subheadline).monospacedDigit()
                        Slider(value: size, in: 2...5) { Text("Size") }
                    }
                }
            }
            .padding()
            RulesMap(rules: shown, start: start, startMeters: startMeters) { at, span in tapped(at, span: span) }
                .overlay(alignment: .bottomTrailing) {
                    UndoButtons(canUndo: !undoSteps.isEmpty, canRedo: !redoSteps.isEmpty, undo: undo, redo: redo)
                }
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
                    store.change(adding: edits.added, removing: edits.removed)
                    dismiss()
                }
                .disabled(edits == Edits())
            }
        }
        .confirmationDialog("Which one?", isPresented: $choosing, titleVisibility: .visible) {
            ForEach(choices) { city in
                Button(city.title) { addCity(city) }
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
            let circles = shown.filter { !$0.isRoad && !$0.hasBorder }
            if let old = circles.filter({ $0.covers(here, now: now) }).min(by: { $0.radius < $1.radius }) {
                deselect(old)
            } else {
                select(AlertRule(name: "Map area \(circles.count + 1)", lat: here.lat, lon: here.lon,
                                 radius: areaRadius, ignore: ignore, extra: extra))
            }
        case .city:
            let here = Place(lat: at.latitude, lon: at.longitude, roadName: nil, roadID: nil)
            let now = Date()
            if let old = shown.first(where: { $0.hasBorder && $0.covers(here, now: now) }) {
                deselect(old)
            } else if let emirate = Emirate.all.first(where: { $0.contains(lat: at.latitude, lon: at.longitude) }) {
                var rule = emirate.rule
                rule.ignore = ignore
                select(rule)
            } else {
                findCities(at)
            }
        }
    }

    private func findCities(_ at: CLLocationCoordinate2D) {
        message = "Looking for cities here"
        lookup = Task { @MainActor in
            do {
                let data = try await RoadStore.shared.ask(Border.choicesQuery(lat: at.latitude, lon: at.longitude))
                let found = try Border.parseChoices(data)
                if Task.isCancelled { return }
                message = found.isEmpty ? "The map has no city border here. Use Area instead" : ""
                choices = found
                choosing = !found.isEmpty
            } catch {
                if !Task.isCancelled { message = "Could not load cities: \(error.localizedDescription)" }
            }
        }
    }

    private func addCity(_ city: Border.Choice) {
        message = "Loading the border of \(city.name)"
        lookup?.cancel()
        lookup = Task { @MainActor in
            do {
                let outlines = try Border.parseOutlines(await RoadStore.shared.ask(Border.outlinesQuery(city.id)))
                if Task.isCancelled { return }
                let points = outlines.joined()
                let lats = points.map(\.lat), lons = points.map(\.lon)
                var rule = AlertRule(name: city.name,
                                     lat: ((lats.min() ?? 0) + (lats.max() ?? 0)) / 2,
                                     lon: ((lons.min() ?? 0) + (lons.max() ?? 0)) / 2,
                                     radius: 100_000, ignore: ignore, extra: extra)
                rule.border = outlines
                select(rule)
            } catch {
                if !Task.isCancelled { message = "Could not load the border: \(error.localizedDescription)" }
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
        change { $0.added.append(rule) }
        let allowed = rule.allowedExtra(Date())
        message = "\(rule.name): " + (rule.ignore ? "alerts ignored" : allowed > 0 ? "\(allowed) km/h over allowed" : "no extra speed")
    }

    private func deselect(_ rule: AlertRule) {
        change { edits in
            if edits.added.contains(where: { $0.id == rule.id }) {
                edits.added.removeAll { $0.id == rule.id }
            } else {
                edits.removed.insert(rule.id)
            }
        }
        message = "\(rule.name): deselected"
    }

    private func change(_ body: (inout Edits) -> Void) {
        undoSteps.append(edits)
        redoSteps = []
        body(&edits)
    }

    private func undo() {
        guard let last = undoSteps.popLast() else { return }
        lookup?.cancel()
        redoSteps.append(edits)
        edits = last
        message = "Undone"
    }

    private func redo() {
        guard let next = redoSteps.popLast() else { return }
        lookup?.cancel()
        undoSteps.append(edits)
        edits = next
        message = "Redone"
    }
}
