import SwiftUI

@main
struct SpeedAlertApp: App {
    @StateObject private var engine = SpeedEngine()

    var body: some Scene {
        WindowGroup {
            TabView {
                DriveView().modifier(AboveTabBar())
                    .tabItem { Label("Drive", systemImage: "speedometer") }
                NavigationStack { PlacesView() }.modifier(AboveTabBar())
                    .tabItem { Label("Places", systemImage: "mappin.and.ellipse") }
                NavigationStack { TripsView() }.modifier(AboveTabBar())
                    .tabItem { Label("Trips", systemImage: "clock.arrow.circlepath") }
                NavigationStack { SettingsView() }.modifier(AboveTabBar())
                    .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
            }
            .environmentObject(engine)
        }
    }
}

/// Ends the screen above the tab bar. Otherwise iOS 26 lets it show through behind the tabs.
private struct AboveTabBar: ViewModifier {
    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            Divider()
        }
        .background(Color(.systemBackground).ignoresSafeArea())
    }
}
