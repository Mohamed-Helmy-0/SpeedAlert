import Foundation

// Run by GitHub before each build. Not part of the app.
var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "PASS" : "FAIL", what)
    if !ok { failures += 1 }
}

var logic = OverSpeedLogic()
var events: [String] = []
for t in 0..<40 {
    let e = logic.update(speed: autoSpeed(limit: 80, elapsed: Double(t)), limit: 80, margin: 0, now: Double(t))
    if e != .none { events.append("\(t)\(e)") }
}
check(events == ["12alert", "22alert", "31cleared"], "auto-drive alerts, repeats and clears \(events)")

logic = OverSpeedLogic()
_ = logic.update(speed: 200, limit: 80, margin: 0, now: 0)
_ = logic.update(speed: 70, limit: 80, margin: 0, now: 1)
check(!logic.isOver, "one GPS jump is ignored")
for i in 0..<5 { _ = logic.update(speed: 90, limit: 80, margin: 10, now: Double(i)) }
check(!logic.isOver, "margin is respected")
for i in 0..<5 { _ = logic.update(speed: 150, limit: 0, margin: 0, now: Double(i)) }
check(!logic.isOver, "unknown limit never alerts")

check(Road.parseLimit("80") == 80 && Road.parseLimit("50 mph") == 80
    && Road.parseLimit("AE:urban") == 0 && Road.parseLimit(nil) == 0, "limit text")

let json = """
{"elements":[
{"type":"way","id":1,"tags":{"highway":"trunk","maxspeed":"100","name":"X","name:en":"North","oneway":"yes"},"geometry":[{"lat":25.10,"lon":55.20},{"lat":25.11,"lon":55.20}]},
{"type":"way","id":2,"tags":{"highway":"trunk","maxspeed":"100","name":"South","oneway":"yes"},"geometry":[{"lat":25.11,"lon":55.2002},{"lat":25.10,"lon":55.2002}]},
{"type":"way","id":3,"tags":{"highway":"residential","maxspeed":"40","name":"Cross"},"geometry":[{"lat":25.105,"lon":55.19},{"lat":25.105,"lon":55.21}]}
]}
"""
let roads = try MapSquare.parse(Data(json.utf8))
check(roads.count == 3 && roads[0].name == "North" && roads[2].limit == 40, "map data")

var matcher = RoadMatcher()
var stayed = true
for i in 0..<30 {
    let r = matcher.update(roads, lat: 25.101 + Double(i) * 0.00025, lon: 55.20008, heading: 0, accuracy: 8)
    stayed = stayed && r?.id == 1
}
check(stayed, "stays on the road past a crossing")
check(RoadMatcher().nearest(roads, lat: 25.108, lon: 55.2001, heading: 180, accuracy: 8)?.id == 2, "picks the right direction")
check(RoadMatcher().nearest(roads, lat: 25.15, lon: 55.25, heading: nil, accuracy: 20) == nil, "no road nearby")
check((try? MapSquare.parse(Data(#"{"elements":[],"remark":"timed out"}"#.utf8))) == nil, "partial answer is refused")

let wav = toneSound(.buzzer)
let wavSamples = wav.dropFirst(44).count / 2
check(wav.starts(with: Data("RIFF".utf8)) && wavSamples == Int(22_050 * 0.35 * 3), "buzzer is a one second WAV")
check(wav.count > 46 && Int16(bitPattern: UInt16(wav[44]) | UInt16(wav[45]) << 8) > 20_000, "buzzer is loud")

var rate = CheckRate()
var full: [Int] = []
for t in 0..<400 { if rate.update(speed: 0, moved: false, now: Double(t)) { full.append(t) } }
check(full == Array(0..<180) + Array(240..<255) + Array(315..<330) + Array(390..<400), "parked: GPS rests and looks once a minute")
check(rate.update(speed: 21, moved: false, now: 400) && !rate.isResting, "driving wakes it")
var redLight = true
for t in 401..<520 { redLight = redLight && rate.update(speed: 0, moved: false, now: Double(t)) }
check(redLight, "a red light does not rest it")
for t in 520..<600 { _ = rate.update(speed: 0, moved: false, now: Double(t)) }
check(rate.isResting && rate.update(speed: -1, moved: true, now: 600), "moving away looks at once")

for tone in Tone.allCases {
    let sound = toneSound(tone)
    check(sound.count == 44 + 2 * Int(22_050 * tone.seconds) && Set(sound.dropFirst(44)).count > 2, "tone \(tone.title)")
}

func alerts(speed: Int, limit: Int, minSpeed: Int) -> Bool {
    var l = OverSpeedLogic()
    for i in 0..<5 { _ = l.update(speed: speed, limit: limit, margin: 0, minSpeed: minSpeed, now: Double(i)) }
    return l.isOver
}
check(!alerts(speed: 59, limit: 40, minSpeed: 60), "no alert below the start speed")
check(alerts(speed: 60, limit: 40, minSpeed: 60), "alert from the start speed")
check(!alerts(speed: 80, limit: 80, minSpeed: 60), "start speed does not lower the limit")

let now = Date(timeIntervalSinceReferenceDate: 0)
let spot = Place(lat: 25.105, lon: 55.20, road: roads[0])
let sameRoad = Place(lat: 25.12, lon: 55.20, road: roads[0])
let otherRoad = Place(lat: 25.105, lon: 55.20, road: roads[2])
let farAway = Place(lat: 25.30, lon: 55.20, road: roads[0])
func ruling(_ rules: [AlertRule], _ place: Place, limit: Int = 80, after seconds: Double = 0) -> AlertRule.Ruling {
    AlertRule.ruling(rules, at: place, limit: limit, margin: 5, now: now.addingTimeInterval(seconds))
}
let ignoreRoad = AlertRule.quick(.ignoreRoad, at: spot, now: now)
check(ruling([ignoreRoad], sameRoad, after: 1e8).ignored, "an ignored road stays ignored")
check(!ruling([ignoreRoad], otherRoad).ignored && !ruling([ignoreRoad], farAway).ignored, "other roads still alert")
let ignoreNow = AlertRule.quick(.ignoreNow, at: spot, now: now)
check(ruling([ignoreNow], spot, after: 3_599).ignored && !ruling([ignoreNow], spot, after: 3_600).ignored, "ignore for now ends after an hour")
let ignoreArea = AlertRule.quick(.ignoreArea, at: spot, now: now)
check(ruling([ignoreArea], otherRoad).ignored && !ruling([ignoreArea], farAway).ignored, "an ignored area covers every road in it")
let allowArea = AlertRule.quick(.allowArea, at: spot, now: now)
check(ruling([allowArea], otherRoad).margin == 20 && ruling([allowArea], farAway).margin == 5, "extra speed only inside the area")
var smaller = allowArea
smaller.radius = 500
smaller.extra = 0
check(ruling([allowArea, smaller], spot).margin == 0, "the smaller area wins")
check(ruling([allowArea, ignoreRoad], spot).ignored, "ignoring wins over extra speed")
let unnamed = Road(id: 9, name: "Unnamed service road", limit: 40, oneway: 0, points: roads[0].points)
let unnamed2 = Road(id: 10, name: "Unnamed service road", limit: 40, oneway: 0, points: roads[0].points)
let ignoreUnnamed = AlertRule.quick(.ignoreRoad, at: Place(lat: 25.105, lon: 55.20, road: unnamed), now: now)
check(ruling([ignoreUnnamed], Place(lat: 25.105, lon: 55.20, road: unnamed)).ignored
    && !ruling([ignoreUnnamed], Place(lat: 25.105, lon: 55.20, road: unnamed2)).ignored, "unnamed roads are told apart")
check((try? JSONDecoder().decode(AlertRule.self, from: JSONEncoder().encode(ignoreNow))) == ignoreNow, "rules can be saved")

func spotAt(_ lat: Double, _ lon: Double) -> Place { Place(lat: lat, lon: lon, roadName: "E311", roadID: nil) }
let dubai = Emirate.dubai.rule
check(Emirate.dubai.outlines.allSatisfy { $0.count > 3 && $0.first == $0.last }, "Dubai border is closed")
check([(25.1972, 55.2744), (25.08, 55.14), (24.80, 56.12)].allSatisfy { Emirate.dubai.contains(lat: $0.0, lon: $0.1) },
      "Burj Khalifa, Marina and Hatta are in Dubai")
check(![(25.3463, 55.4209), (24.4539, 54.3773)].contains { Emirate.dubai.contains(lat: $0.0, lon: $0.1) },
      "Sharjah and Abu Dhabi are not in Dubai")
for gate in Emirate.dubai.gates {
    let place = spotAt(gate.point.lat, gate.point.lon)
    check(ruling([dubai], place, limit: 140).margin == 5 && ruling([dubai], place, limit: 110).margin == 20,
          "\(gate.detail): extra speed starts when 140 ends")
}
check(ruling([dubai], spotAt(24.80, 54.90), limit: 110).margin == 5, "no extra speed before Dubai")
for (city, lat, lon) in [("Dubai", 25.1972, 55.2744), ("Abu Dhabi", 24.4539, 54.3773), ("Abu Dhabi", 24.2075, 55.7447),
                         ("Sharjah", 25.3463, 55.4209), ("Sharjah", 25.3313, 56.3420), ("Ajman", 25.4052, 55.5136),
                         ("Umm Al Quwain", 25.5647, 55.5552), ("Ras Al Khaimah", 25.7895, 55.9432),
                         ("Fujairah", 25.1288, 56.3265)] {
    let found = Emirate.all.filter { $0.contains(lat: lat, lon: lon) }.map(\.name)
    check(found == [city], "\(lat), \(lon) is only in \(city) \(found)")
}
check(Emirate.all.allSatisfy { $0.outlines.allSatisfy { $0.count > 3 && $0.first == $0.last } }, "every border is closed")
let inAbuDhabi = ruling([Emirate.abuDhabi.rule], spotAt(24.4539, 54.3773), limit: 140)
check(inAbuDhabi.margin == 0 && !inAbuDhabi.hasAllowance, "Abu Dhabi has no speed buffer")
let bufferEnd = ISO8601DateFormatter().date(from: "2027-03-01T00:00:00+04:00")!.timeIntervalSince(now)
check(ruling([dubai], spotAt(25.1972, 55.2744), after: bufferEnd - 1).margin == 20
    && ruling([dubai], spotAt(25.1972, 55.2744), after: bufferEnd).margin == 0, "Dubai's buffer ends on 1 March 2027")
var drawnRoad = ignoreRoad
drawnRoad.lines = [roads[0].points]
check((try? JSONDecoder().decode(AlertRule.self, from: JSONEncoder().encode(drawnRoad))) == drawnRoad, "roads picked on the map can be saved")
let corners = [Point(lat: 10, lon: 10), Point(lat: 10, lon: 11), Point(lat: 11, lon: 11), Point(lat: 11, lon: 10)]
let hole = [Point(lat: 10.4, lon: 10.4), Point(lat: 10.4, lon: 10.6), Point(lat: 10.6, lon: 10.5), Point(lat: 10.4, lon: 10.4)]
let pieces = [[corners[0], corners[1], corners[2]], [corners[0], corners[3], corners[2]], hole]
let joined = (try? Border.join(pieces)) ?? []
check(joined.count == 2 && joined.allSatisfy { $0.first == $0.last }, "border pieces join in any direction")
check(Border.contains(joined, lat: 10.2, lon: 10.2) && !Border.contains(joined, lat: 10.45, lon: 10.5)
    && !Border.contains(joined, lat: 12, lon: 10.5), "a city border with a hole")
check((try? Border.join([pieces[0]])) == nil, "a border with a gap is refused")
let wobbly = [corners[0], Point(lat: 10.00001, lon: 10.5)] + corners.dropFirst() + [corners[0]]
check(Border.simplify(wobbly, tolerance: 30) == corners + [corners[0]], "borders are simplified without losing corners")
let cityList = """
{"elements":[
{"type":"relation","id":1,"bounds":{"minlat":40,"minlon":-80,"maxlat":45,"maxlon":-72},"tags":{"name":"State"}},
{"type":"relation","id":2,"bounds":{"minlat":40.5,"minlon":-74.2,"maxlat":40.9,"maxlon":-73.7},"tags":{"name":"X","name:en":"Big city"}},
{"type":"relation","id":3,"bounds":{"minlat":40.7,"minlon":-74.0,"maxlat":40.8,"maxlon":-73.9},"tags":{"name":"District"}}]}
"""
check((try? Border.parseChoices(Data(cityList.utf8)).map(\.name)) == ["District", "Big city"], "cities to pick: smallest first, too big left out")
let cityShape = """
{"elements":[{"type":"relation","id":2,"tags":{},"bounds":{"minlat":10,"minlon":10,"maxlat":11,"maxlon":11},"members":[
{"type":"node","ref":5,"role":"admin_centre","lat":10.5,"lon":10.5},
{"type":"way","ref":6,"role":"outer","geometry":[{"lat":10,"lon":10},{"lat":10,"lon":11},{"lat":11,"lon":11}]},
{"type":"way","ref":7,"role":"outer","geometry":[{"lat":10,"lon":10},{"lat":11,"lon":10},{"lat":11,"lon":11}]}]}]}
"""
var city = AlertRule(name: "City", lat: 10.5, lon: 10.5, radius: 100_000, ignore: true)
city.border = try? Border.parseOutlines(Data(cityShape.utf8))
check(ruling([city], spotAt(10.9, 10.1)).ignored && !ruling([city], spotAt(11.1, 10.5)).ignored, "a city rule works inside its border only")
check((try? JSONDecoder().decode(AlertRule.self, from: JSONEncoder().encode(city))) == city, "city rules can be saved")
var ownArea = allowArea
ownArea.lat = 25.1972
ownArea.lon = 55.2744
ownArea.extra = 10
check(ruling([dubai, ownArea], spotAt(25.1972, 55.2744)).margin == 10, "your own area beats the emirate")
let version4 = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Old","lat":25,"lon":55,"radius":1000,"ignore":true,"extra":20}"#
check((try? JSONDecoder().decode(AlertRule.self, from: Data(version4.utf8)))?.name == "Old", "places saved by version 0.4 still open")

logic = OverSpeedLogic()
check(logic.update(speed: 81, limit: 80, margin: 0, trusted: true, now: 0) == .alert, "a trusted reading alerts at once")

var lead = SpeedLead()
var shown = 0.0
for t in 0..<5 { shown = lead.update(speed: 10 + 2 * Double(t), accuracy: 0.5, time: Double(t), now: Double(t) + 0.5) }
check(lead.isSteady && abs(shown - 21) < 0.01, "accelerating: speed catches up \(shown)")
for t in 5..<10 { shown = lead.update(speed: 18, accuracy: 0.5, time: Double(t), now: Double(t) + 0.5) }
check(shown == 18, "constant speed is not changed")
_ = lead.update(speed: 50, accuracy: 0.5, time: 10, now: 10)
check(!lead.isSteady, "a GPS jump is not trusted")
check(lead.update(speed: -1, accuracy: -1, time: 11, now: 11) == -1 && !lead.isSteady, "unknown speed stays unknown")

var recorder = TripRecorder()
/// Drives north at a steady speed, one reading a second.
var position = 25.0
var clock = 0.0
func drive(_ speeds: [Int], limit: Int, allowed: Int = 0, road: String? = "E11") {
    for speed in speeds {
        clock += 1
        position += Double(speed) / 3.6 / 111_320
        recorder.add(TripReading(time: now.addingTimeInterval(clock), lat: position, lon: 55, accuracy: 5, speed: speed,
                                 limit: limit, alerted: speed > limit + allowed, road: road))
    }
}
drive([0, 3, 10], limit: 80)
check(recorder.trip == nil, "walking does not start a trip")
drive(Array(repeating: 72, count: 50), limit: 80)
check(abs((recorder.trip?.meters ?? 0) - 980) < 25, "trip distance \(recorder.trip?.meters ?? 0)")
drive([95], limit: 80)
drive([72, 72, 72], limit: 80)
check(recorder.trip?.crossings.isEmpty == true, "one GPS jump is not a crossing")
drive([85, 90, 88, 79, 86], limit: 80, allowed: 20)
check(recorder.trip?.crossings.count == 1 && recorder.trip?.crossings.first?.top == 90
    && recorder.trip?.crossings.first?.alerted == false, "a short dip is still the same crossing")
drive([70, 70, 70, 90, 105, 110], limit: 80, allowed: 20)
check(recorder.trip?.crossings.count == 2 && recorder.trip?.crossings.last?.alerted == true, "a second crossing, above the extra speed")
drive([110, 110, 110], limit: 60, road: "Exit")
check(recorder.trip?.crossings.map(\.limit) == [80, 80, 60], "a lower limit starts a new crossing")
drive([110, 110], limit: 0)
check(recorder.trip?.crossings.count == 3, "no crossing where the limit is unknown")
check(recorder.trip?.from == "E11" && recorder.trip?.topSpeed == 110 && Set(recorder.points.map(\.level)) == [0, 1, 2], "trip facts")
let driveEnd = now.addingTimeInterval(clock)
drive(Array(repeating: 0, count: 200), limit: 60)
check(!recorder.isParked(driveEnd.addingTimeInterval(299)) && recorder.isParked(driveEnd.addingTimeInterval(300))
    && recorder.trip?.end == driveEnd, "a trip ends after five minutes parked")
check((try? JSONDecoder().decode(Trip.self, from: JSONEncoder().encode(recorder.trip!))) == recorder.trip, "trips can be saved")

func piece(_ id: Int64, _ name: String, _ limit: Int) -> Road { Road(id: id, name: name, limit: limit, oneway: 0, points: roads[0].points) }
let report = LimitReport(road: piece(1, "Main", 80), lat: 25, lon: 55, limit: 60, radius: 2_000, date: now)
func ownLimit(_ road: Road, _ lat: Double, _ all: [LimitReport] = [report]) -> Int? {
    LimitReport.find(all, road: road, lat: lat, lon: 55)?.limit
}
check(ownLimit(piece(1, "Main", 80), 25.0) == 60 && ownLimit(piece(2, "Main", 80), 25.01) == 60, "own limit on the road nearby")
check(ownLimit(piece(2, "Main", 80), 25.03) == nil && ownLimit(piece(2, "Main", 100), 25.0) == nil
    && ownLimit(piece(3, "Side", 80), 25.0) == nil, "own limit nowhere else")
let nameless = LimitReport(road: piece(4, "Unnamed service road", 0), lat: 25, lon: 55, limit: 40, radius: 2_000, date: now)
check(ownLimit(piece(4, "Unnamed service road", 0), 25, [nameless]) == 40
    && ownLimit(piece(5, "Unnamed service road", 0), 25, [nameless]) == nil, "own limit on an unnamed road")
let newer = LimitReport(road: piece(2, "Main", 80), lat: 25, lon: 55, limit: 70, radius: 2_000, date: now.addingTimeInterval(9))
check(ownLimit(piece(1, "Main", 80), 25, [newer, report]) == 70, "the newest own limit wins")
check((try? JSONDecoder().decode(LimitReport.self, from: JSONEncoder().encode(report))) == report, "own limits can be saved")

let radarJSON = """
{"elements":[
{"type":"node","id":1,"lat":25.0,"lon":55.0001,"tags":{"highway":"speed_camera"}},
{"type":"node","id":2,"lat":25.2,"lon":55.5},
{"type":"way","id":10,"tags":{"highway":"trunk","maxspeed":"100","name":"Main"},"geometry":[{"lat":24.99,"lon":55.0},{"lat":25.01,"lon":55.0}]},
{"type":"way","id":11,"tags":{"highway":"trunk_link"},"geometry":[{"lat":24.99,"lon":55.0003},{"lat":25.01,"lon":55.0003}]},
{"type":"way","id":12,"tags":{"highway":"trunk","name":"Far"},"geometry":[{"lat":24.99,"lon":55.0005},{"lat":25.01,"lon":55.0005}]}
]}
"""
let radars = try RadarSquare.parse(Data(radarJSON.utf8))
check(radars.count == 2 && radars[0].names == ["Main"] && radars[0].ids == [10, 11] && radars[1].ids.isEmpty, "radars and the roads next to them")
let radarRoads = try MapSquare.parse(Data(radarJSON.utf8))
check(radarRoads.map(\.isLink) == [false, true, false], "ramps are recognised")
func quiet(_ road: Road?, _ lat: Double = 25, links: Bool = false, only: Bool = true, _ known: [Radar]? = radars) -> Quiet? {
    Quiet.find(road, lat: lat, lon: 55, skipLinks: links, onlyRadars: only, radars: known)
}
check(quiet(piece(10, "Main", 100)) == nil && quiet(piece(99, "Main", 100), 25.04) == nil, "alerts stay on near a radar on the road")
check(quiet(piece(99, "Main", 100), 25.05) == .noRadar && quiet(radarRoads[2]) == .noRadar, "quiet far from the radar and on the next road")
check(quiet(piece(12, "Far", 100), only: false) == nil && quiet(nil) == nil, "quiet only when chosen, and only on a known road")
check(quiet(radarRoads[2], 25, nil) == nil && quiet(radarRoads[2], 25, []) == nil, "alerts stay on without radar data")
check(quiet(radarRoads[1], links: true, only: false) == .link && quiet(radarRoads[1], only: false) == nil
    && quiet(radarRoads[0], links: true, only: false) == nil, "ramps are ignored only when chosen")
let radarKey = RadarSquare.key(lat: 25.2, lon: 55.27)
check(radarKey == RadarSquare.Key(y: 50, x: 110) && radarKey.query.contains("(24.94000,54.93") , "radar square \(radarKey.query)")

if failures > 0 { exit(1) }
