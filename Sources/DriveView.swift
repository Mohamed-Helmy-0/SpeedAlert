import SwiftUI

/// What the driver looks at: the speed, the limit as a road sign, and red all over when too fast.
struct DriveView: View {
    @EnvironmentObject private var engine: SpeedEngine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @AppStorage(Keys.simulate) private var simulate = false
    @AppStorage(Keys.minSpeed) private var minSpeed = 0.0
    @State private var choosing = false
    /// The place when the choices opened, so driving on does not change it.
    @State private var chosenPlace: Place?
    @State private var reporting: ReportedRoad?

    private static let signRed = Color(red: 200 / 255, green: 16 / 255, blue: 46 / 255)

    private var ink: Color { engine.isOver ? .white : .primary }
    private var quietInk: Color { engine.isOver ? .white : Color.primary.opacity(0.75) }

    var body: some View {
        GeometryReader { space in
            if space.size.width > space.size.height {
                HStack(spacing: 32) {
                    VStack(spacing: 8) { speed }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    aboveButtons {
                        VStack(spacing: 12) {
                            header
                            sign(96)
                            status
                        }
                    }
                }
                .padding(.horizontal, 24)
            } else {
                aboveButtons {
                    VStack(spacing: 20) {
                        header
                        Spacer(minLength: 0)
                        speed
                        sign(136)
                        status
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 24)
            }
        }
        .foregroundColor(ink)
        .background((engine.isOver ? Self.signRed : Color(.systemBackground)).ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: engine.isOver)
        .sheet(item: $reporting) { place in
            NavigationStack { LimitReportView(place: place) }
        }
        .confirmationDialog("Alerts here", isPresented: $choosing, titleVisibility: .visible) {
            ForEach(QuickChoice.allCases.filter { $0 != .allowArea || !engine.ruling.hasAllowance }) { choice in
                Button(choice.title) {
                    if let chosenPlace { engine.apply(choice, at: chosenPlace) }
                }
            }
        }
    }

    /// The buttons stay in place. Only what is above them scrolls, when it does not fit.
    private func aboveButtons<Top: View>(@ViewBuilder _ top: () -> Top) -> some View {
        let top = top()
        return VStack(spacing: 0) {
            GeometryReader { space in
                ScrollView {
                    top
                        .padding(.vertical, 16)
                        .frame(maxWidth: .infinity, minHeight: space.size.height)
                }
            }
            buttons.padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(engine.isRunning ? engine.road : "Speed Alert")
                .font(.title.bold()).lineLimit(3)
            if let note = placeNote { Text(note).foregroundColor(quietInk) }
            if simulate {
                Label("Simulated car. You get no real speed alerts until you turn it off in Settings.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.bold())
            }
            if let problem = engine.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.subheadline.bold())
                Button("Open iPhone Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .font(.headline.bold())
                .foregroundColor(ink).frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var speed: some View {
        VStack(spacing: 0) {
            Text(engine.speed < 0 ? "--" : "\(engine.speed)")
                .font(.system(size: 180, weight: .heavy))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.3)
            Text("km/h").font(.title3.bold()).foregroundColor(quietInk)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(engine.speed < 0 ? "Speed unknown" : "Speed \(engine.speed) kilometers per hour")
    }

    private func sign(_ size: CGFloat) -> some View {
        VStack(spacing: 4) {
            SpeedSign(limit: engine.limit, size: size)
            if engine.place?.roadName != nil || engine.place?.roadID != nil, !simulate {
                Button(engine.usesOwnLimit ? "Your limit. Change?" : "Wrong limit?") {
                    if let road = engine.currentRoad, let place = engine.place {
                        reporting = ReportedRoad(road: road, lat: place.lat, lon: place.lon)
                    }
                }
                .font(.subheadline.bold())
                .foregroundColor(ink)
                .frame(minHeight: 44)
            }
        }
    }

    private var status: some View {
        VStack(spacing: 6) {
            Text(engine.headline).font(.largeTitle.bold())
            Text(detail).foregroundColor(quietInk)
        }
        .multilineTextAlignment(.center)
    }

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { buttonPair }
            VStack(spacing: 12) { buttonPair }
        }
    }

    @ViewBuilder
    private var buttonPair: some View {
        if engine.place != nil && !engine.ruling.ignored {
            Button("Ignore or allow") {
                chosenPlace = engine.place
                choosing = true
            }
            .buttonStyle(BigButton(fill: engine.isOver ? .white : Color(.secondarySystemFill),
                                   text: engine.isOver ? .black : .primary))
        }
        Button(engine.isRunning ? "Stop" : "Start") {
            if engine.isRunning { engine.stop() } else { engine.start() }
        }
        .buttonStyle(BigButton(fill: Color(.label), text: Color(.systemBackground)))
    }

    private var placeNote: String? {
        guard engine.isRunning, engine.place != nil, engine.ruling.hasAllowance, !engine.ruling.ignored else { return nil }
        return "\(engine.ruling.margin) km/h over allowed here"
    }

    private var detail: String {
        if !engine.isRunning { return "Tap Start before you drive" }
        if engine.isOver { return "\(engine.speed - engine.limit) km/h over the limit" }
        if engine.speed < 0 { return "No speed alerts yet" }
        if engine.ruling.ignored { return "You chose this in Places" }
        if engine.limit > 0, let quiet = engine.quiet {
            return quiet == .link ? "Ramp or link road" : "No known radar on this road nearby"
        }
        if engine.limit <= 0 { return "No alerts without a limit. Follow the road signs" }
        return "Alerts above \(max(engine.limit + engine.ruling.margin, Int(minSpeed) - 1)) km/h"
    }
}

/// The limit as it looks beside the road.
private struct SpeedSign: View {
    let limit: Int
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Color.white)
            Circle().strokeBorder(limit > 0 ? Color(red: 200 / 255, green: 16 / 255, blue: 46 / 255) : Color.gray,
                                  lineWidth: size * 0.115)
                .padding(4)
            Text(limit > 0 ? "\(limit)" : "?")
                .font(.system(size: size * 0.38, weight: .heavy))
                .foregroundColor(.black)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(limit > 0 ? "Speed limit \(limit)" : "Speed limit unknown")
    }
}

private struct BigButton: ButtonStyle {
    let fill: Color
    let text: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 56)
            .foregroundColor(text)
            .background(fill, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
