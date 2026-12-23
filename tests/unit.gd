extends SceneTree
## Checks that need no server: the bytes on the wire, smoothing, limits and the saved player.
##   godot --headless --path . --import
##   godot --headless --path . --script res://tests/unit.gd

const Wire := preload("res://addons/ludport/ludport_wire.gd")
const Track := preload("res://addons/ludport/ludport_track.gd")
const Ahead := preload("res://addons/ludport/ludport_ahead.gd")
const Clock := preload("res://addons/ludport/ludport_clock.gd")
const Budget := preload("res://addons/ludport/ludport_budget.gd")
const Store := preload("res://addons/ludport/ludport_store.gd")

# Made-up player ids, in two halves so that the release check, which looks for real ones, lets them pass.
const A := "p_0123456789ab" + "cdef01234567"
const B := "p_fedcba987654" + "321001234567"
const LIST := "01010123456789ab" + "cdef0123456764fedcba987654" + "321001234567"

var _checks := 0
var _failed := 0


func check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failed += 1
		printerr("FAILED: ", what)


func equal(got: Variant, want: Variant, what: String) -> void:
	check(Wire.same(got, want), "%s: got %s, want %s" % [what, got, want])


func bytes_of(value: Variant) -> String:
	var w := Wire.Writer.new(0)
	w.value(value)
	return w.done().slice(1).hex_encode()


func value_of(hex: String) -> Variant:
	var r := Wire.Reader.new(hex.hex_decode())
	var v: Variant = r.value()
	return "DAMAGED" if r.damaged or r.left() else v


func _init() -> void:
	bytes_are_everyones()
	reads_the_server()
	numbers()
	values()
	damaged()
	smoothing()
	drawn_now()
	room_clock()
	common_start()
	budget()
	errors()
	await saved_player()
	print("%d checks, %d failed" % [_checks, _failed])
	quit(1 if _failed else 0)


func bytes_are_everyones() -> void:
	equal(Wire.patch(false, {"x": 240}).hex_encode(), "11e18178a0f0", "set x")
	equal(Wire.patch(false, {"x": 240.0, "y": 136.5}).hex_encode(), "11e28178a0f08179a50555", "set x, y")
	equal(Wire.patch(true, {"a": 0.25}).hex_encode(), "12e18161a819", "set shared")
	equal(Wire.event("go", null).hex_encode(), "1382676fd0", "send")
	equal(Wire.event("go", "x", 100).hex_encode(), "146482676f8178", "send to")
	equal(Wire.event("go", null, 0).hex_encode(), "140082676fd0", "send to the host")
	equal(Wire.event("b", PackedByteArray([0xFB, 0xFF, 1])).hex_encode(), "138162d703fbff01", "raw bytes")
	equal(Wire.request({"t": "leave"}).hex_encode(), "10e18174856c65617665", "leave")
	equal(Wire.request({"t": "ping", "n": 5}).hex_encode(), "10e281748470696e67816e05", "ping")


func reads_the_server() -> void:
	var ids := {}
	equal(Wire.read(LIST.hex_decode(), ids), {"t": "numbers"}, "numbers")
	check(ids == {1: A, 100: B}, "numbers are kept")
	var read := func(hex: String) -> Dictionary: return Wire.read(hex.hex_decode(), ids)
	equal(read.call("0201e28178a0f08179a50555"), {"t": "state", "from": A, "players": {A: {"x": 240.0, "y": 136.5}}}, "state")
	equal(read.call("0300e1826f6ed2"), {"t": "state", "from": "server", "shared": {"on": true}}, "shared")
	equal(read.call("046483686974f2b005d0"), {"t": "msg", "from": B, "type": "hit", "data": [-5.0, null]}, "msg")
	equal(read.call("050001e181730164e0"), {"t": "state", "from": "server", "players": {A: {"s": 1.0}, B: {}}}, "states")
	equal(read.call("06e2817484706f6e67816e05"), {"t": "pong", "n": 5.0}, "pong")
	equal(read.call("07e183796f7582416c0183416461e18178056480e0"), {
		"t": "welcome", "you": "Al", "players": {A: {"name": "Ada", "state": {"x": 5.0}}, B: {"name": "", "state": {}}},
	}, "welcome")


func numbers() -> void:
	for pair: Array in [[0, "00"], [127, "7f"], [128, "a080"], [-1, "b001"], [-0.0, "00"], [120.1, "a504b1"], [4294967295, "a3ffffffff"]]:
		equal(bytes_of(pair[0]), pair[1], "bytes of %s" % pair[0])
	equal(bytes_of(snappedf(120.12, 0.1)), "a504b1", "a snapped number is short")
	equal(bytes_of(snappedf(Vector2(120.12, 0).x, 0.1)), "a504b1", "a snapped Vector2 number is short")
	var hard: Array[float] = [
		0.1, 1.0 / 3, -2.0 / 3, 1e-7, 123456.789012, 4294967296.0, 9007199254740991.0, -9007199254740992.0, 1e21, 1.5e22,
		1e23, 1.7976931348623157e308, 5e-324, 2.2250738585072014e-308, 1e127, 1e128, 1e-128, 1e-129, 100.0, 1e15, 0.001,
		0.0001, -12.75, 1e10, 12345678901.5, PI, -TAU * 1000,
	]
	for n: float in hard:
		equal(value_of(bytes_of(n)), n, "number %s" % n)
	var random := RandomNumberGenerator.new()
	random.seed = 7
	var raw := PackedByteArray()
	raw.resize(8)
	for i: int in 20000:
		raw.encode_u32(0, random.randi())
		raw.encode_u32(4, random.randi())
		var n := raw.decode_double(0)
		if i % 2:
			n = random.randf_range(-3000, 3000)
		if not is_finite(n):
			continue
		var back: Variant = value_of(bytes_of(n))
		check(back is float and absf(back - n) <= absf(n) * 1e-15, "random number %s" % n)
	# What the other libraries write for numbers this one writes differently.
	equal(value_of("c0eb01"), 1e21, "1 and 21 zeros")
	equal(value_of("cf14" + "ffffffffffffffff"), -0.18446744073709552, "64 bits of digits")
	equal(value_of("d97ff0000000000000"), null, "infinity from elsewhere")


func values() -> void:
	var many := {}
	for i: int in 40:
		many["k%d" % i] = float(i)
	var raw := PackedByteArray()
	for i: int in 300:
		raw.append(i & 255)
	var v := {
		"n": null, "t": true, "f": false, "s": "Zoë 🎮", "e": "", "l": "é".repeat(200), "xl": "é".repeat(400),
		"list": [1.0, [2.0, [3.0]], []], "many": many, "items": range(20).map(func(i: int) -> float: return i), "raw": raw,
		"none": PackedByteArray(),
	}
	equal(value_of(bytes_of(v)), v, "every kind of value")
	equal(Wire.plain({&"a": 1, "b": [2, &"c"], "d": PackedFloat32Array([0.5])}), ["", {"a": 1.0, "b": [2.0, "c"], "d": [0.5]}], "plain")
	check(Wire.plain({"p": Vector2.ONE})[0].contains("Vector2"), "a Vector2 is refused")
	check(Wire.plain([NAN])[0].contains("NaN"), "NaN is refused")
	check(Wire.plain({1: 2})[0] != "", "a number as key is refused")
	check(Wire.patch(false, {"x": "x".repeat(65536)}).is_empty(), "a text that is too long can't be sent")
	check(Wire.pair_size("x", "x".repeat(65536)) == -1, "and has no size")
	var deep: Variant = 1
	for i: int in 40:
		deep = [deep]
	check(Wire.plain(deep)[0] != "", "too deep is refused")
	check(not Wire.same(1.0, true) and not Wire.same([1.0], [2.0]) and Wire.same({"a": [1.0]}, {"a": [1.0]}), "same")


func damaged() -> void:
	var ids := {1: A, 100: B}
	for bad: String in ["", "02", "0201", "0202e0", "0201e18178", "0201e0ff", "09e0", "0101", "0401", "048183686974d0", "04018161d9", "0601", "7b7d", "0201ef"]:
		equal(Wire.read(bad.hex_decode(), ids), {}, "damaged " + bad)
	equal(Wire.read(("04018161" + "f1".repeat(5000) + "00").hex_decode(), ids), {}, "too deep")
	var good := ["0201e28178a0f08179a50555", "046483686974f2b005d0", "050001e181730164e0", "07e183796f7582416c0183416461e18178056480e0", "06e187706c6179657273e1816be18161d3000181629f"]
	var random := RandomNumberGenerator.new()
	random.seed = 11
	for i: int in 20000:
		var frame: PackedByteArray = good[i % good.size()].hex_decode()
		for j: int in 3:
			frame[random.randi() % frame.size()] = random.randi() & 255
		if i % 4 == 0:
			frame = frame.slice(0, random.randi() % (frame.size() + 1))
		Wire.read(frame, ids.duplicate())
	check(true, "random bytes")


func smoothing() -> void:
	var track := Track.new()
	var at := 0.0
	for i: int in 40:
		at = i * 100.0
		track.push({"x": i * 10.0, "name": "a"}, at)
	check(track.delay > 60.0 and track.delay < 110.0, "the delay follows 10 updates a second: %s" % track.delay)
	var now := at + 20.0
	var s := track.read({"x": 390.0, "name": "a", "hp": 3.0}, now, {})
	equal(s.x, (now - track.delay) / 10.0, "between two updates")
	check(s.name == "a" and s.hp == 3.0, "the rest is the newest value")
	equal(track.read({"x": 390.0}, at + 5000.0, {}).x, 390.0, "ends where they stopped")
	equal(track.read({"x": 390.0}, at + 50.0, {"delay_ms": 0.0, "extrapolate_ms": 50.0}).x, 395.0, "carries on for a moment")
	equal(track.read({"x": 390.0}, now, {"snap": 5.0}).x, 390.0, "a teleport isn't smoothed")
	var turning := Track.new()
	turning.push({"a": 3.1}, 0.0)
	turning.push({"a": -3.1}, 100.0)
	var a: float = turning.read({"a": -3.1}, 150.0, {"delay_ms": 100.0, "angles": ["a"]}).a
	check(absf(a) > 3.1, "an angle turns the short way round: %s" % a)


func drawn_now() -> void:
	# 180 km/h, 15 updates a second, each 30 ms under way.
	var ahead := Ahead.new()
	var state := {}
	for i: int in 10:
		var t := i * 66.0
		state = {"x": t * 0.05, "_rt": t, "name": "a"}
		ahead.push(state, t, t + 30.0)
	var now := 9 * 66.0 + 60.0
	var s := ahead.read(state, now, {})
	check(absf(s.x - now * 0.05) < 0.05, "where they are now: %s" % s.x)
	check(s.name == "a" and not s.has("_rt"), "the rest is the newest value")
	check(absf(ahead.read(state, now + 5000.0, {}).x - (9 * 66.0 + 250.0) * 0.05) < 0.001, "not further than 250 ms")
	# They stop: the same place once more with a later time. No jump, and then where they stand.
	var before: float = ahead.read(state, now, {}).x
	ahead.push(state, 10 * 66.0, now)
	check(absf(ahead.read(state, now, {}).x - before) < 0.001, "a correction doesn't jump")
	check(absf(ahead.read(state, now + 1000.0, {}).x - state.x) < 0.001, "stands where they stopped")
	var turning := Ahead.new()
	turning.push({"a": 3.1}, 0.0, 0.0)
	turning.read({"a": 3.1}, 0.0, {"angles": ["a"], "snap": 5.0})
	turning.push({"a": -3.1}, 100.0, 100.0)
	var a: float = turning.read({"a": -3.1}, 150.0, {"angles": ["a"], "snap": 5.0}).a
	check(absf(angle_difference(a, -3.1 + 0.0416)) < 0.06, "an angle turns the short way round: %s" % a)
	var jumping := Ahead.new()
	jumping.push({"x": 0.0}, 0.0, 0.0)
	jumping.read({"x": 0.0}, 0.0, {"snap": 5.0})
	jumping.push({"x": 90.0}, 100.0, 100.0)
	equal(jumping.read({"x": 90.0}, 150.0, {"snap": 5.0}).x, 90.0, "a teleport isn't drawn as a movement")


## A clock whose answers take 20 to 50 ms, more one way than the other, on a device 1,000,000 ms off. Returns the largest error.
func _run_clock(clock: Clock, from: float, to: float, asked: Array) -> float:
	var under_way := []
	var worst := 0.0
	var last := -INF
	for ms: int in range(int(from), int(to), 5):
		var now := float(ms)
		var ping := func(n: int) -> bool:
			var out := randf_range(10.0, 25.0)
			under_way.append([n, floorf(now + out + 1000000.0), now + out + randf_range(10.0, 25.0)])
			asked.append(now)
			return true
		while not under_way.is_empty() and under_way[0][2] <= now:
			var p: Array = under_way.pop_front()
			clock.pong(p[0], p[1], now)
		clock.poll(now, ping)
		if clock.known:
			var t := clock.at(now)
			check(t >= last, "the time never goes back")
			last = t
			worst = maxf(worst, absf(t - now - 1000000.0))
	return worst


func room_clock() -> void:
	seed(1)
	var clock := Clock.new()
	var asked := []
	clock.welcome({}, 0.0)
	_run_clock(clock, 0.0, 1000.0, asked)
	check(asked.is_empty() and clock.trips().is_empty(), "no ping before the game wants the time")
	clock.want()
	var worst := _run_clock(clock, 1000.0, 31000.0, asked)
	check(clock.ready and worst < 12.0, "the room's time, off by %s ms at most" % worst)
	check(asked.size() >= 7 and asked.size() <= 11, "a few pings, then one every ten seconds: %d" % asked.size())
	check(clock.trips().size() == 6 and clock.trips().min() >= 20.0 and clock.trips().max() <= 60.0, "round trips: %s" % [clock.trips()])
	asked.clear()
	check(clock.ping() >= 30 and clock.ping() <= 50, "the usual round trip: %d ms" % clock.ping())
	_run_clock(clock, 31000.0, 61000.0, asked)
	check(asked.size() >= 9 and asked.size() <= 11, "every three seconds once the ping is shown: %d" % asked.size())
	clock.lost()
	check(not clock.ready and absf(clock.at(62000.0) - 1062000.0) < 12.0, "goes on while the connection is away")
	clock.forget()
	check(not clock.known, "another room has its own time")


func common_start() -> void:
	seed(2)
	var clock := Clock.new()
	equal(clock.until_start(0.0), INF, "no start yet")
	clock.welcome({}, 0.0)
	clock.shared_changed({"_go": {"at": 1003000.0, "in": 3000.0}}, 0.0)
	equal(clock.until_start(1000.0), 2000.0, "counts from when it was heard until the time is known")
	_run_clock(clock, 1000.0, 2000.0, [])
	check(absf(clock.until_start(2000.0) - 1000.0) < 12.0, "then to the room's time")
	check(absf(clock.until_start(8000.0) + 5000.0) < 12.0, "and on after the start")
	clock.shared_changed({"_go": null}, 8000.0)
	equal(clock.until_start(8000.0), INF, "taken away")
	clock.shared_changed({"_go": {"at": "x", "in": -1.0}}, 8000.0)
	equal(clock.until_start(8000.0), INF, "nonsense is no start")


func budget() -> void:
	var b := Budget.new({"maxMessagesPerSecond": 30.0, "maxBytesPerSecond": 16384.0}, 16384, 0.0)
	var sent := 0
	for tick: int in 600:
		while b.fits(100, tick / 60.0):
			b.spend(100, tick / 60.0)
			sent += 1
	check(sent >= 330 and sent <= 346, "45 at once, then 30 a second: %d in 10 seconds" % sent)
	var big := 0
	b = Budget.new({"maxMessagesPerSecond": 30.0, "maxBytesPerSecond": 16384.0}, 16384, 0.0)
	while b.fits(16000, 0.0):
		b.spend(16000, 0.0)
		big += 1
	check(big == 3, "three seconds of bytes at once: %d" % big)


func errors() -> void:
	var e := LudportError.new("ROOM_FULL", "m", "f")
	check(e.is_capacity and e.is_retryable and e.player_message == "This room is full. Try another room.", "ROOM_FULL")
	check(not LudportError.new("GAME_NOT_FOUND").is_retryable, "GAME_NOT_FOUND")
	check(LudportError.new("SOMETHING_NEW").player_message == LudportError.TRY_AGAIN, "a code from later")
	check(LudportClient._with_query("wss://a/b", "r", "X Y") == "wss://a/b?r=X%20Y", "query")
	check(LudportClient._with_query("wss://a/b?c=1", "r", "X") == "wss://a/b?c=1&r=X", "query after another")


func saved_player() -> void:
	var key := "unit-test-%d" % randi()
	var first := Store.new()
	await first.claim(self, key)
	equal(first.read(), [Store.State.MISSING, null], "nothing saved")
	check(first.write({"id": "a", "secret": "b"}), "write")
	equal(first.read(), [Store.State.FOUND, {"id": "a", "secret": "b"}], "read back")
	var second := Store.new()
	await second.claim(self, key)
	equal(second.read(), [Store.State.MISSING, null], "a second copy of the game is another player")
	first = null
	var again := Store.new()
	await again.claim(self, key)
	equal(again.read()[0], Store.State.FOUND, "the next one is the first player again")
	var file := FileAccess.open(again._path(), FileAccess.WRITE)
	file.store_string("{\"id\": 5")
	file.close()
	equal(again.read()[0], Store.State.UNREADABLE, "a damaged file is not a missing one")
	DirAccess.remove_absolute(again._path())
