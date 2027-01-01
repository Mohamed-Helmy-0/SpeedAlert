import CallKit
import Combine
import CoreLocation
import Foundation
import UserNotifications

enum Keys {
    static let simulate = "simulate", auto = "auto", speed = "simSpeed", limit = "simLimit", margin = "margin"
    static let ignoreSilent = "ignoreSilent", minSpeed = "minSpeed", tone = "tone", recordTrips = "recordTrips"
    static let skipLinks = "skipLinks", onlyRadars = "onlyRadars"
}

/// Compares the speed and the limit at every GPS reading, about once a second, and alerts.
/// iOS keeps it running with the screen locked because it is receiving location,
/// so location stays on for the simulated car too.
final class SpeedEngine: NSObject, ObservableObject, CLLocationManagerDelegate, UNUserNotificationCenterDelegate {
    @Published private(set) var isRunning = false
    @Published private(set) var speed = -1
    @Published private(set) var limit = 0
    @Published private(set) var isOver = false
    @Published private(set) var isResting = false
    @Published private(set) var road = ""
    @Published private(set) var place: Place?
    @Published private(set) var ruling = AlertRule.Ruling(margin: 0)
    /// Set when a switch in Settings turns alerts off on this road.
    @Published private(set) var quiet: Quiet?
    @Published var problem: String?
    /// The road under the car, for reporting a wrong limit.
    private(set) var currentRoad: Road?
    @Published private(set) var usesOwnLimit = false

    private let manager = CLLocationManager()
    private let notifications = UNUserNotificationCenter.current()
    private let buzzer = Buzzer()
    private let calls = CXCallObserver()
    private var logic = OverSpeedLogic()
    private var matcher = RoadMatcher()
    private var rate = CheckRate()
    private var lead = SpeedLead()
    private var recorder = TripRecorder()
    private var lastRecorded: Date?
    private var tripSavedAt = Date.distantPast
    private var lastCheck = Date.distantPast
    /// Where the last rest or look began, to notice moving away.
    private var restPlace: CLLocation?
    private var fix: CLLocation?
    private var timer: Timer?
    private var startedAt = Date()
    private var wasSimulated = false
    private var waitingForPermission = false
    private let alertID = "overspeed"
    /// Two sets of buttons: the second is for places that already allow extra speed.
    private let category = "over", allowedCategory = "overAllowed"

    override init() {
        super.init()
        UserDefaults.standard.register(defaults: [
            Keys.auto: true, Keys.speed: 60.0, Keys.limit: 80.0, Keys.margin: 0.0,
            Keys.ignoreSilent: true, Keys.minSpeed: 0.0, Keys.tone: Tone.buzzer.rawValue,
            Keys.recordTrips: true
        ])
        // Always open with real GPS, so a forgotten test never hides real alerts.
        UserDefaults.standard.set(false, forKey: Keys.simulate)
        manager.delegate = self
        notifications.delegate = self
        let buttons = QuickChoice.allCases.map { UNNotificationAction(identifier: $0.rawValue, title: $0.title) }
        notifications.setNotificationCategories([
            UNNotificationCategory(identifier: category, actions: buttons, intentIdentifiers: []),
            UNNotificationCategory(identifier: allowedCategory,
                                   actions: buttons.filter { $0.identifier != QuickChoice.allowArea.rawValue },
                                   intentIdentifiers: [])
        ])
    }

    private var tone: Tone {
        Tone(rawValue: UserDefaults.standard.string(forKey: Keys.tone) ?? "") ?? .buzzer
    }

    /// Lets you hear a tone while choosing it.
    func preview(_ tone: Tone) { _ = buzzer.play(tone) }

    /// Saves a rule for a place and applies it at once.
    func apply(_ choice: QuickChoice, at place: Place) {
        RuleStore.shared.add(choice, at: place)
        if isRunning { check() }
    }

    var headline: String {
        if !isRunning { return "Stopped" }
        if isResting { return "Saving battery" }
        if speed < 0 { return "Waiting for GPS" }
        if ruling.ignored || (quiet != nil && limit > 0) { return "Alerts ignored here" }
        if isOver { return "Slow down" }
        if limit > 0 && speed > limit { return "Above the limit, no alert" }
        return limit > 0 ? "Speed OK" : "Speed limit unknown"
    }

    func start() {
        problem = nil
        notifications.requestAuthorization(options: [.alert, .sound]) { allowed, _ in
            DispatchQueue.main.async {
                if !allowed {
                    self.problem = "Notifications are off, so you will get no alert. Turn them on in Settings, Speed Alert."
                }
                self.startLocation()
            }
        }
    }

    private func startLocation() {
        switch manager.authorizationStatus {
        case .notDetermined:
            waitingForPermission = true
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            begin()
        default:
            problem = "Location is off for this app. Turn it on in Settings, Speed Alert, Location."
        }
    }

    private func begin() {
        guard !isRunning else { return }
        waitingForPermission = false
        useFullGPS(true)
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        logic = OverSpeedLogic()
        matcher = RoadMatcher()
        rate = CheckRate()
        lead = SpeedLead()
        restPlace = nil
        startedAt = Date()
        isRunning = true
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        check()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        manager.stopUpdatingLocation()
        buzzer.stop()
        clearAlert()
        endTrip()
        fix = nil
        currentRoad = nil
        usesOwnLimit = false
        isRunning = false
        isOver = false
        isResting = false
        speed = -1
        limit = 0
        road = ""
        place = nil
        ruling = AlertRule.Ruling(margin: 0)
        quiet = nil
    }

    /// Real GPS is checked as each reading arrives. The timer drives the simulated car,
    /// and takes over when readings stop.
    private func tick() {
        if UserDefaults.standard.bool(forKey: Keys.simulate) || Date().timeIntervalSince(lastCheck) > 1.5 { check() }
    }

    private func check() {
        lastCheck = Date()
        let settings = UserDefaults.standard
        let simulated = settings.bool(forKey: Keys.simulate)
        if simulated != wasSimulated {
            matcher = RoadMatcher()
            rate = CheckRate()
            wasSimulated = simulated
        }
        let resting = !simulated && !updateRate()
        if simulated { useFullGPS(true) }
        if isResting != resting { isResting = resting }
        if simulated {
            limit = Int(settings.double(forKey: Keys.limit))
            speed = settings.bool(forKey: Keys.auto)
                ? autoSpeed(limit: limit, elapsed: Date().timeIntervalSince(startedAt))
                : Int(settings.double(forKey: Keys.speed))
            road = "Simulated car"
            place = .simulated
            currentRoad = nil
            usesOwnLimit = false
        } else if manager.accuracyAuthorization == .reducedAccuracy {
            noFix("Turn on Precise Location in Settings, Speed Alert, Location")
        } else if resting {
            noFix("Checking once a minute until you drive")
        } else if let fix, Date().timeIntervalSince(fix.timestamp) < 10, fix.horizontalAccuracy >= 0 {
            useFix(fix)
        } else {
            noFix("No GPS signal yet. Go outside or near a window")
        }

        let margin = Int(settings.double(forKey: Keys.margin))
        ruling = AlertRule.ruling(RuleStore.shared.rules, at: place, limit: limit, margin: margin, now: Date())
        quiet = findQuiet()
        let event = logic.update(speed: speed, limit: ruling.ignored || quiet != nil ? 0 : limit, margin: ruling.margin,
                                 minSpeed: Int(settings.double(forKey: Keys.minSpeed)),
                                 trusted: !simulated && lead.isSteady,
                                 now: ProcessInfo.processInfo.systemUptime)
        isOver = logic.isOver
        switch event {
        case .alert: alert()
        case .cleared: clearAlert()
        case .none: break
        }
        recordTrip(simulated: simulated)
    }

    private func findQuiet() -> Quiet? {
        guard let place, currentRoad != nil else { return nil }
        let settings = UserDefaults.standard
        let onlyRadars = settings.bool(forKey: Keys.onlyRadars)
        var radars: [Radar]?
        if onlyRadars, case .ready(let known) = RadarStore.shared.around(lat: place.lat, lon: place.lon) { radars = known }
        return Quiet.find(currentRoad, lat: place.lat, lon: place.lon, skipLinks: settings.bool(forKey: Keys.skipLinks),
                          onlyRadars: onlyRadars, radars: radars)
    }

    /// Saves the trip once a minute, so little is lost if iOS closes the app.
    private func recordTrip(simulated: Bool) {
        if simulated || !UserDefaults.standard.bool(forKey: Keys.recordTrips) {
            endTrip()
            return
        }
        let now = Date()
        if speed >= 0, let place, let fix, fix.timestamp != lastRecorded {
            lastRecorded = fix.timestamp
            recorder.add(TripReading(time: fix.timestamp, lat: place.lat, lon: place.lon, accuracy: fix.horizontalAccuracy,
                                     speed: speed, limit: limit, alerted: isOver, road: place.roadName))
        }
        if recorder.isParked(now) {
            endTrip()
        } else if recorder.isWorthKeeping, now.timeIntervalSince(tripSavedAt) >= 60 {
            saveTrip()
        }
    }

    private func saveTrip() {
        guard recorder.isWorthKeeping, let trip = recorder.trip else { return }
        tripSavedAt = Date()
        TripStore.shared.save(trip, points: recorder.points)
    }

    private func endTrip() {
        guard recorder.trip != nil else { return }
        saveTrip()
        recorder = TripRecorder()
    }

    /// Returns true when speed must be checked every second.
    /// Uses clock time, because system uptime stands still while the phone sleeps.
    private func updateRate() -> Bool {
        let recent = fix.flatMap { Date().timeIntervalSince($0.timestamp) < 10 ? $0 : nil }
        let kmh = recent.map { $0.speed < 0 ? -1 : Int(($0.speed * 3.6).rounded()) } ?? -1
        var moved = false
        if rate.isResting, let recent, recent.horizontalAccuracy >= 0 {
            if let from = restPlace {
                moved = recent.distance(from: from) > 200 + recent.horizontalAccuracy + from.horizontalAccuracy
            }
            if restPlace == nil || moved { restPlace = recent }
        }
        let full = rate.update(speed: kmh, moved: moved, now: Date().timeIntervalSinceReferenceDate)
        if !rate.isResting { restPlace = nil }
        useFullGPS(full)
        return full
    }

    /// Location never stops completely, or iOS would suspend the app while locked.
    private func useFullGPS(_ full: Bool) {
        let wanted = full ? kCLLocationAccuracyBestForNavigation : kCLLocationAccuracyHundredMeters
        if manager.desiredAccuracy != wanted { manager.desiredAccuracy = wanted }
    }

    private func noFix(_ text: String) {
        speed = -1
        limit = 0
        road = text
        place = nil
        currentRoad = nil
        usesOwnLimit = false
        lead = SpeedLead()
    }

    private func useFix(_ fix: CLLocation) {
        let lat = fix.coordinate.latitude, lon = fix.coordinate.longitude
        let now = lead.update(speed: fix.speed, accuracy: fix.speedAccuracy,
                              time: fix.timestamp.timeIntervalSinceReferenceDate,
                              now: Date().timeIntervalSinceReferenceDate)
        speed = now < 0 ? -1 : Int((now * 3.6).rounded())
        let heading = fix.course >= 0 && speed >= 10 ? fix.course : nil
        let store = RoadStore.shared
        let found = matcher.update(store.around(lat: lat, lon: lon), lat: lat, lon: lon,
                                   heading: heading, accuracy: fix.horizontalAccuracy)
        let own = found.flatMap { LimitStore.shared.find($0, lat: lat, lon: lon) }
        limit = own?.limit ?? found?.limit ?? 0
        currentRoad = found
        usesOwnLimit = own != nil
        place = Place(lat: lat, lon: lon, road: found)
        if let found {
            road = limit > 0 ? found.name : "\(found.name) (the map has no limit here)"
        } else if store.isReady(lat: lat, lon: lon) {
            road = "Not on a mapped road"
        } else {
            road = store.error ?? "Loading map data"
        }
    }

    private func alert() {
        let content = UNMutableNotificationContent()
        content.title = "Slow down: \(speed) in a \(limit) zone"
        content.body = road
        content.categoryIdentifier = ruling.hasAllowance ? allowedCategory : category
        if let place, let data = try? JSONEncoder().encode(place) { content.userInfo = ["place": data] }
        // Media audio ignores the silent switch, a notification sound follows it.
        // The notification also takes over if iOS refuses to play the media audio.
        let played = UserDefaults.standard.bool(forKey: Keys.ignoreSilent) && buzzer.play(tone)
        // During a call iOS may silence the media audio without saying so, so send both.
        let inCall = calls.calls.contains { !$0.hasEnded }
        content.sound = played && !inCall ? nil : buzzer.notificationSound(tone)
        clearAlert()
        notifications.add(UNNotificationRequest(identifier: alertID, content: content, trigger: nil))
    }

    private func clearAlert() {
        notifications.removeDeliveredNotifications(withIdentifiers: [alertID])
    }

    // MARK: Location

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if waitingForPermission && manager.authorizationStatus != .notDetermined { startLocation() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        fix = locations.last
        if isRunning && !UserDefaults.standard.bool(forKey: Keys.simulate) { check() }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Usually a short loss of signal. The next fix replaces it.
    }

    // MARK: Show alerts while the app is open too

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    // MARK: Buttons on the alert

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let data = response.notification.request.content.userInfo["place"] as? Data
        let place = data.flatMap { try? JSONDecoder().decode(Place.self, from: $0) }
        let choice = QuickChoice(rawValue: response.actionIdentifier)
        DispatchQueue.main.async {
            if let choice, let place { self.apply(choice, at: place) }
            done()
        }
    }
}
