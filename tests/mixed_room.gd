extends SceneTree
## Godot's player in Ludport's own test with every library in one room: it checks that it reads the others' values
## unchanged, and they check the same of it.

const RAW: Array[int] = [0, 1, 254, 255]


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var values := {"n": 120.1, "text": "Zoë 🎮", "big": 1234567890, "list": [-7, null, {"a": true}], "raw": PackedByteArray(RAW)}
	var others: Array = Array(OS.get_environment("LUDPORT_TEST_MIXED_PLAYERS").split(",")).filter(func(p: String) -> bool: return p != "godot")
	var client := LudportClient.new()
	client.public_key = OS.get_environment("LUDPORT_TEST_PUBLIC_KEY")
	client.base_url = OS.get_environment("LUDPORT_TEST_BASE_URL")
	client.player_name = "godot"
	root.add_child(client)
	var joined := await client.join({"room": OS.get_environment("LUDPORT_TEST_MIXED_ROOM")})
	if not joined.ok:
		print("godot: could not join: ", joined.error)
		quit(1)
		return
	var room := joined.room
	var events := {}
	room.message_received.connect(func(from: String, _type: String, data: Variant) -> void:
		if data is PackedByteArray and data == PackedByteArray(RAW) and room.player(from):
			events[room.player(from).state.get("who")] = true)
	var mine := values.duplicate()
	mine.who = "godot"
	room.set_mine(mine)
	var expected: Dictionary = LudportRoom.Wire.plain(values)[1]
	var said := false
	var until := Time.get_ticks_msec() + int(OS.get_cmdline_user_args()[0]) * 1000
	while Time.get_ticks_msec() < until:
		await create_timer(0.5).timeout
		room.send("here", PackedByteArray(RAW))
		var states := {}
		var done := {}
		for p: LudportPlayer in room.others:
			var rest := p.state.duplicate()
			var who: Variant = rest.get("who")
			rest.erase("who")
			if rest.get("done"):
				done[who] = true
			rest.erase("done")
			states[who] = LudportRoom.Wire.same(rest, expected)
		if not said and others.all(func(p: String) -> bool: return states.get(p) and events.has(p)):
			said = true
			room.set_mine({"done": true})
		if said and others.all(func(p: String) -> bool: return done.has(p)):
			await create_timer(1.5).timeout
			room.leave()
			quit(0)
			return
		if Time.get_ticks_msec() > until - 1000:
			print("godot: states ", states, " events ", events, " done ", done)
	quit(1)
