import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var engine: SpeedEngine
    @AppStorage(Keys.simulate) private var simulate = false
    @AppStorage(Keys.auto) private var auto = true
    @AppStorage(Keys.speed) private var simSpeed = 60.0
    @AppStorage(Keys.limit) private var simLimit = 80.0
    @AppStorage(Keys.margin) private var margin = 0.0
    @AppStorage(Keys.ignoreSilent) private var ignoreSilent = true
    @AppStorage(Keys.minSpeed) private var minSpeed = 0.0
    @AppStorage(Keys.skipLinks) private var skipLinks = false
    @AppStorage(Keys.onlyRadars) private var onlyRadars = false
    @AppStorage(Keys.tone) private var tone = Tone.buzzer.rawValue

    var body: some View {
        Form {
            whenToAlert
            whereToAlert
            limits
            sound
            testing
        }
        .navigationTitle("Settings")
        .onChange(of: tone) { engine.preview(Tone(rawValue: $0) ?? .buzzer) }
    }

    private var whenToAlert: some View {
        Section {
            Picker("Start alerting from", selection: $minSpeed) {
                Text("Any speed").tag(0.0)
                ForEach(1..<33) { step in Text("\(step * 5) km/h").tag(Double(step * 5)) }
            }
            Picker("Extra speed before alert", selection: $margin) {
                ForEach(0..<21) { extra in Text("\(extra) km/h").tag(Double(extra)) }
            }
        } header: {
            Text("When to alert")
        } footer: {
            Text("Below the start speed there is no alert, even above the limit. A saved place can allow its own extra speed.")
        }
    }

    private var whereToAlert: some View {
        Section {
            Toggle("Ignore ramps and link roads", isOn: $skipLinks)
            Toggle("Alert only on roads with radars", isOn: $onlyRadars)
        } header: {
            Text("Where to alert")
        } footer: {
            Text(onlyRadars
                 ? "You get no alert on a road without a known radar within 5 km. New, mobile and unmapped radars are not known, so you can still be fined there. Where no radars can be loaded, alerts stay on."
                 : "Ramps and link roads are the short, often curved roads from one main road to another.")
        }
    }

    private var limits: some View {
        Section {
            NavigationLink("Street limits and radars") { StreetMapView() }
            NavigationLink("My speed limits") { LimitListView() }
        } header: {
            Text("Speed limits")
        } footer: {
            Text("Correct a limit that is wrong on the map. Your own limits are used at once.")
        }
    }

    private var sound: some View {
        Section {
            Picker("Alert tone", selection: $tone) {
                ForEach(Tone.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Button("Play the tone") { engine.preview(Tone(rawValue: tone) ?? .buzzer) }
            Toggle("Sound in silent mode", isOn: $ignoreSilent)
        } header: {
            Text("Sound")
        } footer: {
            Text(ignoreSilent ? "Sounds even in silent mode, at the media volume. Keep the volume up."
                              : "Silent mode and Focus can mute the alert. Uses the ringtone and alerts volume.")
        }
    }

    private var testing: some View {
        Section {
            Toggle("Simulated car", isOn: $simulate)
            if simulate {
                Text("Real GPS is not used. You get no real speed alerts until you turn this off.").bold()
                Toggle("Auto-drive around the limit", isOn: $auto)
                if !auto {
                    Text("Car speed: \(Int(simSpeed)) km/h")
                    Slider(value: $simSpeed, in: 0...180, step: 1) { Text("Car speed") }
                }
                Text("Road limit: \(Int(simLimit)) km/h")
                Slider(value: $simLimit, in: 20...160, step: 10) { Text("Road limit") }
            }
        } header: {
            Text("Testing")
        } footer: {
            Text("Limits can be missing or out of date. Always follow the road signs. Map data © OpenStreetMap contributors.")
        }
    }
}
