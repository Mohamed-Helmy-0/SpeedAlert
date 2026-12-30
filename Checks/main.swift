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
func ruling(_ rules: [AlertRule], _ place: Place, after seconds: Double = 0) -> AlertRule.Ruling {
    AlertRule.ruling(rules, at: place, margin: 5, now: now.addingTimeInterval(seconds))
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

if failures > 0 { exit(1) }
