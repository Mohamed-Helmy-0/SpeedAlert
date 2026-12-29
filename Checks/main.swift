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

let wav = buzzerSound()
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

if failures > 0 { exit(1) }
