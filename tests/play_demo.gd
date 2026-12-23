extends SceneTree
## Plays the demo by itself, for a test with two windows: joins the room named after "--", walks in a circle, waves,
## saves a picture and quits. Prints what the other player did.
##   godot --path . --script res://tests/play_demo.gd -- ROOM Name picture.png [seconds]


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var args := OS.get_cmdline_user_args()
	var demo: Node2D = load("res://demo/demo.tscn").instantiate()
	root.add_child(demo)
	demo.get_node("Menu/Code").text = args[0]
	demo.get_node("Menu/PlayerName").text = args[1]
	demo.get_node("Menu/Play").pressed.emit()
	while demo.room == null and demo.get_node("Menu/Message").text == "Joining…":
		await process_frame
	if demo.room == null:
		print("could not join: ", demo.get_node("Menu/Message").text)
		quit(1)
		return
	var room: LudportRoom = demo.room
	var waves := [0]
	room.message_received.connect(func(_from: String, _type: String, _data: Variant) -> void: waves[0] += 1)
	var steps: Array[float] = []
	var last := Vector2.INF
	var frames := 0
	var seconds := float(args[3]) if args.size() > 3 else 8.0
	var end := Time.get_ticks_msec() + int(seconds * 1000)
	var center := Vector2(300 + 360 * (args[1].hash() % 2), 320)
	while Time.get_ticks_msec() < end:
		demo.position_now = center + Vector2.from_angle(Time.get_ticks_msec() / 600.0) * 120.0
		frames += 1
		if frames % 60 == 0:
			room.send("wave")
			demo.waves[room.my_id] = 1.0
		await process_frame
		if room.others.size() > 0:
			var s := room.smoothed(room.others[0])
			if s.has("x"):
				var at := Vector2(s.x, s.y)
				if last != Vector2.INF:
					steps.append(at.distance_to(last))
				last = at
		if args[2] != "-" and Time.get_ticks_msec() > end - 1500 and frames > 0:
			# Not frame_post_draw: a window that is fully covered by another one never draws by itself.
			RenderingServer.force_draw()
			root.get_texture().get_image().save_png(args[2])
			args[2] = "-"
	var still := steps.slice(60).filter(func(d: float) -> bool: return d < 0.001).size()
	print("%s: %d frames, %d others, %d waves heard, %d of %d frames without movement of the other player, traffic %s" % [
		args[1], frames, room.others.size(), waves[0], still, maxi(0, steps.size() - 60), room.traffic(),
	])
	quit(0 if waves[0] > 0 else 1)
