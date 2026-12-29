import Combine
import CoreLocation
import Foundation
import UserNotifications

enum Keys {
    static let simulate = "simulate", auto = "auto", speed = "simSpeed", limit = "simLimit", margin = "margin"
    static let ignoreSilent = "ignoreSilent"
}

/// Takes the speed and the limit once a second, compares them, and alerts.
/// iOS keeps it running with the screen locked because it is receiving location,
/// so location stays on for the simulated car too.
final class SpeedEngine: NSObject, ObservableObject, CLLocationManagerDelegate, UNUserNotificationCenterDelegate {
    @Published private(set) var isRunning = false
    @Published private(set) var speed = -1
    @Published private(set) var limit = 0
    @Published private(set) var isOver = false
    @Published private(set) var isResting = false
    @Published private(set) var road = ""
    @Published var problem: String?

    private let manager = CLLocationManager()
    private let notifications = UNUserNotificationCenter.current()
    private let buzzer = Buzzer()
    private var logic = OverSpeedLogic()
    private var matcher = RoadMatcher()
    private var rate = CheckRate()
    /// Where the last rest or look began, to notice moving away.
    private var restPlace: CLLocation?
    private var fix: CLLocation?
    private var timer: Timer?
    private var startedAt = Date()
    private var wasSimulated = true
    private var waitingForPermission = false
    private let alertID = "overspeed"

    override init() {
        super.init()
        UserDefaults.standard.register(defaults: [
            Keys.simulate: true, Keys.auto: true, Keys.speed: 60.0, Keys.limit: 80.0, Keys.margin: 0.0,
            Keys.ignoreSilent: true
        ])
        manager.delegate = self
        notifications.delegate = self
    }

    var headline: String {
        if !isRunning { return "Stopped" }
        if isResting { return "Saving battery" }
        if speed < 0 { return "Waiting for GPS" }
        if isOver { return "OVER SPEED" }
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
        restPlace = nil
        startedAt = Date()
        isRunning = true
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.check() }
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
        fix = nil
        isRunning = false
        isOver = false
        isResting = false
        speed = -1
        limit = 0
        road = ""
    }

    private func check() {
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
        let event = logic.update(speed: speed, limit: limit, margin: margin, now: ProcessInfo.processInfo.systemUptime)
        isOver = logic.isOver
        switch event {
        case .alert: alert()
        case .cleared: clearAlert()
        case .none: break
        }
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
    }

    private func useFix(_ fix: CLLocation) {
        let lat = fix.coordinate.latitude, lon = fix.coordinate.longitude
        speed = fix.speed < 0 ? -1 : Int((fix.speed * 3.6).rounded())
        let heading = fix.course >= 0 && speed >= 10 ? fix.course : nil
        let store = RoadStore.shared
        let found = matcher.update(store.around(lat: lat, lon: lon), lat: lat, lon: lon,
                                   heading: heading, accuracy: fix.horizontalAccuracy)
        limit = found?.limit ?? 0
        if let found {
            road = found.limit > 0 ? found.name : "\(found.name) (the map has no limit here)"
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
        // Media audio ignores the silent switch, a notification sound follows it.
        // The notification also takes over if iOS refuses to play the media audio.
        let played = UserDefaults.standard.bool(forKey: Keys.ignoreSilent) && buzzer.play()
        content.sound = played ? nil : buzzer.notificationSound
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
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Usually a short loss of signal. The next fix replaces it.
    }

    // MARK: Show alerts while the app is open too

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}
