import SwiftUI

/// The driver's own speed limits. Kept on this phone. Use from the main thread only.
final class LimitStore: ObservableObject {
    static let shared = LimitStore()
    private static let key = "limitReports"

    @Published private(set) var reports: [LimitReport] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(reports) { UserDefaults.standard.set(data, forKey: Self.key) }
        }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([LimitReport].self, from: data) {
            reports = saved
        }
    }

    func find(_ road: Road, lat: Double, lon: Double) -> LimitReport? {
        LimitReport.find(reports, road: road, lat: lat, lon: lon)
    }

    func add(_ report: LimitReport) {
        reports = reports.filter { $0.roadID != report.roadID } + [report]
    }

    func delete(_ ids: Set<UUID>) { reports.removeAll { ids.contains($0.id) } }
}

/// The road to report. Taken once, so driving on does not change it.
struct ReportedRoad: Identifiable {
    let id = UUID()
    let road: Road
    let lat: Double
    let lon: Double
}

struct LimitReportView: View {
    let place: ReportedRoad
    @Environment(\.dismiss) private var dismiss
    @State private var limit: Int
    @State private var radius = 2_000.0

    private let old: LimitReport?

    init(place: ReportedRoad) {
        self.place = place
        old = LimitStore.shared.find(place.road, lat: place.lat, lon: place.lon)
        let known = old?.limit ?? place.road.limit
        // The picker only has whole tens.
        _limit = State(initialValue: known > 0 ? min(max((known + 5) / 10 * 10, 10), 160) : 80)
    }

    private var hasName: Bool { !place.road.name.hasPrefix("Unnamed ") }

    var body: some View {
        Form {
            Section {
                LabeledContent("Road", value: place.road.name)
                LabeledContent("On the map", value: place.road.limit > 0 ? "\(place.road.limit) km/h" : "No limit")
                if let old { LabeledContent("Your limit now", value: "\(old.limit) km/h") }
            }
            Section {
                Picker("Limit on the sign", selection: $limit) {
                    ForEach(1..<17) { Text("\($0 * 10) km/h").tag($0 * 10) }
                }
                if hasName {
                    Picker("Use it for", selection: $radius) {
                        Text("1 km around here").tag(1_000.0)
                        Text("2 km around here").tag(2_000.0)
                        Text("5 km around here").tag(5_000.0)
                    }
                }
            } header: {
                Text("The right limit")
            } footer: {
                Text("Alerts use your limit at once, so enter only what the road sign shows. It is saved on this phone and not sent to anyone yet.")
            }
            if let old {
                Section {
                    Button("Use the map's limit again", role: .destructive) {
                        LimitStore.shared.delete([old.id])
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle("Wrong speed limit")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    LimitStore.shared.add(LimitReport(road: place.road, lat: place.lat, lon: place.lon,
                                                      limit: limit, radius: radius, date: Date()))
                    dismiss()
                }
            }
        }
    }
}

struct LimitListView: View {
    @ObservedObject private var store = LimitStore.shared

    var body: some View {
        List {
            Section {
                ForEach(store.reports) { report in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(report.roadName ?? "Unnamed road").font(.headline)
                        Text("\(report.limit) km/h, map says \(report.mapLimit > 0 ? "\(report.mapLimit) km/h" : "nothing")")
                            .font(.subheadline)
                        Text("Saved \(report.date.formatted(date: .abbreviated, time: .shortened)), not sent")
                            .font(.subheadline).foregroundColor(.secondary)
                    }
                }
                .onDelete { rows in store.delete(Set(rows.map { store.reports[$0].id })) }
            } footer: {
                Text(store.reports.isEmpty
                     ? "Nothing saved yet. When a limit is wrong, tap Wrong limit? under the sign in Drive, or use Street limits and radars in Settings."
                     : "Swipe left to delete and use the map's limit again.")
            }
        }
        .navigationTitle("My speed limits")
        .navigationBarTitleDisplayMode(.inline)
    }
}
