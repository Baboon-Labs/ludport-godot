extends SceneTree
## Tests against a local Ludport server, which Ludport runs before every release. An argument after "--" runs only the
## tests with that in their name.

const Wire := preload("res://addons/ludport/ludport_wire.gd")

var _failed := 0
var _checks := 0
var _test := ""
var _clients: Array[LudportClient] = []


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var only := OS.get_cmdline_user_args()
	for method: Dictionary in get_script().get_script_method_list():
		var name: String = method.name
		if not name.begins_with("test_") or (only.size() > 0 and not name.contains(only[0])):
			continue
		_test = name
		var before := _failed
		var at := Time.get_ticks_msec()
		await call(name)
		for client: LudportClient in _clients:
			if is_instance_valid(client):
				client.queue_free()
		_clients = []
		paused = false
		Engine.time_scale = 1.0
		print("%s %s (%.1f s)" % ["ok    " if _failed == before else "FAILED", name, (Time.get_ticks_msec() - at) / 1000.0])
	print("%d checks, %d failed" % [_checks, _failed])
	quit(1 if _failed else 0)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failed += 1
		printerr("  ", _test, ": ", what)


func equal(got: Variant, want: Variant, what: String) -> void:
	check(Wire.same(got, want), "%s: got %s, want %s" % [what, got, want])


func until(condition: Callable, what: String, seconds := 5.0) -> void:
	var end := Time.get_ticks_msec() + int(seconds * 1000)
	while not condition.call():
		if Time.get_ticks_msec() > end:
			check(false, "waited %s s for: %s" % [seconds, what])
			return
		await process_frame
	check(true, what)


func wait(seconds: float) -> void:
	await create_timer(seconds, true, false, true).timeout


## Tells the proxy in front of the room server: "cut" this room's connections, or be "silent", "down" or "ok" for it.
func proxy(what: String, room: LudportRoom) -> void:
	var http := HTTPRequest.new()
	http.process_mode = Node.PROCESS_MODE_ALWAYS
	root.add_child(http)
	http.request(OS.get_environment("LUDPORT_TEST_CONTROL_URL") + "/" + what + "/" + room.code)
	await http.request_completed
	http.queue_free()


func client(player := "", key := "LUDPORT_TEST_PUBLIC_KEY") -> LudportClient:
	var c := LudportClient.new()
	c.public_key = OS.get_environment(key)
	c.base_url = OS.get_environment("LUDPORT_TEST_BASE_URL")
	c.player_name = player
	c.test = true
	root.add_child(c)
	_clients.append(c)
	return c


func gone(c: LudportClient) -> void:
	c.queue_free()
	await wait(0.1)


func code() -> String:
	return "T%d" % (randi() % 1000000000)


func pair(options := {}) -> Array[LudportRoom]:
	options.room = code()
	var rooms: Array[LudportRoom] = []
	for name: String in ["Ada", "Bo"]:
		var joined := await client(name).join(options)
		check(joined.ok, "%s joins: %s" % [name, joined.error])
		rooms.append(joined.room)
	await until(func() -> bool: return rooms[0].others.size() == 1, "Ada sees Bo")
	return rooms


func test_two_players_share_a_room() -> void:
	var names: Array[String] = []
	var a := (await client("Ada").join({"room": "FRIENDS"})).room
	a.player_joined.connect(func(p: LudportPlayer) -> void: names.append("+" + p.name))
	a.player_left.connect(func(p: LudportPlayer) -> void: names.append("-" + p.name))
	var b := (await client("Bo").join({"room": "FRIENDS"})).room
	check(a.my_id != b.my_id and a.my_id.begins_with("p_"), "two copies are two players")
	check(a.code == "FRIENDS" and b.code == "FRIENDS", "the same code")
	check(a.is_host and not b.is_host and b.host == a.my_id, "the first player is host")
	check(b.players.size() == 2 and b.players[0].name == "Ada" and b.me.name == "Bo", "players in order of joining")
	check(a.max_players > 1 and not a.is_full and a.limits.maxMessagesPerSecond > 0, "limits")
	check(a.connection == LudportRoom.Connection.CONNECTED, "connected")
	a.set_mine({"pos": {"x": 1.5}, "hp": 3})
	await until(func() -> bool: return b.player(a.my_id).state.get("hp") == 3.0, "Bo sees Ada's state")
	equal(b.player(a.my_id).state, {"pos": {"x": 1.5}, "hp": 3.0}, "state")
	a.set_mine({"hp": null})
	await until(func() -> bool: return not b.player(a.my_id).state.has("hp"), "a removed key")
	b.set_shared({"round": 2})
	await until(func() -> bool: return a.shared.get("round") == 2.0, "shared state")
	var got := []
	a.message_received.connect(func(from: String, type: String, data: Variant) -> void: got.append([from, type, data]))
	b.send("hit", {"dmg": 5})
	b.send("hit", [1], a.my_id)
	b.send("hit", null, "host")
	b.send("nobody", null, "p_nobody")
	await until(func() -> bool: return got.size() == 3, "three events")
	equal(got, [[b.my_id, "hit", {"dmg": 5.0}], [b.my_id, "hit", [1.0]], [b.my_id, "hit", null]], "events")
	a.leave()
	await until(func() -> bool: return b.is_host, "Bo becomes host")
	check(a.connection == LudportRoom.Connection.CLOSED and b.others.is_empty(), "Ada left")
	b.leave()
	equal(names, ["+Bo"], "Ada heard Bo come")


func test_the_player_is_kept() -> void:
	var first := client("Ada")
	var r := (await first.join()).room
	var id := r.my_id
	r.leave()
	check(first.player_id == id, "player_id")
	await gone(first)
	var again := client("Ada")
	check((await again.join()).room.my_id == id, "the same player after a restart")
	# Another copy of the game, as its own program, also after many others have asked whether this one is still here.
	var asked: Array[StreamPeerTCP] = []
	for i: int in 20:
		asked.append(StreamPeerTCP.new())
		asked[i].connect_to_host("127.0.0.1", again._store._locks[again._store._name].get_local_port())
		await process_frame
	await wait(0.1)
	var out := []
	OS.execute(OS.get_executable_path(), ["--headless", "--path", ProjectSettings.globalize_path("res://"), "--script", "res://tests/other_copy.gd"], out)
	check("PLAYER p_" in out[0] and not id in out[0], "a second copy running at the same time is another player: " + out[0].right(300))


func test_a_dropped_connection_comes_back() -> void:
	var rooms := await pair()
	var a := rooms[0]
	var b := rooms[1]
	a.set_shared({"round": 7})
	a.set_mine({"x": 1})
	b.set_mine({"y": 2})
	await until(func() -> bool: return b.shared.has("round") and b.player(a.my_id).state.has("x") and a.player(b.my_id).state.has("y"), "state is there")
	var heard: Array[String] = []
	a.reconnecting.connect(func(_n: int) -> void: heard.append("reconnecting"))
	a.reconnected.connect(func() -> void: heard.append("reconnected"))
	var ids := [a.my_id, b.my_id]
	await proxy("cut", a)
	await until(func() -> bool: return a.connection == LudportRoom.Connection.RECONNECTING, "Ada notices")
	a.set_mine({"x": 5, "late": true})
	a.set_mine({"late": null, "later": 1})
	await until(func() -> bool: return a.connection == b.connection and a.connection == LudportRoom.Connection.CONNECTED, "both are back", 15)
	check([a.my_id, b.my_id] == ids, "the same players")
	await until(func() -> bool: return b.others.size() == 1 and b.player(a.my_id).state.get("later") == 1.0, "what changed meanwhile goes out")
	equal(b.player(a.my_id).state, {"x": 5.0, "later": 1.0}, "Ada's state")
	await until(func() -> bool: return a.player(b.my_id).state.has("y"), "Bo's state goes out again")
	equal(a.player(b.my_id).state, {"y": 2.0}, "Bo's state")
	equal(b.shared, {"round": 7.0}, "shared state")
	check(heard == ["reconnecting", "reconnected"], "signals: %s" % [heard])


func test_a_held_seat() -> void:
	var name := code()
	var rooms: Array[LudportRoom] = []
	for player: String in ["Ada", "Bo", "Cy"]:
		rooms.append((await client(player, "LUDPORT_TEST_HELD_PUBLIC_KEY").join({"room": name})).room)
	var a := rooms[0]
	var b := rooms[1]
	var c := rooms[2]
	await until(func() -> bool: return b.others.size() == 2, "all three are in")
	a.set_mine({"hp": 3})
	var heard: Array[String] = []
	b.player_away.connect(func(p: LudportPlayer) -> void: heard.append("away " + p.name))
	b.player_back.connect(func(p: LudportPlayer) -> void: heard.append("back " + p.name))
	b.player_left.connect(func(p: LudportPlayer) -> void: heard.append("left " + p.name))
	b.host_changed.connect(func(id: String) -> void: heard.append("host " + b.player(id).name if b.player(id) else "host ?"))
	var got: Array[Dictionary] = []
	a.reconnected.connect(func() -> void: got.append(a.missed))
	await proxy("down", a)
	# Everybody drops; Bo and Cy come back first.
	await proxy("cut", a)
	await proxy("ok", a)
	await until(func() -> bool: return got.size() == 1 and b.connection == LudportRoom.Connection.CONNECTED and c.connection == LudportRoom.Connection.CONNECTED, "back", 15)
	check(got[0].seat_kept, "the seat was kept: %s" % got[0])
	check(b.player(a.my_id).state.get("hp") == 3.0, "with the state")
	await until(func() -> bool: return b.players.all(func(p: LudportPlayer) -> bool: return not p.away), "nobody is away")
	check(not "left Ada" in heard and not "left Cy" in heard, "nobody left: %s" % [heard])
	# Leaving on purpose is no dropout.
	heard.clear()
	c.leave()
	await until(func() -> bool: return not heard.is_empty(), "Cy is gone")
	check(heard[0] == "left Cy", "at once: %s" % [heard])


func test_a_lone_player_moves_to_another_room() -> void:
	var a := (await client("Ada").join({"room": code()})).room
	var b := (await client("Bo").join({"room": code()})).room
	b.set_shared({"round": 2})
	a.set_mine({"color": "red"})
	a.set_shared({"round": 1})
	var heard: Array[String] = []
	a.moved.connect(func() -> void: heard.append("moved to " + a.code))
	a.reconnected.connect(func() -> void: heard.append("reconnected"))
	a.reconnecting.connect(func(_n: int) -> void: heard.append("reconnecting"))
	a.host_changed.connect(func(id: String) -> void: heard.append("host " + a.player(id).name))
	await until(func() -> bool: return b.shared.has("round"), "Bo's room is ready")
	# The local Ludport has one region, so Ludport's answer is given here: "nobody yet", then Bo's room.
	a._widen_after = 0.2
	a._watch_alone()
	var asked := [0]
	a._ask_wider = func(room: LudportRoom, attempt: int) -> void:
		asked[0] += 1
		room._wider(attempt, {"room": null, "askAgainSeconds": 0.2} if asked[0] == 1 else {"room": b.code, "askAgainSeconds": null})
	await until(func() -> bool: return a.others.size() == 1 and a.connection == LudportRoom.Connection.CONNECTED, "Ada meets Bo")
	check(heard == ["moved to " + b.code, "host Bo"], "signals: %s" % [heard])
	equal(a.shared, {"round": 2.0}, "the new room's shared state")
	await until(func() -> bool: return b.others.size() == 1 and b.others[0].state.get("color") == "red", "Ada's state came along")
	check(a.ping == 0 and b.ping == 0, "not measured before it is read")
	await until(func() -> bool: return a.ping > 0 and b.ping > 0, "the ping is measured")
	check(a.ping < 200, "a local round trip: %d ms" % a.ping)
	await wait(0.6)
	check(asked[0] == 2, "no more questions in company")


func test_a_server_that_is_down_for_a_while() -> void:
	var a := (await client("Ada").join({"room": code()})).room
	await proxy("down", a)
	await proxy("cut", a)
	await wait(4)
	check(a.connection == LudportRoom.Connection.RECONNECTING and a.traffic().reconnects >= 2, "keeps trying: %d" % a.traffic().reconnects)
	await proxy("ok", a)
	await until(func() -> bool: return a.connection == LudportRoom.Connection.CONNECTED, "back", 15)


func test_a_silent_connection_is_noticed() -> void:
	var a := (await client("Ada").join({"room": code()})).room
	await proxy("silent", a)
	var at := Time.get_ticks_msec()
	await until(func() -> bool: return a.connection == LudportRoom.Connection.RECONNECTING, "noticed", 25)
	var took := (Time.get_ticks_msec() - at) / 1000.0
	check(took > 15 and took < 22, "after %.1f s" % took)
	await proxy("ok", a)
	await until(func() -> bool: return a.connection == LudportRoom.Connection.CONNECTED, "back", 30)


func test_a_quiet_room_stays_connected() -> void:
	var a := (await client("Ada").join({"room": code()})).room
	await wait(25)
	check(a.connection == LudportRoom.Connection.CONNECTED and a.traffic().reconnects == 0, "still connected")


func test_pausing_and_slow_motion() -> void:
	paused = true
	Engine.time_scale = 0.0
	var joined := await client("Ada").join({"room": code()})
	check(joined.ok, "joins while the game is paused")
	await proxy("cut", joined.room)
	await until(func() -> bool: return joined.room.connection == LudportRoom.Connection.RECONNECTING, "notices")
	await until(func() -> bool: return joined.room.connection == LudportRoom.Connection.CONNECTED, "reconnects while paused", 10)


func test_updates_are_limited_and_only_changes_go_out() -> void:
	var rooms := await pair({"update_hz": 10})
	var a := rooms[0]
	var before := a.traffic()
	var updates := [0]
	rooms[1].state_changed.connect(func() -> void: updates[0] += 1)
	var end := Time.get_ticks_msec() + 3000
	while Time.get_ticks_msec() < end:
		a.set_mine({"x": snappedf(Time.get_ticks_msec() / 10.0, 0.1), "name": "same"})
		await process_frame
	var sent: int = a.traffic().sent_messages - before.sent_messages
	check(sent >= 27 and sent <= 32, "10 a second for 3 seconds: %d" % sent)
	await wait(0.3)
	check(absi(updates[0] - sent) <= 2, "Bo got them: %d" % updates[0])
	before = a.traffic()
	for i: int in 30:
		a.set_mine({"name": "same"})
		await process_frame
	check(a.traffic().sent_messages == before.sent_messages, "nothing when nothing changed")
	var smooth: float = rooms[1].smoothed(rooms[1].player(a.my_id)).x
	check(absf(smooth - rooms[1].player(a.my_id).state.x) < 0.01, "smoothed ends at the newest value")


func test_drawn_where_they_are_now() -> void:
	var rooms := await pair({"send_times": true, "update_hz": 15})
	var a := rooms[0]
	var b := rooms[1]
	check(b.time == 0.0 or b.time > 0.0, "asks for the time")
	await until(func() -> bool: return a.time > 0.0 and b.time > 0.0, "both know the room's time")
	check(absf(a.time - b.time) < 30.0, "the same time: %s and %s" % [a.time, b.time])
	# Both run in one program, so the real place is known: 50 metres a second.
	var speed := 0.05
	var from := Time.get_ticks_usec() / 1000.0
	var off := []
	while Time.get_ticks_usec() / 1000.0 - from < 2000.0:
		var x := (Time.get_ticks_usec() / 1000.0 - from) * speed
		a.set_mine({"x": snappedf(x, 0.01)})
		await process_frame
		var s := b.smoothed(b.player(a.my_id), {"now": true})
		if x > 25.0:
			off.append(absf(s.x - (Time.get_ticks_usec() / 1000.0 - from) * speed))
	off.sort()
	check(off[off.size() / 2] < 1.0, "half the time closer than 1 m: %s" % off[off.size() / 2])
	check(not b.smoothed(b.player(a.my_id), {"now": true}).has("_rt"), "the time isn't shown as a value")
	await until(func() -> bool: return absf(b.smoothed(b.player(a.my_id), {"now": true}).x - a.me.state.x) < 0.02, "stands where they stopped")
	var sent: int = a.traffic().sent_messages
	for i: int in 30:
		a.set_mine({"x": a.me.state.x})
		await process_frame
	check(a.traffic().sent_messages == sent, "nothing more while standing still")


func test_everyone_starts_together() -> void:
	var rooms := await pair()
	check(rooms[1].until_start == INF, "no start yet")
	rooms[0].start_in(1500)
	await until(func() -> bool: return rooms[1].until_start < 1500.0 and rooms[0].until_start < 1500.0, "both see it")
	await until(func() -> bool: return rooms[0].time > 0.0 and rooms[1].time > 0.0, "both know the room's time")
	check(absf(rooms[0].until_start - rooms[1].until_start) < 30.0, "the same moment: %s and %s" % [rooms[0].until_start, rooms[1].until_start])
	await until(func() -> bool: return rooms[1].until_start < 0.0, "and it comes")
	rooms[0].cancel_start()
	await until(func() -> bool: return rooms[1].until_start == INF, "taken away")


func test_too_much_at_once() -> void:
	var rooms := await pair()
	var got := []
	var errors: Array[String] = []
	rooms[1].message_received.connect(func(_f: String, _t: String, data: Variant) -> void: got.append(data))
	rooms[0].error_received.connect(func(e: LudportError) -> void: errors.append(e.code))
	for i: int in 100:
		rooms[0].send("n", i)
	await until(func() -> bool: return got.size() == 100, "100 events arrive, spread out", 10)
	equal(got, range(100).map(func(i: int) -> float: return i), "in order")
	check(errors.is_empty(), "without an error: %s" % [errors])
	for i: int in 300:
		rooms[0].send("n", i)
	check("RATE_LIMITED" in errors, "far too many is an error")


func test_big_state() -> void:
	var rooms := await pair()
	var errors: Array[LudportError] = []
	rooms[0].error_received.connect(func(e: LudportError) -> void: errors.append(e))
	var big := {}
	for i: int in 25:
		big["part%d" % i] = "é".repeat(600)
	rooms[0].set_shared(big)
	await until(func() -> bool: return rooms[1].shared.size() == 25, "30 KB of shared state in several messages", 10)
	equal(rooms[1].shared, big, "shared")
	rooms[0].set_mine({"x": "x".repeat(20000)})
	check(errors.size() == 1 and errors[0].code == "FRAME_TOO_LARGE" and '"x"' in errors[0].message, "a value that is too big")
	rooms[0].set_mine({"v": Vector2.ONE, "ok": 1})
	check(errors.size() == 2 and "Vector2" in errors[1].message, "a Vector2: %s" % errors[-1].message)
	await until(func() -> bool: return rooms[1].player(rooms[0].my_id).state.get("ok") == 1.0, "the rest is still sent")


func test_building_on_one_map() -> void:
	var a := (await client("Ada", "LUDPORT_TEST_MAP_PUBLIC_KEY").join({"room": code()})).room
	var b := (await client("Bo", "LUDPORT_TEST_MAP_PUBLIC_KEY").join({"room": a.code})).room
	check(a.map != null and a.map.max_distance >= 2 and not a.map.host_only, "the room has a map")
	a.map.watch(0, 0)
	await until(func() -> bool: return a.map._loaded.size() == 25, "25 areas")
	for i: int in 3000:
		check(a.map.set_cell(i % 50 - 25, i / 1000, i / 50 % 20 - 10, i % 255 + 1), "building")
	b.map.watch(0, 0)
	var same := func() -> bool:
		for i: int in 3000:
			if b.map.get_cell(i % 50 - 25, i / 1000, i / 50 % 20 - 10) != i % 255 + 1:
				return false
		return true
	await until(same, "Bo sees every cell")
	var seen := []
	a.map.cell_changed.connect(func(x: int, y: int, z: int, value: int, from: String) -> void: seen.append([x, y, z, value, from]))
	b.map.set_cell(-1, 63, -1, 200)
	await until(func() -> bool: return seen == [[-1, 63, -1, 200, b.my_id]], "Ada sees Bo's change")
	# A dropout: what Bo builds meanwhile is there afterwards, and so is what Ada builds.
	await proxy("cut", a)
	await until(func() -> bool: return a.connection == LudportRoom.Connection.RECONNECTING, "cut")
	a.map.set_cell(5, 40, 5, 9)
	await until(func() -> bool: return a.connection == LudportRoom.Connection.CONNECTED, "back", 10.0)
	b.map.set_cell(6, 40, 5, 10)
	await until(func() -> bool: return a.map.get_cell(6, 40, 5) == 10 and b.map.get_cell(5, 40, 5) == 9, "the same map again")
	a.map.watch(2000, -2000)
	await until(func() -> bool: return a.map.has(2000, -2000) and not a.map.has(0, 0), "far away")
	a.map.watch(0, 0)
	await until(func() -> bool: return a.map.get_cell(6, 40, 5) == 10, "home again")


func test_only_the_host_builds() -> void:
	var a := (await client("Ada", "LUDPORT_TEST_HOST_MAP_PUBLIC_KEY").join({"room": code()})).room
	var b := (await client("Bo", "LUDPORT_TEST_HOST_MAP_PUBLIC_KEY").join({"room": a.code})).room
	a.map.watch(0, 0)
	b.map.watch(0, 0)
	await until(func() -> bool: return a.map.has(0, 0) and b.map.has(0, 0), "both have it")
	check(not b.map.set_cell(1, 1, 1, 1), "Bo may not")
	check(a.map.set_cell(1, 1, 1, 1), "Ada may")
	await until(func() -> bool: return b.map.get_cell(1, 1, 1) == 1, "Bo sees it")
	a.leave()
	await until(func() -> bool: return b.is_host and b.map.set_cell(2, 1, 1, 1), "Bo is the host now")
	var plain := (await client("Cy").join()).room
	check(plain.map == null, "no map without the setting")


func test_join_errors() -> void:
	equal((await LudportClient.new().join()).error.code, "INVALID_REQUEST", "not in the tree")
	var c := client()
	c.public_key = ""
	equal((await c.join()).error.code, "INVALID_REQUEST", "no key")
	c.public_key = "pk_wrong"
	var wrong := await c.join()
	check(not wrong.ok and wrong.room == null and wrong.error.fix != "" and wrong.error.player_message != "", "a wrong key")
	equal((await c.join({"hz": 5})).error.code, "INVALID_REQUEST", "an unknown option")
	equal((await c.join({"update_hz": 100})).error.code, "INVALID_REQUEST", "update_hz")
	c.base_url = "http://example.com"
	equal((await c.join()).error.code, "INSECURE_CONNECTION", "http")
	c.base_url = "http://localhost:1"
	equal((await c.join()).error.code, "NETWORK_UNAVAILABLE", "nobody there")


func test_rooms_list() -> void:
	var a := (await client("Ada").join()).room
	var listed := await _clients[0].rooms()
	check(listed.ok, "list: %s" % listed.error)
	check(listed.value.rooms.any(func(r: Dictionary) -> bool: return r.code == a.code), "the open room is in it")


func test_waiting_line() -> void:
	const KEY := "LUDPORT_TEST_LINE_PUBLIC_KEY"
	var a := (await client("Ada", KEY).join()).room
	var full := await client("Bo", KEY).join()
	check(not full.ok and full.error.is_capacity, "the game is full: %s" % full.error)
	var places := []
	_clients[1].waiting_in_line.connect(func(place: int) -> void: places.append(place))
	var answers: Array[LudportResult] = []
	var ask := func() -> void: answers.append(await _clients[1].join({"wait_in_line": true}))
	ask.call()
	await until(func() -> bool: return places == [1], "Bo is next")
	_clients[1].leave_line()
	await until(func() -> bool: return answers.size() == 1, "Bo gives up", 30)
	equal(answers[0].error.code, "TURN_MISSED", "gave up")
	ask.call()
	await until(func() -> bool: return places == [1, 1], "Bo is next again")
	a.leave()
	await until(func() -> bool: return answers.size() == 2, "Bo gets the seat", 40)
	check(answers[1].ok, "in: %s" % answers[1].error)


func test_saved_data() -> void:
	const KEY := "LUDPORT_TEST_SAVED_PUBLIC_KEY"
	var data := client("Ada", KEY).saved_data
	check((await data.delete_all()).ok, "a clean start")
	var none := await data.load_key("progress")
	check(none.ok and none.value == null, "nothing yet: %s" % none.error)
	var up := func(old: Variant) -> Dictionary: return {"level": (old.level if old else 0) + 1, "items": ["key"]}
	var one := await data.update("progress", up)
	check(one.ok and one.value.version > 0 and not one.value.canUndo, "saved: %s %s" % [one.value, one.error])
	var two := await data.update("progress", up)
	check(two.ok and two.value.canUndo, "saved again")
	equal((await data.load_key("progress")).value.value, {"level": 2.0, "items": ["key"]}, "loaded")
	equal((await data.save_key("progress", {}, int(one.value.version))).error.code, "SAVED_DATA_VERSION_CONFLICT", "an old version")
	check((await data.undo("progress", int(two.value.version))).ok, "undo")
	var all := await data.load_all()
	equal(all.value[0].value.level, 1.0, "one step back")
	equal((await data.save_key("progress", Vector2.ONE, 1)).error.code, "INVALID_REQUEST", "a Vector2")
	var season := await data.game_setting("season")
	equal(season.value.value, {"number": 3.0, "label": "Harvest"}, "a game setting")
	check((await data.game_settings()).value.size() == 1 and (await data.game_setting("nope")).value == null, "game settings")
	check((await data.delete_key("progress", int(all.value[0].version))).ok, "delete")
	check((await data.load_all()).value.is_empty(), "gone")
	# The same player joins rooms and saves.
	var joined := await _clients[0].join()
	check(joined.ok and joined.room.my_id == _clients[0].player_id, "one player")
	equal((await client("", "LUDPORT_TEST_PUBLIC_KEY").saved_data.load_all()).error.code, "SAVED_DATA_OFF", "a game without saved data")


func test_another_device() -> void:
	const KEY := "LUDPORT_TEST_SAVED_PUBLIC_KEY"
	# Each client keeps its own player, like a device of its own.
	var old := client("Ada", KEY)
	var new := client("Ada", KEY)
	check((await old.saved_data.save_key("progress", {"level": 7}, 0)).ok, "progress on the old device")
	check((await new.join()).ok, "the new device already played")
	var was := new.player_id
	var made := await old.identity.move_code()
	check(made.ok and made.value.code is String, "a move code: %s" % made.error)
	var wrong := await new.identity.redeem("AAAA-AAAA")
	check(not wrong.ok and new.player_id == was, "a wrong code changes nothing: %s" % wrong.error)
	var moved := await new.identity.redeem(made.value.code, "Laptop")
	check(moved.ok and moved.value.kind == "move" and moved.value.previous == was, "redeemed: %s %s" % [moved.value, moved.error])
	equal(new.player_id, old.player_id, "the same player")
	equal((await new.saved_data.load_key("progress")).value.value, {"level": 7.0}, "with its progress")
	equal(new._store.read()[1].id, old.player_id, "kept for the next start")
	check(not (await client("", KEY).identity.redeem(made.value.code)).ok, "a code works once")
	var devices := await old.identity.devices()
	check(devices.ok and devices.value.devices.size() == 2 and not devices.value.hasRecoveryCode, "two devices: %s" % [devices.value])
	var laptop: Dictionary = devices.value.devices.filter(func(d: Dictionary) -> bool: return d.label == "Laptop")[0]
	check((await old.identity.revoke_device(laptop.id)).ok, "the laptop is removed")
	check(not (await new.saved_data.load_all()).ok, "and can't load any more")
	equal((await old.identity.revoke_device("original")).error.code, "PLAYER_LAST_DEVICE", "the only device stays")


func test_recovery_code() -> void:
	const KEY := "LUDPORT_TEST_SAVED_PUBLIC_KEY"
	var lost := client("Ada", KEY)
	check((await lost.saved_data.save_key("progress", {"level": 9}, 0)).ok, "progress")
	var code := await lost.identity.recovery_code()
	check(code.ok, "a recovery code: %s" % code.error)
	check((await lost.identity.confirm_recovery_code(code.value)).ok, "confirmed")
	check((await lost.identity.devices()).value.hasRecoveryCode, "there is one")
	# The saved player on the new device is damaged: only a code helps, and the damaged file is kept.
	var new := client("Ada", KEY)
	check((await new.join()).ok, "played before")
	var path := new._store._path()
	await gone(new)
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string("not a player")
	file.close()
	new = client("Ada", KEY)
	equal((await new.join()).error.code, "PLAYER_STORAGE_UNREADABLE", "no new player over a damaged one")
	var back := await new.identity.redeem(code.value)
	check(back.ok and back.value.kind == "recovery" and back.value.recoveryCode != "", "recovered: %s" % back.error)
	check(back.value.recoveryCode != code.value, "with a new recovery code")
	equal((await new.saved_data.load_key("progress")).value.value, {"level": 9.0}, "with its progress")
	equal(FileAccess.get_file_as_string(path.replace(".json", ".damaged.json")), "not a player", "the damaged file is kept")
	equal((await new.identity.resume()).value, "", "nothing left to finish")
	# The game was closed after the player was stored and before the last step was answered.
	var third := client("Ada", KEY)
	var request := "r_0123456789abcdef0123456789abcdef"
	await third._load_player()
	third._store.write_pending({"requestId": request})
	var half := await third.identity._call("POST", "/redeem", {}, {"code": back.value.recoveryCode, "requestId": request}, 1)
	check(half.ok and half.value.completeRequired and third._become(half.value.player), "halfway: %s" % half.error)
	third._store.write_pending({"requestId": request, "saved": true})
	await gone(third)
	third = client("Ada", KEY)
	var finished := await third.identity.resume()
	check(finished.ok and finished.value != "", "finished at the next start: %s" % finished.error)
	check(third._store.read_pending().is_empty(), "nothing waits any more")


func test_leaderboards() -> void:
	const KEY := "LUDPORT_TEST_SAVED_PUBLIC_KEY"
	var ada := client("Ada", KEY)
	var bo := client("Bo", KEY)
	var nobody := await ada.leaderboards.me("high-scores")
	check(nobody.ok, "me: %s" % nobody.error)
	var first := await ada.leaderboards.submit("high-scores", 100)
	check(first.ok and first.value.improved and first.value.you.score == 100.0, "submit: %s" % first.error)
	check((await bo.leaderboards.submit("high-scores", 250, "Bo the Bold")).ok, "Bo")
	check(not (await ada.leaderboards.submit("high-scores", 90)).value.improved, "a lower score changes nothing")
	var top := await ada.leaderboards.top("high-scores")
	equal(top.value.top.map(func(r: Dictionary) -> Array: return [r.rank, r.name, r.score]), [[1.0, "Bo the Bold", 250.0], [2.0, "Ada", 100.0]], "top")
	equal((await ada.leaderboards.me("high-scores")).value.rank, 2.0, "my place")
	check((await ada.leaderboards.list()).value[0].id == "high-scores", "list")
	check(not (await ada.leaderboards.top("nope")).ok, "an unknown leaderboard")
	equal((await ada.leaderboards.remove_mine()).value, 1, "removed")
	await bo.leaderboards.remove_mine()


func test_first_calls_at_the_same_time_make_one_player() -> void:
	var c := client("Ada", "LUDPORT_TEST_SAVED_PUBLIC_KEY")
	var ids := []
	(func() -> void: ids.append((await c.join()).room.my_id)).call()
	for i: int in 3:
		(func() -> void:
			var saved := await c.saved_data.load_all()
			ids.append(c.player_id if saved.ok else str(saved.error))).call()
	await until(func() -> bool: return ids.size() == 4, "a join and three calls")
	check(ids.all(func(id: String) -> bool: return id == c.player_id), "one player: %s" % [ids])


func test_a_player_ludport_does_not_know() -> void:
	var c := client("Ada")
	await c.join()
	var path := c._store._path()
	await gone(c)
	# The right form, but not the secret this player got.
	var saved: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	saved.secret = saved.secret.reverse()
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(JSON.stringify(saved))
	file.close()
	c = client("Ada")
	c.replace_player = false
	equal((await c.join()).error.code, "PLAYER_AUTH_FAILED", "kept when the game wants that")
	c.replace_player = true
	var replaced := []
	c.player_replaced.connect(func(old: String, now: String) -> void: replaced.append([old, now]))
	var joined := await c.join()
	check(joined.ok and replaced.size() == 1 and replaced[0][1] == joined.room.my_id, "a new player: %s" % joined.error)
	check(FileAccess.file_exists(path.replace(".json", ".replaced.json")), "the old one is kept")


func test_leaving_the_tree() -> void:
	var rooms := await pair()
	_clients[1].queue_free()
	await until(func() -> bool: return rooms[0].others.is_empty(), "Bo is gone at once", 2)
	check(rooms[1].connection == LudportRoom.Connection.CLOSED, "closed")
	var answers: Array[LudportResult] = []
	var c := client("Cy")
	(func() -> void: answers.append(await c.join())).call()
	root.remove_child(c)
	await until(func() -> bool: return answers.size() == 1, "a join under way ends", 2)
	check(not answers[0].ok, "with an error")


func test_background_on_a_phone() -> void:
	var rooms := await pair()
	rooms[0].set_mine({"x": 1})
	_clients[0].notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	check(rooms[0].connection == LudportRoom.Connection.SUSPENDED, "suspended")
	await wait(1)
	_clients[0].notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	await until(func() -> bool: return rooms[0].connection == LudportRoom.Connection.CONNECTED, "back")
	await until(func() -> bool: return rooms[1].others.size() == 1 and rooms[1].others[0].state == {"x": 1.0}, "with its state")
