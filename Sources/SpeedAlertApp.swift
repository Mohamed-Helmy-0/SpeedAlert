import SwiftUI

@main
struct SpeedAlertApp: App {
    @StateObject private var engine = SpeedEngine()

    var body: some Scene {
        WindowGroup {
            NavigationStack { MainView() }
                .environmentObject(engine)
                .preferredColorScheme(.dark)
        }
    }
}

struct MainView: View {
    @EnvironmentObject private var engine: SpeedEngine
    @AppStorage(Keys.simulate) private var simulate = false
    @AppStorage(Keys.auto) private var auto = true
    @AppStorage(Keys.speed) private var simSpeed = 60.0
    @AppStorage(Keys.limit) private var simLimit = 80.0
    @AppStorage(Keys.margin) private var margin = 0.0
    @AppStorage(Keys.ignoreSilent) private var ignoreSilent = true
    @AppStorage(Keys.minSpeed) private var minSpeed = 0.0
    @AppStorage(Keys.tone) private var tone = Tone.buzzer.rawValue
    @State private var choosing = false
    /// The place when the choices opened, so driving on does not change it.
    @State private var chosenPlace: Place?

    private var color: Color {
        if engine.speed < 0 || engine.limit <= 0 || engine.ruling.ignored { return .secondary }
        if engine.isOver { return .red }
        return engine.speed > engine.limit ? .orange : .green
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    Text(engine.headline).font(.title2.bold()).foregroundColor(color)
                    Text(engine.speed < 0 ? "--" : "\(engine.speed)")
                        .font(.system(size: 96, weight: .semibold)).foregroundColor(color)
                    Text(engine.limit > 0 ? "km/h, limit \(engine.limit)" : "km/h").font(.title3)
                    Text(engine.road).font(.subheadline).multilineTextAlignment(.center)
                        .foregroundColor(.secondary).frame(minHeight: 40)
                }
                .frame(maxWidth: .infinity)
                Button(engine.isRunning ? "Stop" : "Start") {
                    if engine.isRunning { engine.stop() } else { engine.start() }
                }
                .font(.title3.bold()).frame(maxWidth: .infinity, minHeight: 44)
                if engine.place != nil && !engine.ruling.ignored {
                    Button("Ignore or allow here") {
                        chosenPlace = engine.place
                        choosing = true
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                if let problem = engine.problem {
                    Text(problem).foregroundColor(.orange)
                }
            }
            Section {
                Text(minSpeed > 0 ? "Alert only from \(Int(minSpeed)) km/h" : "Alert at any speed")
                Slider(value: $minSpeed, in: 0...160, step: 5) { Text("Alert start speed") }
                Text("Alert when over by more than \(Int(margin)) km/h")
                Slider(value: $margin, in: 0...20, step: 1) { Text("Margin") }
                NavigationLink("Saved roads and areas") { PlacesView() }
            } header: {
                Text("When to alert")
            } footer: {
                Text("Below the start speed there is no alert, even above the limit. A saved area can allow its own extra speed.")
            }
            Section {
                Picker("Alert tone", selection: $tone) {
                    ForEach(Tone.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Button("Play the tone") { engine.preview(Tone(rawValue: tone) ?? .buzzer) }
                Toggle("Alert ignores silent mode", isOn: $ignoreSilent)
            } footer: {
                Text(ignoreSilent ? "Sounds even in silent mode, at the media volume. Keep the volume up."
                                  : "Silent mode and Focus can mute the alert. Uses the ringtone and alerts volume.")
            }
            Section {
                Toggle("Simulated car", isOn: $simulate)
                if simulate {
                    Text("Real GPS is not used. You get no real speed alerts until you turn this off.").foregroundColor(.orange)
                    Toggle("Auto-drive around the limit", isOn: $auto)
                    if !auto {
                        Text("Car speed: \(Int(simSpeed)) km/h")
                        Slider(value: $simSpeed, in: 0...180, step: 1) { Text("Car speed") }
                    }
                    Text("Road limit: \(Int(simLimit)) km/h")
                    Slider(value: $simLimit, in: 20...160, step: 10) { Text("Road limit") }
                }
                NavigationLink("Test map: tap a street") { StreetMapView() }
            } header: {
                Text("Testing")
            } footer: {
                Text("Limits can be missing or out of date. Always follow the road signs. Speed limit data © OpenStreetMap contributors.")
            }
        }
        .onChange(of: tone) { engine.preview(Tone(rawValue: $0) ?? .buzzer) }
        .confirmationDialog("Alerts here", isPresented: $choosing, titleVisibility: .visible) {
            ForEach(QuickChoice.allCases.filter { $0 != .allowArea || !engine.ruling.hasAllowance }) { choice in
                Button(choice.title) {
                    if let chosenPlace { engine.apply(choice, at: chosenPlace) }
                }
            }
        }
        .navigationTitle("Speed Alert")
        .navigationBarTitleDisplayMode(.inline)
    }
}
