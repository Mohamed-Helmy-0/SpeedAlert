import SwiftUI

@main
struct SpeedAlertApp: App {
    @StateObject private var engine = SpeedEngine()

    var body: some Scene {
        WindowGroup {
            TabView {
                DriveView()
                    .tabItem { Label("Drive", systemImage: "speedometer") }
                NavigationStack { PlacesView() }
                    .tabItem { Label("Places", systemImage: "mappin.and.ellipse") }
                NavigationStack { TripsView() }
                    .tabItem { Label("Trips", systemImage: "clock.arrow.circlepath") }
                NavigationStack { SettingsView() }
                    .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
            }
            .environmentObject(engine)
        }
    }
}
