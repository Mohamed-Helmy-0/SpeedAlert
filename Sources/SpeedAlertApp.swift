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
    @AppStorage(Keys.simulate) private var simulate = true
    @AppStorage(Keys.auto) private var auto = true
    @AppStorage(Keys.speed) private var simSpeed = 60.0
    @AppStorage(Keys.limit) private var simLimit = 80.0
    @AppStorage(Keys.margin) private var margin = 0.0
    @AppStorage(Keys.ignoreSilent) private var ignoreSilent = true

    private var color: Color {
        if engine.speed < 0 || engine.limit <= 0 { return .secondary }
        return engine.isOver ? .red : .green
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
                if let problem = engine.problem {
                    Text(problem).foregroundColor(.orange)
                }
            }
            Section("Speed source") {
                Picker("Speed source", selection: $simulate) {
                    Text("Simulated car").tag(true)
                    Text("Real GPS").tag(false)
                }
                .pickerStyle(.segmented)
                if simulate {
                    Toggle("Auto-drive around the limit", isOn: $auto)
                    if !auto {
                        Text("Car speed: \(Int(simSpeed)) km/h")
                        Slider(value: $simSpeed, in: 0...180, step: 1) { Text("Car speed") }
                    }
                    Text("Road limit: \(Int(simLimit)) km/h")
                    Slider(value: $simLimit, in: 20...160, step: 10) { Text("Road limit") }
                }
            }
            Section {
                Toggle("Buzzer ignores silent mode", isOn: $ignoreSilent)
            } footer: {
                Text(ignoreSilent ? "Sounds even in silent mode, at the media volume. Keep the volume up."
                                  : "Silent mode and Focus can mute the alert. Uses the ringtone and alerts volume.")
            }
            Section {
                Text("Alert when over by more than \(Int(margin)) km/h")
                Slider(value: $margin, in: 0...20, step: 1) { Text("Margin") }
                NavigationLink("Test map: tap a street") { StreetMapView() }
            } footer: {
                Text("Limits can be missing or out of date. Always follow the road signs. Speed limit data © OpenStreetMap contributors.")
            }
        }
        .navigationTitle("Speed Alert")
        .navigationBarTitleDisplayMode(.inline)
    }
}
